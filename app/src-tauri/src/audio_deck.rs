//! Track pipeline and mixer of the desktop engine.
//!
//! Each track is decoded on its own thread ("producer") into a bounded queue of stereo chunks at the
//! output sample rate. The audio callback only pops ready chunks, so a preloaded next track is
//! already decoded when the current one ends: gapless concatenation happens inside one render
//! block, and a crossfade overlaps the tail of the current track with the head of the next.
//! Positions count frames actually handed to the device, tagged with their place in the track.
use std::{
    collections::VecDeque,
    sync::{
        atomic::{AtomicBool, AtomicUsize, Ordering},
        Arc, Condvar, Mutex,
    },
    time::{Duration, Instant},
};

use rodio::Source;

use super::dsp::{equal_power, BLOCK};

/// The engine mixes in stereo at the device rate.
pub const CH: usize = 2;

// ---------------------------------------------------------------- decoded-audio pipe

struct Chunk {
    /// Track position of the first frame, in output-rate frames.
    start: u64,
    samples: Vec<f32>,
}

#[derive(Default)]
struct PipeState {
    q: VecDeque<Chunk>,
    frames: usize,
    eof: bool,
    error: Option<String>,
    seek: Option<u64>,
    gen: u64,
    closed: bool,
}

#[derive(Default)]
pub struct Pipe { s: Mutex<PipeState>, cv: Condvar }

impl Pipe {
    /// Waits until `frames` are decoded, the stream ended, or `timeout` passed (pre-buffering).
    pub fn wait_buffered(&self, frames: usize, timeout: Duration) -> Result<(), String> {
        let deadline = Instant::now() + timeout;
        let mut s = self.s.lock().unwrap();
        loop {
            if let Some(e) = &s.error {
                if s.q.is_empty() { return Err(e.clone()) }
            }
            let now = Instant::now();
            if s.frames >= frames || s.eof || now >= deadline { return Ok(()) }
            s = self.cv.wait_timeout(s, deadline - now).unwrap().0;
        }
    }
}

/// A decoder as seen by the producer thread.
pub trait Frames: Send + 'static {
    fn channels(&self) -> usize;
    fn rate(&self) -> u32;
    /// Next block of interleaved samples; `Ok(None)` at the end.
    fn read(&mut self) -> Result<Option<Vec<f32>>, String>;
    /// Positions the stream so the next `read` starts exactly at `ms`.
    fn seek(&mut self, ms: u64) -> Result<(), String>;
}

/// Starts decoding `src` on its own thread. `cap` bounds the decoded-ahead frames; it is read live
/// so it can follow the crossfade length (the tail must be decoded before the fade starts).
pub fn spawn(src: impl Frames, out_rate: u32, start_ms: u64, cap: Arc<AtomicUsize>) -> Arc<Pipe> {
    let pipe = Arc::new(Pipe::default());
    if start_ms > 0 { pipe.s.lock().unwrap().seek = Some(start_ms) }
    let p = pipe.clone();
    std::thread::spawn(move || produce(src, out_rate, &p, &cap));
    pipe
}

fn produce(mut src: impl Frames, out_rate: u32, pipe: &Pipe, cap: &AtomicUsize) {
    let ch = src.channels();
    let mut rs = Resampler::new(src.rate(), out_rate);
    let mut pos = 0u64;
    loop {
        let (gen, seek) = {
            let mut s = pipe.s.lock().unwrap();
            loop {
                if s.closed { return }
                if s.seek.is_some() || (!s.eof && s.frames < cap.load(Ordering::Relaxed)) { break }
                s = pipe.cv.wait_timeout(s, Duration::from_millis(100)).unwrap().0;
            }
            (s.gen, s.seek.take())
        };
        if let Some(ms) = seek {
            let r = src.seek(ms);
            rs = Resampler::new(src.rate(), out_rate);
            pos = ms * out_rate as u64 / 1000;
            if let Err(e) = r {
                let mut s = pipe.s.lock().unwrap();
                if s.gen == gen { s.error = Some(e); s.eof = true }
            }
            pipe.cv.notify_all();
            continue;
        }
        let res = src.read().map(|o| o.map(|raw| rs.process(to_stereo(&raw, ch))));
        let mut s = pipe.s.lock().unwrap();
        if s.gen != gen || s.seek.is_some() { continue } // a seek arrived meanwhile: drop this block
        match res {
            Ok(Some(out)) => {
                let n = out.len() / CH;
                if n > 0 {
                    s.q.push_back(Chunk { start: pos, samples: out });
                    s.frames += n;
                    pos += n as u64;
                }
            }
            Ok(None) => s.eof = true,
            Err(e) => { s.error = Some(e); s.eof = true }
        }
        drop(s);
        pipe.cv.notify_all();
    }
}

fn to_stereo(raw: &[f32], ch: usize) -> Vec<f32> {
    match ch {
        0 => vec![],
        1 => raw.iter().flat_map(|&x| [x, x]).collect(),
        2 => raw.to_vec(),
        _ => raw.chunks_exact(ch).flat_map(|f| [f[0], f[1]]).collect(), // front left/right
    }
}

/// Streaming linear-interpolation resampler for stereo (same quality as rodio's converter).
struct Resampler { step: f64, pos: f64, prev: [f32; 2] }

impl Resampler {
    fn new(from: u32, to: u32) -> Self { Self { step: from as f64 / to.max(1) as f64, pos: 0.0, prev: [0.0; 2] } }

    fn process(&mut self, input: Vec<f32>) -> Vec<f32> {
        let n = input.len() / CH;
        if self.step == 1.0 || n == 0 { return input }
        let prev = self.prev;
        let frame = |i: isize| if i < 0 { prev } else { [input[i as usize * 2], input[i as usize * 2 + 1]] };
        let mut out = Vec::with_capacity(((n as f64 / self.step) as usize + 2) * CH);
        // `pos` is in input frames relative to this chunk; -1 is the last frame of the previous one.
        while self.pos < (n - 1) as f64 {
            let i = self.pos.floor();
            let f = (self.pos - i) as f32;
            let (a, b) = (frame(i as isize), frame(i as isize + 1));
            out.extend([a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f]);
            self.pos += self.step;
        }
        self.pos -= n as f64;
        self.prev = frame(n as isize - 1);
        out
    }
}

// ---------------------------------------------------------------- track (consumer side)

pub struct Track {
    pub url: String,
    gain: f32,
    pipe: Arc<Pipe>,
    chunk: Option<Chunk>,
    idx: usize,
    /// Track position of the next frame to play, in output-rate frames.
    pub pos: u64,
}

impl Track {
    pub fn new(url: String, gain_db: f32, pipe: Arc<Pipe>, start_frames: u64) -> Self {
        Self { url, gain: 10f32.powf(gain_db / 20.0), pipe, chunk: None, idx: 0, pos: start_frames }
    }

    /// Copies up to `out.len() / 2` frames; returns (frames, finished). Never blocks on decoding.
    fn pull(&mut self, out: &mut [f32]) -> (usize, bool) {
        let want = out.len() / CH;
        let mut got = 0;
        while got < want {
            let empty = match &self.chunk { Some(c) => self.idx * CH >= c.samples.len(), None => true };
            if empty {
                let mut s = self.pipe.s.lock().unwrap();
                let Some(c) = s.q.pop_front() else { return (got, s.eof) };
                s.frames -= c.samples.len() / CH;
                drop(s);
                self.pipe.cv.notify_all();
                self.pos = c.start;
                self.idx = 0;
                self.chunk = Some(c);
            }
            let c = self.chunk.as_ref().unwrap();
            let n = (c.samples.len() / CH - self.idx).min(want - got);
            out[got * CH..(got + n) * CH].copy_from_slice(&c.samples[self.idx * CH..(self.idx + n) * CH]);
            self.idx += n;
            got += n;
            self.pos += n as u64;
        }
        (got, false)
    }

    /// Frames left once the whole track is decoded; `None` while decoding is still ahead.
    fn remaining(&self) -> Option<u64> {
        let s = self.pipe.s.lock().unwrap();
        let in_chunk = self.chunk.as_ref().map_or(0, |c| c.samples.len() / CH - self.idx);
        s.eof.then_some((s.frames + in_chunk) as u64)
    }

    fn seek(&mut self, ms: u64, out_rate: u32) {
        let mut s = self.pipe.s.lock().unwrap();
        s.q.clear();
        s.frames = 0;
        s.eof = false;
        s.error = None;
        s.seek = Some(ms);
        s.gen += 1;
        drop(s);
        self.pipe.cv.notify_all();
        self.chunk = None;
        self.pos = ms * out_rate as u64 / 1000;
    }
}

impl Drop for Track {
    fn drop(&mut self) {
        let mut s = self.pipe.s.lock().unwrap();
        s.closed = true;
        s.q.clear();
        drop(s);
        self.pipe.cv.notify_all();
    }
}

// ---------------------------------------------------------------- deck (mixer)

#[derive(Debug, PartialEq)]
pub enum Event {
    /// The preloaded track took over (gapless or at the start of a crossfade).
    Switched(String),
    /// The current track finished and nothing was preloaded.
    Ended,
}

struct Fade { out: Track, len: u64, at: u64 }

pub struct Deck {
    pub out_rate: u32,
    pub cur: Option<Track>,
    pub next: Option<Track>,
    fade: Option<Fade>,
    pub playing: bool,
    /// Crossfade length in frames (0 = gapless only).
    pub xfade: u64,
    pub volume: f32,
    vol_now: f32,
    /// Earliest valid position: the last load/seek/switch target.
    pub base: u64,
    pub events: Vec<Event>,
    tmp: Vec<f32>,
}

impl Deck {
    pub fn new(out_rate: u32) -> Self {
        Self { out_rate, cur: None, next: None, fade: None, playing: false, xfade: 0, volume: 1.0, vol_now: 1.0, base: 0, events: vec![], tmp: vec![] }
    }

    pub fn load(&mut self, t: Track) {
        self.base = t.pos;
        self.cur = Some(t);
        self.fade = None;
        self.playing = false;
    }

    /// Makes the preloaded track current (manual skip to it); false if `url` isn't preloaded.
    pub fn promote(&mut self, url: &str) -> bool {
        if self.next.as_ref().is_none_or(|n| n.url != url) { return false }
        let t = self.next.take().unwrap();
        self.load(t);
        true
    }

    pub fn seek(&mut self, ms: u64) {
        self.fade = None;
        if let Some(c) = &mut self.cur {
            c.seek(ms, self.out_rate);
            self.base = c.pos;
        }
    }

    pub fn position(&self) -> u64 { self.cur.as_ref().map_or(0, |c| c.pos) }

    fn maybe_crossfade(&mut self) {
        if self.xfade == 0 || self.fade.is_some() || self.next.is_none() { return }
        let Some(cur) = &self.cur else { return };
        // Never fade more than the half of the track that is left (short tracks).
        match cur.remaining() {
            Some(rem) if rem <= self.xfade && rem <= cur.pos => {
                let out = self.cur.take().unwrap();
                self.switch();
                if rem > 0 { self.fade = Some(Fade { out, len: rem, at: 0 }) }
            }
            _ => {}
        }
    }

    fn switch(&mut self) {
        let nx = self.next.take().unwrap();
        self.events.push(Event::Switched(nx.url.clone()));
        self.base = nx.pos;
        self.cur = Some(nx);
    }

    /// Fills one interleaved stereo block. Returns whether playback advanced.
    pub fn render(&mut self, out: &mut [f32]) -> bool {
        out.fill(0.0);
        let n = out.len() / CH;
        if !self.playing || n == 0 { return false }
        self.tmp.resize(out.len(), 0.0);
        self.maybe_crossfade();

        // Outgoing side of a crossfade (cos curve), progress measured in output frames.
        let mut fade_in = None;
        if let Some(f) = &mut self.fade {
            let (got, finished) = f.out.pull(&mut self.tmp[..n * CH]);
            for i in 0..got {
                let g = f.out.gain * equal_power((f.at + i as u64) as f32 / f.len as f32).0;
                out[i * 2] += self.tmp[i * 2] * g;
                out[i * 2 + 1] += self.tmp[i * 2 + 1] * g;
            }
            fade_in = Some((f.at, f.len));
            f.at += n as u64;
            if finished || f.at >= f.len { self.fade = None }
        }

        let mut done = 0;
        while done < n {
            let Some(cur) = self.cur.as_mut() else { break };
            let (got, finished) = cur.pull(&mut self.tmp[..(n - done) * CH]);
            for i in 0..got {
                let k = (done + i) as u64;
                let fi = match fade_in {
                    Some((at, len)) if at + k < len => equal_power((at + k) as f32 / len as f32).1,
                    _ => 1.0,
                };
                let g = cur.gain * fi;
                out[(done + i) * 2] += self.tmp[i * 2] * g;
                out[(done + i) * 2 + 1] += self.tmp[i * 2 + 1] * g;
            }
            done += got;
            if !finished { break } // block complete, or decoder behind (underrun → silence)
            if self.next.is_none() {
                self.events.push(Event::Ended);
                self.playing = false;
                break;
            }
            // Gapless: the next track continues in this very block.
            fade_in = None;
            self.switch();
        }

        // Master volume, smoothed over ~10 ms so slider moves don't click.
        let k = 1.0 - (-1.0 / (0.01 * self.out_rate as f32)).exp();
        for f in out.chunks_exact_mut(CH) {
            self.vol_now += (self.volume - self.vol_now) * k;
            f[0] *= self.vol_now;
            f[1] *= self.vol_now;
        }
        true
    }
}

// ---------------------------------------------------------------- rodio source + clock

/// The deck as a rodio `Source` (stereo, output rate), rendered in blocks of `BLOCK` frames.
/// `left` tells the audio callback how many rendered frames haven't been handed out yet, so the
/// position it publishes counts only frames that actually went to the device.
pub struct DeckSource {
    deck: Arc<Mutex<Deck>>,
    rate: u32,
    buf: Vec<f32>,
    idx: usize,
    live: bool,
    pub left: Arc<AtomicUsize>,
    /// Set by the callback on transport changes: drop the rest of the rendered block.
    pub flush: Arc<AtomicBool>,
}

impl DeckSource {
    pub fn new(deck: Arc<Mutex<Deck>>) -> Self {
        let rate = deck.lock().unwrap().out_rate;
        Self { deck, rate, buf: vec![0.0; BLOCK * CH], idx: BLOCK * CH, live: false, left: Arc::default(), flush: Arc::default() }
    }
}

impl Iterator for DeckSource {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        if self.idx.is_multiple_of(CH) {
            if self.flush.load(Ordering::Relaxed) {
                self.flush.store(false, Ordering::Relaxed);
                self.idx = self.buf.len();
            }
            if self.idx >= self.buf.len() {
                self.live = self.deck.lock().unwrap().render(&mut self.buf);
                self.idx = 0;
            }
        }
        let x = self.buf[self.idx];
        self.idx += 1;
        if self.idx.is_multiple_of(CH) {
            let left = if self.live { (self.buf.len() - self.idx) / CH } else { 0 };
            self.left.store(left, Ordering::Relaxed);
        }
        Some(x)
    }
}

impl Source for DeckSource {
    fn current_frame_len(&self) -> Option<usize> { None }
    fn channels(&self) -> u16 { CH as u16 }
    fn sample_rate(&self) -> u32 { self.rate }
    fn total_duration(&self) -> Option<Duration> { None }
}

/// Snapshot published by every audio callback; `position()` interpolates from it.
#[derive(Clone, Copy, Debug)]
pub struct Clock {
    /// Last command sequence number the audio thread applied.
    pub applied: u64,
    /// Track position (frames) of the first frame of the buffer being filled.
    pub pos: u64,
    pub base: u64,
    /// Track frames that buffer consumes.
    pub span: u64,
    /// When the buffer's first frame reaches the DAC (cpal's playback timestamp).
    pub play_at: Instant,
    pub playing: bool,
    pub rate: f32,
    pub out_rate: u32,
}

impl Clock {
    pub fn new(out_rate: u32) -> Self {
        Self { applied: 0, pos: 0, base: 0, span: 0, play_at: Instant::now(), playing: false, rate: 1.0, out_rate }
    }

    /// Heard position in ms at `now`: frames before `play_at` are still in flight, frames after it
    /// advance at `rate`. Clamped to [last seek/switch, end of the rendered buffer].
    pub fn at(&self, now: Instant) -> f64 {
        let mut p = self.pos as f64;
        if self.playing {
            let dt = if now >= self.play_at { (now - self.play_at).as_secs_f64() } else { -(self.play_at - now).as_secs_f64() };
            p = (p + dt * self.out_rate as f64 * self.rate as f64).max(self.base as f64).min((self.pos + self.span) as f64);
        }
        p * 1000.0 / self.out_rate.max(1) as f64
    }
}

#[cfg(test)]
mod tests {
    use super::super::dsp::{Rate, Speed};
    use super::*;
    use rodio::source::UniformSourceIterator;

    /// Finite stereo test tone that never hits exact zero.
    struct Tone { rate: u32, freq: f32, len: usize, at: usize }

    impl Tone {
        fn sample(&self, frame: usize) -> f32 { 0.6 + 0.3 * (frame as f32 * self.freq * std::f32::consts::TAU / self.rate as f32).sin() }
    }

    impl Frames for Tone {
        fn channels(&self) -> usize { 2 }
        fn rate(&self) -> u32 { self.rate }
        fn read(&mut self) -> Result<Option<Vec<f32>>, String> {
            if self.at >= self.len { return Ok(None) }
            let n = 1000.min(self.len - self.at);
            let v = (self.at..self.at + n).flat_map(|i| [self.sample(i), self.sample(i)]).collect();
            self.at += n;
            Ok(Some(v))
        }
        fn seek(&mut self, ms: u64) -> Result<(), String> {
            self.at = ms as usize * self.rate as usize / 1000;
            Ok(())
        }
    }

    const R: u32 = 48_000;

    fn track(url: &str, rate: u32, freq: f32, len: usize) -> Track {
        let pipe = spawn(Tone { rate, freq, len, at: 0 }, R, 0, Arc::new(AtomicUsize::new(usize::MAX)));
        pipe.wait_buffered(usize::MAX, Duration::from_secs(5)).unwrap();
        Track::new(url.into(), 0.0, pipe, 0)
    }

    fn play_all(d: &mut Deck) -> Vec<f32> {
        let mut out = vec![];
        let mut block = vec![0.0; BLOCK * CH];
        while d.playing {
            d.render(&mut block);
            out.extend_from_slice(&block);
        }
        out
    }

    #[test]
    fn gapless_concatenation_is_continuous() {
        let (a, b) = (Tone { rate: R, freq: 440.0, len: 30_011, at: 0 }, Tone { rate: R, freq: 660.0, len: 20_000, at: 0 });
        let expected: Vec<f32> = (0..a.len).map(|i| a.sample(i)).chain((0..b.len).map(|i| b.sample(i))).collect();
        let mut d = Deck::new(R);
        d.load(track("a", R, 440.0, 30_011));
        d.next = Some(track("b", R, 660.0, 20_000));
        d.playing = true;
        let out = play_all(&mut d);
        assert_eq!(d.events, vec![Event::Switched("b".into()), Event::Ended]);
        let left: Vec<f32> = out.chunks(2).map(|f| f[0]).collect();
        // Exactly the two tracks back to back, then the silent remainder of the last block.
        assert_eq!(&left[..expected.len()], &expected[..]);
        assert!(left[expected.len()..].iter().all(|x| *x == 0.0));
        assert_eq!(d.position(), 20_000);
    }

    #[test]
    fn gapless_across_sample_rates_has_no_gap() {
        let mut d = Deck::new(R);
        d.load(track("a", 44_100, 440.0, 44_100));
        d.next = Some(track("b", 48_000, 440.0, 48_000));
        d.playing = true;
        let left: Vec<f32> = play_all(&mut d).chunks(2).map(|f| f[0]).collect();
        let audible = left.iter().position(|x| *x == 0.0).unwrap();
        // 1 s of 44.1 kHz resampled to 48 kHz plus 1 s at 48 kHz, no zero sample in between.
        assert!((audible as i64 - 96_000).abs() <= 2, "{audible}");
        assert!(left[..audible].iter().all(|x| *x > 0.2));
    }

    #[test]
    fn crossfade_overlaps_tail_and_head() {
        let fade = 4_800;
        let mut d = Deck::new(R);
        d.xfade = fade;
        d.load(track("a", R, 440.0, 48_000));
        d.next = Some(track("b", R, 440.0, 48_000));
        d.playing = true;
        let out = play_all(&mut d);
        let audible = out.chunks(2).position(|f| f[0] == 0.0).unwrap() as u64;
        // Overlap within one render block of the requested length.
        assert!(audible <= 96_000 - fade + BLOCK as u64 && audible >= 96_000 - fade, "{audible}");
        assert_eq!(d.events, vec![Event::Switched("b".into()), Event::Ended]);
    }

    #[test]
    fn seek_restarts_decoding_at_target() {
        let t = Tone { rate: R, freq: 440.0, len: 96_000, at: 0 };
        let want: Vec<f32> = (48_000..48_000 + 100).map(|i| t.sample(i)).collect();
        let mut d = Deck::new(R);
        d.load(track("a", R, 440.0, 96_000));
        d.playing = true;
        let mut block = vec![0.0; BLOCK * CH];
        d.render(&mut block);
        d.seek(1000);
        assert_eq!(d.position(), 48_000);
        d.cur.as_ref().unwrap().pipe.wait_buffered(1000, Duration::from_secs(5)).unwrap();
        d.render(&mut block);
        let got: Vec<f32> = block.chunks(2).take(100).map(|f| f[0]).collect();
        assert_eq!(got, want);
        assert_eq!(d.position(), 48_000 + BLOCK as u64);
    }

    #[test]
    fn position_counts_content_frames_under_rate_changes() {
        let deck = Arc::new(Mutex::new(Deck::new(R)));
        {
            let mut d = deck.lock().unwrap();
            d.load(track("a", R, 440.0, 10 * R as usize));
            d.playing = true;
        }
        let src = DeckSource::new(deck.clone());
        let left = src.left.clone();
        let rate = Arc::new(Rate::default());
        let mut out = UniformSourceIterator::<_, f32>::new(Speed::new(src, rate.clone()), 2, R);
        let played = || deck.lock().unwrap().position() - left.load(Ordering::Relaxed) as u64;

        for _ in 0..R { out.next(); out.next(); } // 1 s of device time at 1.0×
        assert!((played() as i64 - R as i64).abs() <= 4, "{}", played());
        rate.set(1.03);
        for _ in 0..R { out.next(); out.next(); } // 1 s at 1.03×
        let want = R as f64 * 2.03;
        assert!((played() as f64 - want).abs() <= 4.0, "{} vs {want}", played());
        rate.set(0.97);
        for _ in 0..R { out.next(); out.next(); }
        let want = R as f64 * 3.0;
        assert!((played() as f64 - want).abs() <= 4.0, "{} vs {want}", played());
    }

    #[test]
    fn clock_interpolates_and_clamps() {
        let t0 = Instant::now();
        let c = Clock { applied: 0, pos: 48_000, base: 0, span: 480, play_at: t0 + Duration::from_millis(20), playing: true, rate: 1.0, out_rate: R };
        assert!((c.at(t0 + Duration::from_millis(20)) - 1000.0).abs() < 1e-6);
        assert!((c.at(t0 + Duration::from_millis(25)) - 1005.0).abs() < 1e-6);
        assert!((c.at(t0) - 980.0).abs() < 1e-6); // still in flight
        assert!((c.at(t0 + Duration::from_secs(1)) - 1010.0).abs() < 1e-6); // capped at the buffer end
        let c = Clock { rate: 1.5, base: 48_000, ..c };
        assert!((c.at(t0 + Duration::from_millis(24)) - 1006.0).abs() < 1e-6);
        assert!((c.at(t0) - 1000.0).abs() < 1e-6); // not before the seek target
        let c = Clock { playing: false, ..c };
        assert_eq!(c.at(t0 + Duration::from_secs(5)), 1000.0);
    }
}
