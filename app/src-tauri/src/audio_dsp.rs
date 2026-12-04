//! DSP stages of the desktop engine, as rodio `Source` wrappers so they run in real time and can be
//! tested without an audio device: 10-band peaking EQ, master peak limiter, variable speed, plus the equal-power crossfade curve.
use std::{
    f64::consts::PI,
    sync::{
        atomic::{AtomicU32, AtomicU64, Ordering},
        Arc, Mutex,
    },
    time::Duration,
};

use rodio::Source;

/// Centre frequencies of the 10 EQ bands (ISO octave bands).
pub const EQ_FREQS: [f64; 10] = [31.0, 62.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0];
/// One-octave bandwidth.
const EQ_Q: f64 = 1.41;
pub const EQ_MAX_DB: f32 = 12.0;

/// Frames per render block; EQ coefficient changes are also picked up per block.
pub const BLOCK: usize = 256;

// ---------------------------------------------------------------- crossfade

/// Equal-power crossfade gains (outgoing, incoming) at progress `t` in 0..=1: g_out² + g_in² = 1.
pub fn equal_power(t: f32) -> (f32, f32) {
    let a = t.clamp(0.0, 1.0) * std::f32::consts::FRAC_PI_2;
    (a.cos(), a.sin())
}

// ---------------------------------------------------------------- equalizer

#[derive(Clone, Copy, Debug, PartialEq)]
struct Coefs { b0: f64, b1: f64, b2: f64, a1: f64, a2: f64 }

impl Coefs {
    /// RBJ cookbook peaking filter. `None` when the band is flat or above Nyquist.
    fn peaking(freq: f64, db: f32, rate: u32) -> Option<Self> {
        if db.abs() < 0.01 || freq >= rate as f64 * 0.45 { return None }
        let a = 10f64.powf(db as f64 / 40.0);
        let w0 = 2.0 * PI * freq / rate as f64;
        let alpha = w0.sin() / (2.0 * EQ_Q);
        let cos = w0.cos();
        let a0 = 1.0 + alpha / a;
        Some(Self {
            b0: (1.0 + alpha * a) / a0,
            b1: -2.0 * cos / a0,
            b2: (1.0 - alpha * a) / a0,
            a1: -2.0 * cos / a0,
            a2: (1.0 - alpha / a) / a0,
        })
    }
}

/// Transposed direct form II state.
#[derive(Clone, Copy, Default)]
struct Biquad { z1: f64, z2: f64 }

impl Biquad {
    #[inline]
    fn run(&mut self, c: &Coefs, x: f64) -> f64 {
        let y = c.b0 * x + self.z1;
        self.z1 = c.b1 * x - c.a1 * y + self.z2;
        self.z2 = c.b2 * x - c.a2 * y;
        y
    }
}

/// Shared, lock-light EQ settings: the UI thread writes, the audio thread picks changes up at the
/// next block without restarting the track.
#[derive(Default)]
pub struct EqControl { gains: Mutex<[f32; 10]>, version: AtomicU64 }

impl EqControl {
    pub fn set(&self, gains_db: &[f32]) {
        let mut g = self.gains.lock().unwrap();
        for (i, v) in g.iter_mut().enumerate() {
            *v = gains_db.get(i).copied().unwrap_or(0.0).clamp(-EQ_MAX_DB, EQ_MAX_DB);
        }
        self.version.fetch_add(1, Ordering::Release);
    }
}

/// 10-band peaking EQ over any interleaved source. Flat bands are skipped, so a flat EQ is an exact
/// pass-through.
pub struct Equalizer<S> {
    inner: S,
    ctl: Arc<EqControl>,
    seen: u64,
    rate: u32,
    bands: Vec<(usize, Coefs)>,
    state: Vec<[Biquad; 10]>,
    ch: usize,
    count: usize,
}

impl<S: Source<Item = f32>> Equalizer<S> {
    pub fn new(inner: S, ctl: Arc<EqControl>) -> Self {
        let mut eq = Self { inner, ctl, seen: u64::MAX, rate: 0, bands: vec![], state: vec![], ch: 0, count: 0 };
        eq.refresh();
        eq
    }

    fn refresh(&mut self) {
        let version = self.ctl.version.load(Ordering::Acquire);
        let rate = self.inner.sample_rate();
        let channels = self.inner.channels().max(1) as usize;
        if version == self.seen && rate == self.rate && channels == self.state.len() { return }
        let gains = *self.ctl.gains.lock().unwrap();
        self.bands = EQ_FREQS.iter().zip(gains).enumerate()
            .filter_map(|(i, (f, g))| Coefs::peaking(*f, g, rate).map(|c| (i, c)))
            .collect();
        // Keep filter memory across coefficient changes (no restart, no click from zeroed state).
        self.state.resize(channels, [Biquad::default(); 10]);
        self.seen = version;
        self.rate = rate;
    }
}

impl<S: Source<Item = f32>> Iterator for Equalizer<S> {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        if self.ch == 0 {
            if self.count == 0 { self.refresh() }
            self.count = (self.count + 1) % BLOCK;
        }
        let x = self.inner.next()?;
        let ch = self.ch;
        self.ch = (self.ch + 1) % self.state.len();
        if self.bands.is_empty() { return Some(x) }
        let st = &mut self.state[ch];
        let y = self.bands.iter().fold(x as f64, |y, (i, c)| st[*i].run(c, y));
        Some(y as f32)
    }
}

impl<S: Source<Item = f32>> Source for Equalizer<S> {
    fn current_frame_len(&self) -> Option<usize> { self.inner.current_frame_len() }
    fn channels(&self) -> u16 { self.inner.channels() }
    fn sample_rate(&self) -> u32 { self.inner.sample_rate() }
    fn total_duration(&self) -> Option<Duration> { None }
}

// ---------------------------------------------------------------- limiter

/// Stereo-linked peak limiter with instant attack and exponential release. Output never exceeds
/// `THRESHOLD`; below it the signal passes untouched. Guards positive ReplayGain and EQ boosts.
pub struct Limiter<S> {
    inner: S,
    env: f32,
    release: f32,
    frame: Vec<f32>,
    pos: usize,
}

impl<S: Source<Item = f32>> Limiter<S> {
    pub const THRESHOLD: f32 = 0.98;

    pub fn new(inner: S) -> Self {
        let release = (-1.0 / (0.08 * inner.sample_rate().max(1) as f32)).exp();
        let frame = Vec::with_capacity(inner.channels() as usize);
        Self { inner, env: 0.0, release, frame, pos: 0 }
    }
}

impl<S: Source<Item = f32>> Iterator for Limiter<S> {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        if self.pos >= self.frame.len() {
            self.frame.clear();
            self.pos = 0;
            for _ in 0..self.inner.channels().max(1) {
                self.frame.push(self.inner.next()?);
            }
            let peak = self.frame.iter().fold(0f32, |m, x| m.max(x.abs()));
            self.env = peak.max(self.env * self.release);
            if self.env > Self::THRESHOLD {
                let g = Self::THRESHOLD / self.env;
                self.frame.iter_mut().for_each(|x| *x *= g);
            }
        }
        self.pos += 1;
        Some(self.frame[self.pos - 1])
    }
}

impl<S: Source<Item = f32>> Source for Limiter<S> {
    fn current_frame_len(&self) -> Option<usize> { self.inner.current_frame_len() }
    fn channels(&self) -> u16 { self.inner.channels() }
    fn sample_rate(&self) -> u32 { self.inner.sample_rate() }
    fn total_duration(&self) -> Option<Duration> { None }
}

// ---------------------------------------------------------------- speed

/// Playback-rate control shared between the UI and the audio thread (f32 bits).
#[derive(Debug)]
pub struct Rate(AtomicU32);

impl Default for Rate {
    fn default() -> Self { Self(AtomicU32::new(1f32.to_bits())) }
}

impl Rate {
    pub fn get(&self) -> f32 { f32::from_bits(self.0.load(Ordering::Relaxed)) }
    pub fn set(&self, r: f32) { self.0.store(r.clamp(0.5, 2.0).to_bits(), Ordering::Relaxed) }
}

/// Variable-speed playback by continuous linear interpolation (like rodio's `speed`, pitch follows
/// tempo: ±3 % is about half a semitone). Unlike rodio's, the factor is read from a shared atomic
/// every output frame and interpolation runs across rate changes, so changes are smooth and the
/// consumed/produced ratio is exact (no frames lost at converter restarts). Output keeps the inner
/// sample rate; at 1.0× it is a bit-exact pass-through.
pub struct Speed<S> {
    inner: S,
    rate: Arc<Rate>,
    a: Vec<f32>,
    b: Vec<f32>,
    frac: f64,
    out: Vec<f32>,
    oi: usize,
    started: bool,
}

impl<S: Source<Item = f32>> Speed<S> {
    pub fn new(inner: S, rate: Arc<Rate>) -> Self {
        let ch = inner.channels().max(1) as usize;
        Self { inner, rate, a: vec![0.0; ch], b: vec![0.0; ch], frac: 0.0, out: vec![0.0; ch], oi: ch, started: false }
    }

    fn read(inner: &mut S, f: &mut [f32]) -> Option<()> {
        for x in f.iter_mut() { *x = inner.next()? }
        Some(())
    }
}

impl<S: Source<Item = f32>> Iterator for Speed<S> {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        if self.oi >= self.out.len() {
            if !self.started {
                Self::read(&mut self.inner, &mut self.a)?;
                Self::read(&mut self.inner, &mut self.b)?;
                self.started = true;
            }
            let f = self.frac as f32;
            for ((o, a), b) in self.out.iter_mut().zip(&self.a).zip(&self.b) { *o = a + (b - a) * f }
            self.frac += self.rate.get() as f64;
            while self.frac >= 1.0 {
                self.frac -= 1.0;
                std::mem::swap(&mut self.a, &mut self.b);
                Self::read(&mut self.inner, &mut self.b)?;
            }
            self.oi = 0;
        }
        self.oi += 1;
        Some(self.out[self.oi - 1])
    }
}

impl<S: Source<Item = f32>> Source for Speed<S> {
    fn current_frame_len(&self) -> Option<usize> { None }
    fn channels(&self) -> u16 { self.inner.channels() }
    fn sample_rate(&self) -> u32 { self.inner.sample_rate() }
    fn total_duration(&self) -> Option<Duration> { None }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rodio::source::SineWave;

    const RATE: u32 = 48_000;

    fn rms(x: &[f32]) -> f32 { (x.iter().map(|v| v * v).sum::<f32>() / x.len() as f32).sqrt() }
    fn db(r: f32) -> f32 { 20.0 * r.log10() }

    /// Mono 48 kHz sine through the EQ; returns (input rms, output rms) after the filters settle.
    fn through_eq(freq: f32, gains: &[f32]) -> (f32, f32) {
        let ctl = Arc::new(EqControl::default());
        ctl.set(gains);
        let input: Vec<f32> = SineWave::new(freq).take(RATE as usize).collect();
        let out: Vec<f32> = Equalizer::new(SineWave::new(freq), ctl).take(RATE as usize).collect();
        let settle = RATE as usize / 4;
        (rms(&input[settle..]), rms(&out[settle..]))
    }

    #[test]
    fn flat_eq_is_identity() {
        let ctl = Arc::new(EqControl::default());
        let a: Vec<f32> = SineWave::new(440.0).take(10_000).collect();
        let b: Vec<f32> = Equalizer::new(SineWave::new(440.0), ctl.clone()).take(10_000).collect();
        assert!(a.iter().zip(&b).all(|(x, y)| (x - y).abs() < 1e-6));
        // All bands explicitly at 0 dB is also flat.
        ctl.set(&[0.0; 10]);
        let c: Vec<f32> = Equalizer::new(SineWave::new(440.0), ctl).take(10_000).collect();
        assert!(a.iter().zip(&c).all(|(x, y)| (x - y).abs() < 1e-6));
    }

    #[test]
    fn six_db_band_boosts_its_frequency() {
        let mut g = [0.0; 10];
        g[5] = 6.0; // 1 kHz
        let (i, o) = through_eq(1000.0, &g);
        let gain = db(o / i);
        assert!((gain - 6.0).abs() < 0.3, "1 kHz gain {gain} dB");
        // Two octaves away the boost is mostly gone.
        let (i, o) = through_eq(4000.0, &g);
        assert!(db(o / i).abs() < 1.0);
        // Cuts work too.
        g[5] = -6.0;
        let (i, o) = through_eq(1000.0, &g);
        assert!((db(o / i) + 6.0).abs() < 0.3);
    }

    #[test]
    fn eq_changes_apply_without_restart() {
        let ctl = Arc::new(EqControl::default());
        let mut eq = Equalizer::new(SineWave::new(1000.0), ctl.clone());
        let before: Vec<f32> = eq.by_ref().take(RATE as usize / 2).collect();
        let mut g = [0.0; 10];
        g[5] = 6.0;
        ctl.set(&g);
        let after: Vec<f32> = eq.by_ref().take(RATE as usize).collect();
        let gain = db(rms(&after[RATE as usize / 4..]) / rms(&before));
        assert!((gain - 6.0).abs() < 0.3, "{gain}");
    }

    #[test]
    fn crossfade_curve_is_equal_power() {
        for i in 0..=100 {
            let (a, b) = equal_power(i as f32 / 100.0);
            assert!((a * a + b * b - 1.0).abs() < 1e-5);
        }
        assert_eq!(equal_power(0.0), (1.0, 0.0));
        let (a, b) = equal_power(1.0);
        assert!(a.abs() < 1e-6 && (b - 1.0).abs() < 1e-6);
    }

    #[test]
    fn limiter_caps_peaks_and_passes_quiet_audio() {
        let loud: Vec<f32> = Limiter::new(SineWave::new(440.0).amplify(2.0)).take(RATE as usize).collect();
        assert!(loud.iter().all(|x| x.abs() <= Limiter::<SineWave>::THRESHOLD + 1e-6));
        assert!(rms(&loud) > 0.5);
        let a: Vec<f32> = SineWave::new(440.0).amplify(0.5).take(10_000).collect();
        let b: Vec<f32> = Limiter::new(SineWave::new(440.0).amplify(0.5)).take(10_000).collect();
        assert_eq!(a, b);
    }

    #[test]
    fn speed_is_exact_passthrough_at_1_and_resamples_otherwise() {
        let rate = Arc::new(Rate::default());
        let a: Vec<f32> = SineWave::new(440.0).take(1000).collect();
        let b: Vec<f32> = Speed::new(SineWave::new(440.0), rate.clone()).take(1000).collect();
        assert_eq!(a, b);
        // At 2× a finite source of 1000 frames yields ~500.
        rate.set(2.0);
        let finite = || rodio::buffer::SamplesBuffer::new(1, RATE, a.clone());
        assert!((Speed::new(finite(), rate.clone()).count() as i64 - 500).abs() <= 2);
        rate.set(0.5);
        assert!((Speed::new(finite(), rate).count() as i64 - 2000).abs() <= 4);
    }
}
