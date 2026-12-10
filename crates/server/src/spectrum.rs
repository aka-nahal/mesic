//! Visualizer spectrum timelines: a compact per-track "MSPC" binary (25 frames per second of
//! 32 band levels plus a loudness level and an onset strength) that clients index by playback
//! position, so the visuals follow the actual song on every platform without tapping the audio
//! output.
//!
//! Built on demand by a `mesic-server spectrum-audio <file> [ffmpeg]` child (nice 5, 60 s
//! timeout, at most [`SPECTRUM_LIVE`] at once, one build per track however many requests wait)
//! and cached in `track_spectra`, evicted least-recently-used above `spectrum_cache_mb`. A build
//! runs in its own task: a client that gives up waiting does not cancel it, and the next request
//! finds the result. A file the decoder rejects fails for good (until it changes); a passing
//! failure (timeout, no process, file away) is tried again after [`RETRY_TRANSIENT_AFTER`].
//!
//! Format v1 (little-endian):
//! ```text
//! 0  "MSPC"   4  version=1   5  bands=32   6  extra=2   7  reserved=0
//! 8  rate u32 (Hz of the analysed signal)   12 hop u32 (samples per frame, rate / 25)
//! 16 frames u32   20 ref_db f32 (the band dB that maps to 255)
//! 24 frames * [b0..b31 u8, level u8, onset u8]
//! ```
use crate::auth::AuthUser;
use crate::db::{now, setting};
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use axum::extract::{Path, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use mesic_core::Id;
use realfft::RealFftPlanner;
use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::Path as FsPath;
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;
use tokio::sync::{watch, Semaphore};

pub const VERSION: u8 = 1;
pub const BANDS: usize = 32;
/// Per-frame extra channels: level, onset.
pub const EXTRA: usize = 2;
pub const FPS: u32 = 25;
pub const HEADER_LEN: usize = 24;
pub const FRAME_LEN: usize = BANDS + EXTRA;
/// Builds running at once.
pub const SPECTRUM_LIVE: usize = 2;
const CHILD_TIMEOUT: Duration = Duration::from_secs(60);
/// Longest track analysed.
const MAX_SECONDS: u64 = 3 * 3600;
const DEFAULT_CACHE_MB: f64 = 256.0;
const KEY_CACHE_MB: &str = "spectrum_cache_mb";
/// `used_at` is only refreshed when older than this, so a play does not cost a write.
const TOUCH_AFTER: i64 = 3600;
/// Seconds before a build that failed for a passing reason is tried again.
pub const RETRY_TRANSIENT_AFTER: i64 = 3600;
/// Prefix of the stored `error` of such a build.
const TRANSIENT: &str = "transient: ";
/// Kept dynamic range of the band values.
const RANGE_DB: f32 = 60.0;
/// Band power below this (dBFS) is silence.
const FLOOR_DB: f32 = -100.0;
const LOW_HZ: f32 = 32.0;
const HIGH_HZ: f32 = 16_000.0;
/// Spectral tilt: +3 dB per octave around 1 kHz, so highs move as visibly as lows.
const TILT_DB_PER_OCTAVE: f32 = 3.0;
const MAX_CHANNELS: usize = 32;
const MAX_RATE: u32 = 768_000;
const MAX_PACKET_BYTES: usize = 16 << 20;
const FFMPEG_RATE: u32 = 22_050;

// ---------- analysis ----------

/// How one band reads the power spectrum.
#[derive(Clone, Copy)]
enum Band {
    /// Mean of bins `lo..hi`.
    Bins(usize, usize),
    /// Narrower than a bin: linear interpolation at fractional bin `k + t`.
    Interp(usize, f32),
}

/// Streaming analyser: push mono samples, then [`Analyzer::finish`] for the MSPC body. Only
/// about one FFT window of audio is kept; the per-frame band dB (128 B per frame) is kept
/// until the end because the normalisation needs the whole track.
pub struct Analyzer {
    rate: u32,
    hop: usize,
    n: usize,
    fft: Arc<dyn realfft::RealToComplex<f32>>,
    window: Vec<f32>,
    /// Power normalisation: a full-scale sine peaks at 0 dB.
    norm: f32,
    input: Vec<f32>,
    output: Vec<realfft::num_complex::Complex<f32>>,
    scratch: Vec<realfft::num_complex::Complex<f32>>,
    power: Vec<f32>,
    bands: Vec<Band>,
    tilt: [f32; BANDS],
    /// Samples from absolute index `buf_start` on.
    buf: Vec<f32>,
    buf_start: usize,
    total: usize,
    /// Band dB per frame (`NEG_INFINITY` below the floor).
    db: Vec<f32>,
    /// Frame RMS in dBFS.
    level: Vec<f32>,
}

impl Analyzer {
    pub fn new(rate: u32) -> Self {
        let rate = rate.max(1);
        let hop = (rate / FPS).max(1) as usize;
        let n = ((rate as f32 * 0.085).ceil() as usize)
            .next_power_of_two()
            .max(16);
        let fft = RealFftPlanner::<f32>::new().plan_fft_forward(n);
        let window: Vec<f32> = (0..n)
            .map(|i| 0.5 - 0.5 * (2.0 * std::f32::consts::PI * i as f32 / n as f32).cos())
            .collect();
        let gain = window.iter().sum::<f32>() / 2.0;
        let bin_hz = rate as f32 / n as f32;
        let high = HIGH_HZ.min(0.95 * rate as f32 / 2.0).max(LOW_HZ * 2.0);
        let ratio = (high / LOW_HZ).powf(1.0 / BANDS as f32);
        let mut bands = Vec::with_capacity(BANDS);
        let mut tilt = [0.0; BANDS];
        for (b, t) in tilt.iter_mut().enumerate() {
            let lo = LOW_HZ * ratio.powi(b as i32);
            let hi = lo * ratio;
            let centre = (lo * hi).sqrt();
            *t = TILT_DB_PER_OCTAVE * (centre / 1000.0).log2();
            let k0 = (lo / bin_hz).ceil() as usize;
            let k1 = ((hi / bin_hz).ceil() as usize).min(n / 2 + 1);
            bands.push(if k1 > k0 {
                Band::Bins(k0, k1)
            } else {
                let x = (centre / bin_hz).min((n / 2) as f32 - 1.0);
                Band::Interp(x.floor() as usize, x.fract())
            });
        }
        Analyzer {
            rate,
            hop,
            n,
            input: fft.make_input_vec(),
            output: fft.make_output_vec(),
            scratch: fft.make_scratch_vec(),
            fft,
            window,
            norm: 1.0 / (gain * gain),
            power: vec![0.0; n / 2 + 1],
            bands,
            tilt,
            buf: Vec::new(),
            buf_start: 0,
            total: 0,
            db: Vec::new(),
            level: Vec::new(),
        }
    }

    pub fn rate(&self) -> u32 {
        self.rate
    }

    /// Samples pushed so far.
    pub fn samples(&self) -> usize {
        self.total
    }

    pub fn push(&mut self, samples: &[f32]) {
        self.buf.extend(samples.iter().map(|s| {
            if s.is_finite() {
                s.clamp(-1.0, 1.0)
            } else {
                0.0
            }
        }));
        self.total += samples.len();
        // A frame is ready once its window's right half is in.
        while self.frames_done() * self.hop + self.n / 2 <= self.total {
            self.frame();
        }
        // Drop what no later frame needs (amortised).
        let keep_from = (self.frames_done() * self.hop).saturating_sub(self.n / 2);
        if keep_from - self.buf_start > 1 << 16 {
            self.buf.drain(..keep_from - self.buf_start);
            self.buf_start = keep_from;
        }
    }

    fn frames_done(&self) -> usize {
        self.level.len()
    }

    fn sample(&self, abs: isize) -> f32 {
        if abs < 0 || abs as usize >= self.total {
            return 0.0;
        }
        self.buf[abs as usize - self.buf_start]
    }

    fn frame(&mut self) {
        let c = (self.frames_done() * self.hop) as isize;
        let start = c - (self.n / 2) as isize;
        for j in 0..self.n {
            self.input[j] = self.sample(start + j as isize) * self.window[j];
        }
        let ok = self
            .fft
            .process_with_scratch(&mut self.input, &mut self.output, &mut self.scratch)
            .is_ok();
        for (p, x) in self.power.iter_mut().zip(&self.output) {
            *p = if ok { x.norm_sqr() * self.norm } else { 0.0 };
        }
        for (b, band) in self.bands.iter().enumerate() {
            let p = match *band {
                Band::Bins(k0, k1) => self.power[k0..k1].iter().sum::<f32>() / (k1 - k0) as f32,
                Band::Interp(k, t) => self.power[k] * (1.0 - t) + self.power[k + 1] * t,
            };
            let db = 10.0 * p.log10();
            self.db.push(if db.is_finite() && db > FLOOR_DB {
                db + self.tilt[b]
            } else {
                f32::NEG_INFINITY
            });
        }
        // RMS over the hop centred on the frame.
        let half = (self.hop / 2) as isize;
        let (lo, hi) = ((c - half).max(0), (c + half).min(self.total as isize));
        let mut sum = 0.0f64;
        for i in lo..hi {
            let s = self.sample(i) as f64;
            sum += s * s;
        }
        let ms = if hi > lo { sum / (hi - lo) as f64 } else { 0.0 };
        self.level.push((10.0 * ms.log10()) as f32);
    }

    /// The MSPC body for everything pushed (`ceil(samples / hop)` frames).
    pub fn finish(mut self) -> Vec<u8> {
        let frames = self.total.div_ceil(self.hop);
        while self.frames_done() < frames {
            self.frame();
        }
        let finite: Vec<f32> = self.db.iter().copied().filter(|d| d.is_finite()).collect();
        let ref_db = percentile(finite, 0.99).unwrap_or(0.0);
        let low = ref_db - RANGE_DB;
        let norm: Vec<f32> = self
            .db
            .iter()
            .map(|&d| {
                if d.is_finite() {
                    ((d - low) / RANGE_DB).clamp(0.0, 1.0)
                } else {
                    0.0
                }
            })
            .collect();
        let flux: Vec<f32> = (0..frames)
            .map(|f| {
                if f == 0 {
                    return 0.0;
                }
                let (prev, cur) = (
                    &norm[(f - 1) * BANDS..f * BANDS],
                    &norm[f * BANDS..(f + 1) * BANDS],
                );
                cur.iter().zip(prev).map(|(c, p)| (c - p).max(0.0)).sum()
            })
            .collect();
        let flux_ref = percentile(flux.clone(), 0.99).unwrap_or(0.0);
        let mut out = Vec::with_capacity(HEADER_LEN + frames * FRAME_LEN);
        out.extend_from_slice(b"MSPC");
        out.extend_from_slice(&[VERSION, BANDS as u8, EXTRA as u8, 0]);
        out.extend_from_slice(&self.rate.to_le_bytes());
        out.extend_from_slice(&(self.hop as u32).to_le_bytes());
        out.extend_from_slice(&(frames as u32).to_le_bytes());
        out.extend_from_slice(&ref_db.to_le_bytes());
        for f in 0..frames {
            out.extend(norm[f * BANDS..(f + 1) * BANDS].iter().map(|v| to_u8(*v)));
            out.push(to_u8((self.level[f] + 60.0) / 60.0));
            out.push(if flux_ref > 1e-6 {
                to_u8(flux[f] / flux_ref)
            } else {
                0
            });
        }
        out
    }
}

fn to_u8(v: f32) -> u8 {
    if v.is_finite() {
        (v.clamp(0.0, 1.0) * 255.0).round() as u8
    } else {
        0
    }
}

fn percentile(mut v: Vec<f32>, q: f32) -> Option<f32> {
    if v.is_empty() {
        return None;
    }
    let k = ((v.len() - 1) as f32 * q).round() as usize;
    let (_, x, _) = v.select_nth_unstable_by(k, f32::total_cmp);
    Some(*x)
}

/// The MSPC body of mono `samples` at `rate` Hz.
pub fn compute(samples: &[f32], rate: u32) -> Vec<u8> {
    let mut a = Analyzer::new(rate);
    a.push(samples);
    a.finish()
}

/// Header fields of an MSPC body: (rate, hop, frames, ref_db). `None` when the magic, version
/// or length is wrong.
pub fn parse_header(b: &[u8]) -> Option<(u32, u32, u32, f32)> {
    if b.len() < HEADER_LEN
        || &b[..4] != b"MSPC"
        || b[4] != VERSION
        || b[5] as usize != BANDS
        || b[6] as usize != EXTRA
    {
        return None;
    }
    let u = |o: usize| u32::from_le_bytes(b[o..o + 4].try_into().unwrap());
    let frames = u(16);
    (b.len() == HEADER_LEN + frames as usize * FRAME_LEN).then(|| {
        (
            u(8),
            u(12),
            frames,
            f32::from_le_bytes(b[20..24].try_into().unwrap()),
        )
    })
}

/// Decodes `path` (symphonia, or ffmpeg for formats it can't read) and analyses it.
pub fn analyze_file(path: &FsPath, ffmpeg: &str) -> Result<Vec<u8>, String> {
    let first = std::panic::catch_unwind(|| decode_symphonia(path));
    let err = match first {
        Ok(Ok(a)) => return Ok(a.finish()),
        Ok(Err(e)) => e,
        Err(_) => "decoder panicked".to_string(),
    };
    if !path.exists() {
        return Err("file not found".into());
    }
    match std::panic::catch_unwind(|| decode_ffmpeg(path, ffmpeg)) {
        Ok(Ok(a)) => Ok(a.finish()),
        Ok(Err(e2)) => Err(format!("{err}; ffmpeg: {e2}")),
        Err(_) => Err(format!("{err}; ffmpeg decoding panicked")),
    }
}

fn decode_symphonia(path: &FsPath) -> Result<Analyzer, String> {
    use symphonia::core::{
        audio::SampleBuffer, codecs::DecoderOptions, errors::Error, formats::FormatOptions,
        io::MediaSourceStream, meta::MetadataOptions, probe::Hint,
    };
    let file = std::fs::File::open(path).map_err(|e| e.to_string())?;
    let mss = MediaSourceStream::new(Box::new(file), Default::default());
    let mut hint = Hint::new();
    if let Some(e) = path.extension().and_then(|e| e.to_str()) {
        hint.with_extension(e);
    }
    let mut format = symphonia::default::get_probe()
        .format(
            &hint,
            mss,
            &FormatOptions::default(),
            &MetadataOptions::default(),
        )
        .map_err(|e| e.to_string())?
        .format;
    let track = format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec != symphonia::core::codecs::CODEC_TYPE_NULL)
        .ok_or("no audio track")?;
    let tid = track.id;
    let mut dec = symphonia::default::get_codecs()
        .make(&track.codec_params, &DecoderOptions::default())
        .map_err(|e| e.to_string())?;
    let mut an: Option<Analyzer> = None;
    let mut buf: Option<SampleBuffer<f32>> = None;
    let mut mono = Vec::new();
    loop {
        let packet = match format.next_packet() {
            Ok(p) => p,
            Err(Error::IoError(e)) if e.kind() == std::io::ErrorKind::UnexpectedEof => break,
            Err(Error::ResetRequired) => break,
            Err(e) => {
                if an.as_ref().is_some_and(|a| a.samples() > 0) {
                    break;
                }
                return Err(e.to_string());
            }
        };
        if packet.track_id() != tid {
            continue;
        }
        if packet.data.len() > MAX_PACKET_BYTES {
            return Err("packet too large".into());
        }
        let audio = match dec.decode(&packet) {
            Ok(a) => a,
            Err(Error::DecodeError(_)) => continue,
            Err(e) => return Err(e.to_string()),
        };
        let spec = *audio.spec();
        let channels = spec.channels.count();
        if channels == 0
            || channels > MAX_CHANNELS
            || spec.rate == 0
            || spec.rate > MAX_RATE
            || audio.capacity() > spec.rate as usize * 10
        {
            return Err("unsupported stream".into());
        }
        let a = an.get_or_insert_with(|| Analyzer::new(spec.rate));
        if buf.as_ref().is_none_or(|b| b.capacity() < audio.capacity()) {
            buf = Some(SampleBuffer::new(audio.capacity() as u64, spec));
        }
        let b = buf.as_mut().ok_or("no buffer")?;
        b.copy_interleaved_ref(audio);
        mono.clear();
        mono.extend(
            b.samples()
                .chunks_exact(channels)
                .map(|c| c.iter().sum::<f32>() / channels as f32),
        );
        a.push(&mono);
        if a.samples() as u64 > MAX_SECONDS * a.rate() as u64 {
            return Err("longer than 3 hours".into());
        }
    }
    match an {
        Some(a) if a.samples() > 0 => Ok(a),
        _ => Err("no audio decoded".into()),
    }
}

fn decode_ffmpeg(path: &FsPath, ffmpeg: &str) -> Result<Analyzer, String> {
    let mut child = std::process::Command::new(ffmpeg)
        .args(["-nostdin", "-hide_banner", "-loglevel", "error", "-i"])
        .arg(path)
        .args([
            "-vn",
            "-ac",
            "1",
            "-ar",
            &FFMPEG_RATE.to_string(),
            "-f",
            "f32le",
            "-",
        ])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .spawn()
        .map_err(|e| format!("spawn: {e}"))?;
    let mut out = child.stdout.take().ok_or("no stdout")?;
    let mut an = Analyzer::new(FFMPEG_RATE);
    let mut buf = vec![0u8; 64 * 1024];
    let mut fill = 0;
    let mut samples = Vec::with_capacity(buf.len() / 4);
    let res = loop {
        let n = match out.read(&mut buf[fill..]) {
            Ok(0) => break Ok(()),
            Ok(n) => n,
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(e) => break Err(e.to_string()),
        };
        fill += n;
        let whole = fill / 4 * 4;
        samples.clear();
        samples.extend(
            buf[..whole]
                .as_chunks::<4>()
                .0
                .iter()
                .map(|c| f32::from_le_bytes(*c)),
        );
        buf.copy_within(whole..fill, 0);
        fill -= whole;
        an.push(&samples);
        if an.samples() as u64 > MAX_SECONDS * FFMPEG_RATE as u64 {
            let _ = child.kill();
            break Err("longer than 3 hours".into());
        }
    };
    drop(out);
    let status = child.wait().map_err(|e| e.to_string())?;
    res?;
    if !status.success() {
        return Err(format!("ffmpeg exited with {status}"));
    }
    if an.samples() == 0 {
        return Err("no audio decoded".into());
    }
    Ok(an)
}

/// Entry point of `mesic-server spectrum-audio <file> [ffmpeg]`: writes the MSPC body to
/// stdout (exit 0) or the error as text (exit 2). Runs at nice 5: a listener is waiting.
pub fn spectrum_cli(args: &[String]) -> ! {
    #[cfg(target_os = "linux")]
    unsafe {
        libc::setpriority(libc::PRIO_PROCESS, 0, 5);
    }
    let Some(path) = args.first() else {
        eprintln!("usage: mesic-server spectrum-audio <file> [ffmpeg]");
        std::process::exit(2);
    };
    let ffmpeg = args.get(1).map(String::as_str).unwrap_or("ffmpeg");
    match analyze_file(FsPath::new(path), ffmpeg) {
        Ok(body) => {
            let mut out = std::io::stdout().lock();
            let ok = out.write_all(&body).and_then(|_| out.flush()).is_ok();
            std::process::exit(if ok { 0 } else { 2 })
        }
        Err(e) => {
            println!("{e}");
            std::process::exit(2)
        }
    }
}

// ---------- cache and builds ----------

/// Single-flight map and build limiter, shared by every state in the process.
struct Control {
    /// Builds running now, by (track id, path); the receiver's `changed()` returns once over.
    inflight: Mutex<HashMap<(Id, String), watch::Receiver<()>>>,
    live: Semaphore,
}

fn control() -> &'static Control {
    static C: OnceLock<Control> = OnceLock::new();
    C.get_or_init(|| Control {
        inflight: Mutex::default(),
        live: Semaphore::new(SPECTRUM_LIVE),
    })
}

/// Removes a build from the single-flight map when dropped, which wakes its waiters.
struct Building {
    key: (Id, String),
    _done: watch::Sender<()>,
}

impl Drop for Building {
    fn drop(&mut self) {
        control().inflight.lock().unwrap().remove(&self.key);
    }
}

/// Builds started, by file path (tests count them).
#[cfg(test)]
pub(crate) fn builds_of(path: &str) -> usize {
    build_counts()
        .lock()
        .unwrap()
        .get(path)
        .copied()
        .unwrap_or(0)
}

#[cfg(test)]
fn build_counts() -> &'static Mutex<HashMap<String, usize>> {
    static B: OnceLock<Mutex<HashMap<String, usize>>> = OnceLock::new();
    B.get_or_init(Default::default)
}

enum Cached {
    /// Fresh and built: (data, built_at, used_at).
    Ready(Vec<u8>, i64, i64),
    /// Fresh but the build failed.
    Failed,
    /// Missing or stale: (previous built_at, 0 if none).
    Stale(i64),
}

async fn cached(st: &AppState, id: Id, mtime: i64, size: i64) -> sqlx::Result<Cached> {
    type Row = (i64, i64, i64, Option<Vec<u8>>, Option<String>, i64, i64);
    let row: Option<Row> = sqlx::query_as(
        "SELECT version, source_mtime, source_size, data, error, built_at, used_at FROM track_spectra \
         WHERE track_id = ?",
    )
    .bind(id)
    .fetch_optional(&st.db)
    .await?;
    Ok(match row {
        Some((v, m, s, data, error, built, used))
            if v == VERSION as i64 && m == mtime && s == size =>
        {
            match data {
                Some(d) => Cached::Ready(d, built, used),
                None if error.as_deref().is_some_and(|e| e.starts_with(TRANSIENT))
                    && built <= now() - RETRY_TRANSIENT_AFTER =>
                {
                    Cached::Stale(built)
                }
                None => Cached::Failed,
            }
        }
        Some((.., built, _)) => Cached::Stale(built),
        None => Cached::Stale(0),
    })
}

/// The cached spectrum of track `id`, built first when missing or stale (the file or the
/// format version changed). `None` for an unknown track or a failed build; a failed build is
/// not retried until the file or the version changes, or, for a passing failure, until
/// [`RETRY_TRANSIENT_AFTER`] has gone by.
pub async fn get_or_build(st: &AppState, id: Id) -> AppResult<Option<(Vec<u8>, i64)>> {
    loop {
        let track: Option<(String, i64, i64)> =
            sqlx::query_as("SELECT path, mtime, size FROM tracks WHERE id = ?")
                .bind(id)
                .fetch_optional(&st.db)
                .await?;
        let Some((path, mtime, size)) = track else {
            return Ok(None);
        };
        let prev_built = match cached(st, id, mtime, size).await? {
            Cached::Ready(data, built, used) => {
                let t = now();
                if used < t - TOUCH_AFTER {
                    sqlx::query("UPDATE track_spectra SET used_at = ? WHERE track_id = ?")
                        .bind(t)
                        .bind(id)
                        .execute(&st.db)
                        .await?;
                }
                return Ok(Some((data, built)));
            }
            Cached::Failed => return Ok(None),
            Cached::Stale(b) => b,
        };
        // Single flight: wait for a running build of this track, then look again.
        let key = (id, path.clone());
        let building = {
            let mut m = control().inflight.lock().unwrap();
            match m.get(&key) {
                Some(rx) => Err(rx.clone()),
                None => {
                    let (tx, rx) = watch::channel(());
                    m.insert(key.clone(), rx);
                    Ok(Building { key, _done: tx })
                }
            }
        };
        let building = match building {
            Ok(b) => b,
            Err(mut rx) => {
                let _ = rx.changed().await;
                continue;
            }
        };
        // Its own task: dropping this request (the client gave up) must not drop the build.
        let task = tokio::spawn(build_and_store(
            st.clone(),
            id,
            path,
            (mtime, size, prev_built),
            building,
        ));
        return task.await.map_err(|e| AppError::Internal(e.into()))?;
    }
}

/// Builds track `id`'s spectrum and stores the result (or the failure). `source` is the file's
/// (mtime, size) and the previous `built_at`. Holds `_building` until stored, so waiters then
/// find the row.
async fn build_and_store(
    st: AppState,
    id: Id,
    path: String,
    source: (i64, i64, i64),
    _building: Building,
) -> AppResult<Option<(Vec<u8>, i64)>> {
    let (mtime, size, prev_built) = source;
    let _permit = control()
        .live
        .acquire()
        .await
        .map_err(|e| AppError::Internal(e.into()))?;
    #[cfg(test)]
    {
        *build_counts()
            .lock()
            .unwrap()
            .entry(path.clone())
            .or_default() += 1;
    }
    let started = std::time::Instant::now();
    let res = build(&st, &path).await;
    let t = now();
    // A rebuild always moves `built_at`, so the ETag changes with the body.
    let built_at = t.max(prev_built + 1);
    let (data, error) = match res {
        Ok(d) => {
            tracing::debug!("spectrum of track {id} built in {:?}", started.elapsed());
            (Some(d), None)
        }
        Err(BuildError::Failed(e)) => {
            tracing::warn!("spectrum of track {id} failed: {e}");
            (None, Some(e))
        }
        Err(BuildError::Transient(e)) => {
            tracing::warn!("spectrum of track {id} failed (tried again later): {e}");
            (None, Some(format!("{TRANSIENT}{e}")))
        }
    };
    let bytes = data.as_ref().map_or(0, |d| d.len() as i64);
    // Fails (foreign key) if the track was deleted meanwhile; the answer is still served.
    let stored = sqlx::query(
        "INSERT INTO track_spectra(track_id, version, source_mtime, source_size, data, error, bytes, built_at, used_at) \
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(track_id) DO UPDATE SET version = excluded.version, \
         source_mtime = excluded.source_mtime, source_size = excluded.source_size, data = excluded.data, \
         error = excluded.error, bytes = excluded.bytes, built_at = excluded.built_at, used_at = excluded.used_at",
    )
    .bind(id)
    .bind(VERSION as i64)
    .bind(mtime)
    .bind(size)
    .bind(data.as_deref())
    .bind(error)
    .bind(bytes)
    .bind(built_at)
    .bind(t)
    .execute(&st.db)
    .await;
    if stored.is_ok() && bytes > 0 {
        evict(&st, id).await?;
    }
    Ok(data.map(|d| (d, built_at)))
}

/// Why a build failed.
enum BuildError {
    /// The file can't be analysed (decoder errors): not retried until it changes.
    Failed(String),
    /// Timeout, no process, file away: tried again later.
    Transient(String),
}

/// Runs the analysis: a child process, or in this process under `analysis.in_process` (tests).
async fn build(st: &AppState, path: &str) -> Result<Vec<u8>, BuildError> {
    use BuildError::{Failed, Transient};
    // A file that is not there (a network mount away) is not a broken file.
    if let Err(e) = tokio::fs::File::open(path).await {
        return Err(Transient(format!("open: {e}")));
    }
    let ffmpeg = st.config.ffmpeg.clone();
    let exe = if st.analysis.in_process.load(Ordering::Relaxed) {
        None
    } else {
        std::env::current_exe().ok()
    };
    let body = match exe {
        None => {
            let p = std::path::PathBuf::from(path);
            tokio::task::spawn_blocking(move || analyze_file(&p, &ffmpeg))
                .await
                .map_err(|e| Transient(format!("thread: {e}")))?
                .map_err(Failed)?
        }
        Some(exe) => {
            let child = tokio::process::Command::new(exe)
                .args(["spectrum-audio", path, &ffmpeg])
                .stdin(std::process::Stdio::null())
                .stdout(std::process::Stdio::piped())
                .stderr(std::process::Stdio::null())
                .env("RUST_LOG", "error")
                .kill_on_drop(true)
                .spawn()
                .map_err(|e| Transient(format!("spawn: {e}")))?;
            let out = tokio::time::timeout(CHILD_TIMEOUT, child.wait_with_output())
                .await
                .map_err(|_| Transient("spectrum analysis timed out".to_string()))?
                .map_err(|e| Transient(e.to_string()))?;
            if !out.status.success() {
                // Killed by a signal (out of memory, shutdown): not the file's fault.
                if out.status.code().is_none() {
                    return Err(Transient(format!("analyser ended: {}", out.status)));
                }
                let msg = String::from_utf8_lossy(&out.stdout).trim().to_string();
                return Err(Failed(if msg.is_empty() {
                    format!("analyser exited with {}", out.status)
                } else {
                    msg
                }));
            }
            out.stdout
        }
    };
    if parse_header(&body).is_none() {
        return Err(Failed("invalid analyser output".into()));
    }
    Ok(body)
}

/// Cache cap in bytes (setting `spectrum_cache_mb`, fractions allowed, default 256).
async fn cache_cap(st: &AppState) -> i64 {
    let mb = setting(&st.db, KEY_CACHE_MB)
        .await
        .and_then(|v| v.trim().parse::<f64>().ok())
        .filter(|v| v.is_finite() && *v > 0.0)
        .unwrap_or(DEFAULT_CACHE_MB);
    (mb * 1024.0 * 1024.0) as i64
}

/// While the cache is above its cap, drops least-recently-used rows (the one just built last)
/// until it is under 90 % of the cap.
async fn evict(st: &AppState, just_built: Id) -> sqlx::Result<()> {
    let cap = cache_cap(st).await;
    let total: i64 = sqlx::query_scalar("SELECT COALESCE(SUM(bytes), 0) FROM track_spectra")
        .fetch_one(&st.db)
        .await?;
    if total <= cap {
        return Ok(());
    }
    let target = cap * 9 / 10;
    let rows: Vec<(Id, i64)> = sqlx::query_as(
        "SELECT track_id, bytes FROM track_spectra WHERE bytes > 0 \
         ORDER BY track_id = ?, used_at, track_id",
    )
    .bind(just_built)
    .fetch_all(&st.db)
    .await?;
    let mut left = total;
    let mut gone = Vec::new();
    for (id, bytes) in rows {
        if left <= target {
            break;
        }
        left -= bytes;
        gone.push(id);
    }
    for id in &gone {
        sqlx::query("DELETE FROM track_spectra WHERE track_id = ?")
            .bind(id)
            .execute(&st.db)
            .await?;
    }
    tracing::debug!("spectrum cache: evicted {} rows", gone.len());
    Ok(())
}

/// The spectrum response for track `id`: 200 with the body, 304 on a matching
/// `If-None-Match`, 404 for an unknown track or a failed build.
pub async fn serve(st: &AppState, id: Id, headers: &HeaderMap) -> Response {
    let (data, built_at) = match get_or_build(st, id).await {
        Ok(Some(v)) => v,
        Ok(None) => {
            return (
                StatusCode::NOT_FOUND,
                axum::Json(serde_json::json!({ "error": "No spectrum for this track" })),
            )
                .into_response()
        }
        Err(e) => return e.into_response(),
    };
    let etag = format!("\"spc1-{id}-{built_at}\"");
    let cache = (header::CACHE_CONTROL, "private, max-age=604800");
    let matches = headers
        .get(header::IF_NONE_MATCH)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|v| v.split(',').any(|t| t.trim() == etag || t.trim() == "*"));
    if matches {
        return (
            StatusCode::NOT_MODIFIED,
            [(header::ETAG, etag), (cache.0, cache.1.to_string())],
        )
            .into_response();
    }
    (
        [
            (header::CONTENT_TYPE, "application/octet-stream".to_string()),
            (header::ETAG, etag),
            (cache.0, cache.1.to_string()),
        ],
        data,
    )
        .into_response()
}

/// `GET /api/v1/tracks/{id}/spectrum`: the track's visualizer timeline (binary "MSPC" v1, see
/// the module docs), built on first request.
#[utoipa::path(get, path = "/api/v1/tracks/{id}/spectrum", tag = "media", params(("id" = i64, Path)),
    responses(
        (status = 200, content_type = "application/octet-stream", description = "MSPC v1 spectrum timeline"),
        (status = 304, description = "Matches If-None-Match"),
        (status = 401),
        (status = 404, description = "Unknown track, or the analysis failed")))]
pub async fn track_spectrum(
    State(st): State<AppState>,
    _u: AuthUser,
    Path(id): Path<Id>,
    headers: HeaderMap,
) -> Response {
    serve(&st, id, &headers).await
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sine(freq: f32, rate: u32, secs: f32, amp: f32) -> Vec<f32> {
        (0..(rate as f32 * secs) as usize)
            .map(|i| amp * (2.0 * std::f32::consts::PI * freq * i as f32 / rate as f32).sin())
            .collect()
    }

    /// Deterministic white noise in -1..1.
    fn noise(n: usize, seed: u64) -> Vec<f32> {
        let mut x = seed.max(1);
        (0..n)
            .map(|_| {
                x ^= x << 13;
                x ^= x >> 7;
                x ^= x << 17;
                (x >> 40) as f32 / (1u64 << 23) as f32 - 1.0
            })
            .collect()
    }

    fn frames(b: &[u8]) -> Vec<&[u8]> {
        b[HEADER_LEN..]
            .as_chunks::<FRAME_LEN>()
            .0
            .iter()
            .map(|f| f.as_slice())
            .collect()
    }

    fn band_of(freq: f32, rate: u32) -> usize {
        let high = HIGH_HZ.min(0.95 * rate as f32 / 2.0);
        let ratio = (high / LOW_HZ).powf(1.0 / BANDS as f32);
        ((freq / LOW_HZ).ln() / ratio.ln()).floor() as usize
    }

    #[test]
    fn header_and_frame_count() {
        let s = sine(440.0, 22_050, 2.0, 0.5);
        let b = compute(&s, 22_050);
        assert_eq!(&b[..4], b"MSPC");
        assert_eq!(b[4], VERSION);
        assert_eq!(b[5], 32);
        assert_eq!(b[6], 2);
        let (rate, hop, n, ref_db) = parse_header(&b).unwrap();
        assert_eq!((rate, hop), (22_050, 882));
        assert_eq!(n as usize, s.len().div_ceil(882));
        assert_eq!(b.len(), 24 + n as usize * 34);
        assert!(ref_db.is_finite());
        // 44.1 kHz: hop 1764, 4096-point FFT.
        let a = Analyzer::new(44_100);
        assert_eq!((a.hop, a.n), (1764, 4096));
        assert_eq!(Analyzer::new(22_050).n, 2048);
        assert_eq!(Analyzer::new(96_000).n, 8192);
    }

    #[test]
    fn sine_lands_in_its_band() {
        let rate = 44_100;
        let b = compute(&sine(1000.0, rate, 3.0, 0.5), rate);
        let k = band_of(1000.0, rate);
        let fr = frames(&b);
        let mut top = 0;
        for f in &fr {
            let max = f[..BANDS].iter().copied().max().unwrap();
            if f[k] == max && max > 0 {
                top += 1;
            }
            for (j, v) in f[..BANDS].iter().enumerate() {
                if j.abs_diff(k) > 2 {
                    assert!(
                        (*v as f32) < 0.5 * f[k] as f32,
                        "band {j} = {v}, peak {}",
                        f[k]
                    );
                }
            }
        }
        assert!(top * 10 > fr.len() * 9, "{top}/{}", fr.len());
    }

    #[test]
    fn silence_is_zero_and_finite() {
        let b = compute(&vec![0.0; 22_050], 22_050);
        assert!(b[HEADER_LEN..].iter().all(|&x| x == 0));
        assert!(parse_header(&b).unwrap().3.is_finite());
        // Empty input and NaN samples don't panic either.
        assert_eq!(parse_header(&compute(&[], 22_050)).unwrap().2, 0);
        let b = compute(&[f32::NAN; 5000], 48_000);
        assert!(b[HEADER_LEN..].iter().all(|&x| x == 0));
    }

    #[test]
    fn onset_tracks_pulses() {
        // 100 ms noise bursts at 2 Hz over a quiet tone bed.
        let rate = 22_050;
        let mut s = sine(220.0, rate, 6.0, 0.02);
        let nz = noise(s.len(), 7);
        for (i, x) in s.iter_mut().enumerate() {
            if i % (rate as usize / 2) < rate as usize / 10 {
                *x += 0.6 * nz[i];
            }
        }
        let b = compute(&s, rate);
        let onset: Vec<u8> = frames(&b).iter().map(|f| f[BANDS + 1]).collect();
        let peaks: Vec<usize> = (1..onset.len() - 1)
            .filter(|&i| onset[i] > 128 && onset[i] >= onset[i - 1] && onset[i] > onset[i + 1])
            .collect();
        assert!(peaks.len() >= 10, "{peaks:?}");
        for w in peaks.windows(2) {
            assert!((12..=13).contains(&(w[1] - w[0])), "{peaks:?}");
        }
    }

    #[test]
    fn ref_db_normalises() {
        let rate = 44_100;
        let mut s = sine(300.0, rate, 2.0, 0.4);
        let nz = noise(s.len(), 3);
        for (x, n) in s.iter_mut().zip(nz) {
            *x += 0.3 * n;
        }
        let quiet: Vec<f32> = s.iter().map(|x| x * 0.1).collect();
        let (a, b) = (compute(&s, rate), compute(&quiet, rate));
        let (ra, rb) = (parse_header(&a).unwrap().3, parse_header(&b).unwrap().3);
        assert!((ra - rb - 20.0).abs() < 0.1, "{ra} {rb}");
        for (fa, fb) in frames(&a).iter().zip(frames(&b)) {
            for j in 0..BANDS {
                assert!(
                    fa[j].abs_diff(fb[j]) <= 3,
                    "band {j}: {} vs {}",
                    fa[j],
                    fb[j]
                );
            }
            assert!(
                fa[BANDS] >= fb[BANDS] + 60,
                "level {} vs {}",
                fa[BANDS],
                fb[BANDS]
            );
        }
    }

    #[test]
    fn parse_header_rejects_bad_bodies() {
        let b = compute(&sine(440.0, 22_050, 0.5, 0.5), 22_050);
        assert!(parse_header(&b).is_some());
        assert!(parse_header(&b[..b.len() - 1]).is_none());
        let mut bad = b.clone();
        bad[0] = b'X';
        assert!(parse_header(&bad).is_none());
        let mut bad = b;
        bad[4] = 2;
        assert!(parse_header(&bad).is_none());
    }
}
