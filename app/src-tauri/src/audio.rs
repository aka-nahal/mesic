//! Desktop playback engine: HTTP (Range) → growing buffer → symphonia decode (one thread per track)
//! → deck (gapless / crossfade / ReplayGain / volume) → EQ → limiter → speed → cpal output.
//! OS media keys / MPRIS via souvlaki.
//!
//! Position accuracy: every output callback publishes the track position of the first frame it
//! writes together with cpal's playback timestamp for that frame (the backend's own estimate of
//! the output buffer + device latency). `player_position` interpolates from that snapshot at the
//! current playback rate, so it reports what is audible now, not what was decoded. Error budget:
//! the backend's latency estimate (typically within a few ms on ALSA/PipeWire, CoreAudio and
//! WASAPI) plus at most one resampler frame; when a backend reports no timestamp we assume one
//! buffer of latency. `player_schedule_start` starts at an exact frame inside the callback whose
//! playback window contains the target time, using the same timestamps.
#[path = "audio_deck.rs"]
mod deck;
#[path = "audio_dsp.rs"]
mod dsp;

use std::{
    cell::RefCell,
    io::{self, Read, Seek, SeekFrom},
    sync::{
        atomic::{AtomicBool, AtomicUsize, Ordering},
        mpsc::{self, Receiver, Sender},
        Arc, Condvar, Mutex, OnceLock,
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

use rodio::{
    cpal::{self, traits::{DeviceTrait, HostTrait, StreamTrait}, SampleFormat},
    source::UniformSourceIterator,
};
use souvlaki::{MediaControlEvent, MediaControls, MediaMetadata, MediaPlayback, PlatformConfig};
use symphonia::core::{
    audio::SampleBuffer,
    codecs::{Decoder, DecoderOptions},
    formats::{FormatOptions, FormatReader, SeekMode, SeekTo},
    io::{MediaSource, MediaSourceStream},
    meta::MetadataOptions,
    probe::Hint,
    units::{Time, TimeBase},
};
use tauri::{AppHandle, Emitter, Manager, State};

use deck::{Clock, Deck, DeckSource, Event, Frames, Track};
use dsp::{EqControl, Equalizer, Limiter, Rate, Speed};

type Res<T> = Result<T, String>;

// ---------------------------------------------------------------- remote file

#[derive(Default)]
struct Buf {
    data: Vec<u8>,
    /// Downloaded byte ranges, sorted and merged.
    have: Vec<(u64, u64)>,
    len: Option<u64>,
    /// Where the downloader is currently writing.
    cursor: u64,
    /// Reader asks the downloader to jump here (Range request).
    want: Option<u64>,
    done: bool,
    error: Option<String>,
    closed: bool,
}

impl Buf {
    fn covered(&self, pos: u64) -> Option<u64> {
        self.have.iter().find(|r| r.0 <= pos && pos < r.1).map(|r| r.1)
    }
    fn add(&mut self, start: u64, end: u64) {
        self.have.push((start, end));
        self.have.sort_unstable();
        let mut merged: Vec<(u64, u64)> = Vec::with_capacity(self.have.len());
        for r in self.have.drain(..) {
            match merged.last_mut() {
                Some(last) if r.0 <= last.1 => last.1 = last.1.max(r.1),
                _ => merged.push(r),
            }
        }
        self.have = merged;
    }
    fn first_gap(&self) -> Option<u64> {
        let len = self.len?;
        let mut pos = 0;
        for r in &self.have {
            if r.0 > pos { return Some(pos) }
            pos = pos.max(r.1);
        }
        (pos < len).then_some(pos)
    }
}

type Shared = Arc<(Mutex<Buf>, Condvar)>;

/// A seekable view of an HTTP resource that downloads in the background.
/// Seeking far ahead restarts the download there with a Range request.
struct RemoteFile { s: Shared, pos: u64 }

/// Max wait for the response head and for each body read: reqwest's blocking `timeout` applies
/// per read, not to the whole transfer, so long tracks still stream. A stalled server now fails
/// (after `RETRIES` resumes) instead of pinning the buffer and its thread forever.
const READ_TIMEOUT: Duration = Duration::from_secs(30);
const RETRIES: u32 = 3;

/// One shared client for all tracks (each blocking client owns a runtime thread); a second one
/// without proxy for the downloads' localhost server.
fn http(url: &str) -> Res<reqwest::blocking::Client> {
    static REMOTE: OnceLock<Result<reqwest::blocking::Client, String>> = OnceLock::new();
    static LOCAL: OnceLock<Result<reqwest::blocking::Client, String>> = OnceLock::new();
    let local = url.starts_with("http://127.0.0.1:");
    let cell = if local { &LOCAL } else { &REMOTE };
    cell.get_or_init(|| {
        let b = reqwest::blocking::Client::builder().connect_timeout(Duration::from_secs(10)).timeout(READ_TIMEOUT);
        let b = if local { b.no_proxy() } else { b };
        b.build().map_err(|e| e.to_string())
    }).clone()
}

/// GET from byte `off`. A ranged request must come back as 206 starting exactly at `off`: a
/// server answering 200 (whole file) would otherwise get offset-0 bytes written at `off`.
fn get_from(http: &reqwest::blocking::Client, url: &str, off: u64) -> Res<reqwest::blocking::Response> {
    if off == 0 {
        return http.get(url).send().and_then(|r| r.error_for_status()).map_err(|e| e.to_string());
    }
    let r = http.get(url).header("Range", format!("bytes={off}-")).send()
        .and_then(|r| r.error_for_status()).map_err(|e| e.to_string())?;
    let starts_at_off = r.headers().get("content-range").and_then(|v| v.to_str().ok())
        .is_some_and(|v| v.starts_with(&format!("bytes {off}-")));
    if r.status() != reqwest::StatusCode::PARTIAL_CONTENT || !starts_at_off {
        return Err(format!("range request at {off} not honoured ({})", r.status()));
    }
    Ok(r)
}

/// Re-requests from `off` after a dropped/stalled read, using up the remaining retries
/// (a failed request counts as one too).
fn resume(http: &reqwest::blocking::Client, url: &str, off: u64, retries: &mut u32, err: String) -> Res<reqwest::blocking::Response> {
    let mut last = err;
    while *retries < RETRIES {
        *retries += 1;
        match get_from(http, url, off) {
            Ok(r) => return Ok(r),
            Err(e) => last = e,
        }
    }
    Err(last)
}

impl RemoteFile {
    fn open(url: &str) -> Res<Self> {
        let http = http(url)?;
        let first = get_from(&http, url, 0)?;
        let ranges = first.headers().get("accept-ranges").is_some_and(|v| v == "bytes");
        let len = first.content_length();
        let s: Shared = Arc::default();
        {
            let mut b = s.0.lock().unwrap();
            b.len = len;
            if let Some(l) = len { b.data = vec![0; l as usize] }
        }
        let (s2, url) = (s.clone(), url.to_string());
        std::thread::spawn(move || {
            let result = download(&http, &url, first, ranges, &s2);
            let mut b = s2.0.lock().unwrap();
            b.done = true;
            if let Err(e) = result { b.error = Some(e) }
            s2.1.notify_all();
        });
        Ok(Self { s, pos: 0 })
    }
}

fn download(http: &reqwest::blocking::Client, url: &str, mut resp: reqwest::blocking::Response, ranges: bool, s: &Shared) -> Res<()> {
    let mut off = 0u64;
    let mut chunk = vec![0u8; 64 * 1024];
    let resumable = ranges && s.0.lock().unwrap().len.is_some();
    let mut retries = 0;
    loop {
        // Whether this response ended (clean EOF) before giving a single byte.
        let mut progressed = false;
        let mut empty = false;
        loop {
            {
                let mut b = s.0.lock().unwrap();
                if b.closed { return Ok(()) }
                if let Some(w) = b.want.take() {
                    if ranges && b.len.is_some() { off = w; break }
                }
                if b.len.is_some() && b.covered(off).is_some() { break } // reached data we already have
                b.cursor = off;
            }
            let n = match resp.read(&mut chunk) {
                Ok(n) => n,
                // Dropped or stalled connection: resume where it stopped.
                Err(e) if resumable => {
                    resp = resume(http, url, off, &mut retries, e.to_string())?;
                    progressed = false;
                    continue;
                }
                Err(e) => return Err(e.to_string()),
            };
            if n == 0 {
                empty = !progressed;
                break;
            }
            progressed = true;
            retries = 0; // the budget resets only after real progress
            let mut b = s.0.lock().unwrap();
            let end = off + n as u64;
            if b.len.is_some() {
                let end = end.min(b.data.len() as u64);
                b.data[off as usize..end as usize].copy_from_slice(&chunk[..(end - off) as usize]);
            } else {
                b.data.extend_from_slice(&chunk[..n]);
            }
            b.add(off, end);
            off = end;
            s.1.notify_all();
        }
        // Continue at the requested offset or the first missing range.
        let next = {
            let b = s.0.lock().unwrap();
            if b.len.is_none() || !ranges { return Ok(()) }
            match b.covered(off) {
                None if Some(off) < b.len => Some(off),
                _ => b.first_gap(),
            }
        };
        let Some(next) = next else { return Ok(()) };
        // A response that ended without data counts against the budget, so a server answering
        // every Range request with an empty body can't make us loop forever.
        if empty {
            if retries >= RETRIES { return Err(format!("server sent no data at byte {off}")) }
            retries += 1;
        }
        off = next;
        resp = get_from(http, url, next)?;
    }
}

impl Read for RemoteFile {
    fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
        let (lock, cv) = &*self.s;
        let mut b = lock.lock().unwrap();
        loop {
            if let Some(end) = b.covered(self.pos) {
                let n = out.len().min((end - self.pos) as usize);
                out[..n].copy_from_slice(&b.data[self.pos as usize..self.pos as usize + n]);
                self.pos += n as u64;
                return Ok(n);
            }
            if b.len.is_some_and(|l| self.pos >= l) || (b.done && b.error.is_none() && b.len.is_none()) {
                return Ok(0);
            }
            if b.done {
                return Err(io::Error::other(b.error.clone().unwrap_or_else(|| "download incomplete".into())));
            }
            if self.pos < b.cursor || self.pos > b.cursor + 512 * 1024 {
                b.want = Some(self.pos);
            }
            b = cv.wait(b).unwrap();
        }
    }
}

impl Seek for RemoteFile {
    fn seek(&mut self, from: SeekFrom) -> io::Result<u64> {
        let len = self.s.0.lock().unwrap().len;
        self.pos = match from {
            SeekFrom::Start(p) => p,
            SeekFrom::Current(d) => self.pos.saturating_add_signed(d),
            SeekFrom::End(d) => len.ok_or_else(|| io::Error::other("unknown length"))?.saturating_add_signed(d),
        };
        Ok(self.pos)
    }
}

impl MediaSource for RemoteFile {
    fn is_seekable(&self) -> bool { true }
    fn byte_len(&self) -> Option<u64> { self.s.0.lock().unwrap().len }
}

impl Drop for RemoteFile {
    fn drop(&mut self) {
        self.s.0.lock().unwrap().closed = true;
    }
}

// ---------------------------------------------------------------- decoder

struct Decoded {
    format: Box<dyn FormatReader>,
    decoder: Box<dyn Decoder>,
    track: u32,
    channels: usize,
    rate: u32,
    time_base: Option<TimeBase>,
    /// After a seek: drop decoded frames before this frame index (accurate seek).
    skip_to: Option<u64>,
}

impl Decoded {
    fn open(url: &str) -> Res<Self> {
        let mss = MediaSourceStream::new(Box::new(RemoteFile::open(url)?), Default::default());
        // enable_gapless: encoder delay/padding (LAME/iTunSMPB) is trimmed by the decoders.
        let probed = symphonia::default::get_probe()
            .format(&Hint::new(), mss, &FormatOptions { enable_gapless: true, ..Default::default() }, &MetadataOptions::default())
            .map_err(|e| e.to_string())?;
        let format = probed.format;
        let track = format.default_track().ok_or("no audio track")?;
        let params = &track.codec_params;
        let decoder = symphonia::default::get_codecs().make(params, &DecoderOptions::default()).map_err(|e| e.to_string())?;
        Ok(Self {
            track: track.id,
            channels: params.channels.map_or(2, |c| c.count()),
            rate: params.sample_rate.unwrap_or(44_100),
            time_base: params.time_base,
            format,
            decoder,
            skip_to: None,
        })
    }

    /// Track timestamp → frame index.
    fn frames(&self, ts: u64) -> u64 {
        match self.time_base {
            Some(tb) => {
                let t = tb.calc_time(ts);
                ((t.seconds as f64 + t.frac) * self.rate as f64).round() as u64
            }
            None => ts,
        }
    }
}

impl Frames for Decoded {
    fn channels(&self) -> usize { self.channels }
    fn rate(&self) -> u32 { self.rate }

    fn read(&mut self) -> Res<Option<Vec<f32>>> {
        use symphonia::core::errors::Error as E;
        loop {
            let packet = match self.format.next_packet() {
                Ok(p) => p,
                Err(E::IoError(e)) if e.kind() == io::ErrorKind::UnexpectedEof => return Ok(None),
                Err(e) => return Err(e.to_string()),
            };
            if packet.track_id() != self.track { continue }
            let start = self.frames(packet.ts());
            match self.decoder.decode(&packet) {
                Ok(audio) => {
                    let n = audio.frames();
                    if n == 0 { continue }
                    let mut sb = SampleBuffer::<f32>::new(audio.capacity() as u64, *audio.spec());
                    sb.copy_interleaved_ref(audio);
                    let mut s = sb.samples().to_vec();
                    if let Some(to) = self.skip_to {
                        if start + n as u64 <= to { continue }
                        let skip = (to.saturating_sub(start) as usize * self.channels).min(s.len());
                        s.drain(..skip);
                        self.skip_to = None;
                    }
                    return Ok(Some(s));
                }
                Err(E::DecodeError(_)) => continue,
                Err(e) => return Err(e.to_string()),
            }
        }
    }

    fn seek(&mut self, ms: u64) -> Res<()> {
        let to = SeekTo::Time { time: Time::from(ms as f64 / 1000.0), track_id: Some(self.track) };
        let at = self.format.seek(SeekMode::Accurate, to).map_err(|e| e.to_string())?;
        self.decoder.reset();
        self.skip_to = Some(self.frames(at.required_ts));
        Ok(())
    }
}

// ---------------------------------------------------------------- engine

/// Commands for the audio thread, applied at the start of the next output callback.
enum Cmd {
    Load(Track),
    /// Make the preloaded track current (manual skip to it).
    Promote(String),
    Preload(Option<Track>),
    Seek(u64),
    Play,
    Pause,
    StartAt(Instant),
    Volume(f32),
    Crossfade(u64),
}

#[derive(Default)]
struct Ctl {
    seq: u64,
    /// Seq of the last Load/Promote; deck events older than it are stale.
    load_seq: u64,
    /// Position to report until the audio thread applied this load/seek (seq, ms).
    pending: Option<(u64, u64)>,
    next: Option<String>,
    /// URL the deck switched to by itself; the frontend's load() of it is then a no-op.
    handoff: Option<String>,
    /// Token of the newest load request (the frontend numbers them); older ones are dropped.
    load_token: u64,
    /// Bumped by every preload request and load: an open that finishes after a newer request
    /// (another URL, a drop, a load) is discarded instead of being held as the next track.
    preload_gen: u64,
}

impl Ctl {
    /// Registers load request `token`; false when a newer one was already requested.
    fn claim_load(&mut self, token: Option<u64>) -> bool {
        let Some(t) = token else { return true };
        if t < self.load_token { return false }
        self.load_token = t;
        true
    }

    /// Whether load request `token` is still the newest (checked again after the slow open).
    fn is_latest_load(&self, token: Option<u64>) -> bool {
        token.is_none_or(|t| t == self.load_token)
    }
}

pub struct Engine {
    tx: Sender<(u64, Cmd)>,
    ctl: Mutex<Ctl>,
    clock: Arc<Mutex<Clock>>,
    eq: Arc<EqControl>,
    rate: Arc<Rate>,
    /// Decode-ahead per track (frames): crossfade length + 2 s.
    cap: Arc<AtomicUsize>,
    out_rate: u32,
}

impl Engine {
    fn send(&self, c: &mut Ctl, cmd: Cmd) -> u64 {
        c.seq += 1;
        let _ = self.tx.send((c.seq, cmd));
        c.seq
    }

    fn cmd(&self, cmd: Cmd) { self.send(&mut self.ctl.lock().unwrap(), cmd); }

    fn position_ms(&self) -> u64 {
        let c = self.ctl.lock().unwrap();
        let clock = *self.clock.lock().unwrap();
        match c.pending {
            Some((seq, ms)) if clock.applied < seq => ms,
            _ => clock.at(Instant::now()).round() as u64,
        }
    }

    /// Opens, starts decoding and pre-buffers ~0.5 s so play/scheduled start is immediate.
    async fn open(&self, url: String, start_ms: u64, gain_db: Option<f32>) -> Res<Track> {
        let (rate, cap) = (self.out_rate, self.cap.clone());
        tauri::async_runtime::spawn_blocking(move || {
            let pipe = deck::spawn(Decoded::open(&url)?, rate, start_ms, cap);
            let track = Track::new(url, gain_db.unwrap_or(0.0), pipe.clone(), start_ms * rate as u64 / 1000);
            pipe.wait_buffered(rate as usize / 2, Duration::from_secs(5))?;
            Ok(track)
        }).await.map_err(|e| e.to_string())?
    }
}

fn cap_frames(crossfade_s: f32, rate: u32) -> usize { ((crossfade_s.max(0.0) + 2.0) * rate as f32) as usize }

/// Audio-thread side: owns the DSP chain and applies commands once per callback.
struct Output {
    deck: Arc<Mutex<Deck>>,
    rx: Receiver<(u64, Cmd)>,
    events: Sender<(u64, Event)>,
    clock: Arc<Mutex<Clock>>,
    left: Arc<AtomicUsize>,
    flush: Arc<AtomicBool>,
    rate: Arc<Rate>,
    chain: UniformSourceIterator<Speed<Limiter<Equalizer<DeckSource>>>, f32>,
    start_at: Option<Instant>,
    applied: u64,
    load_seq: u64,
    dev_rate: u32,
    channels: usize,
}

impl Output {
    fn fill(&mut self, data: &mut [f32], info: &cpal::OutputCallbackInfo) {
        let frames = data.len() / self.channels;
        let ts = info.timestamp();
        let latency = ts.playback.duration_since(&ts.callback)
            .unwrap_or_else(|| Duration::from_secs_f64(frames as f64 / self.dev_rate as f64));
        let play_at = Instant::now() + latency;
        let mut skip = 0;
        {
            let mut d = self.deck.lock().unwrap();
            // Events from the previous buffer, tagged with the load they belong to.
            for e in d.events.drain(..) { let _ = self.events.send((self.load_seq, e)); }
            let mut flushed = false;
            while let Ok((seq, cmd)) = self.rx.try_recv() {
                self.applied = seq;
                match cmd {
                    Cmd::Load(t) => { d.load(t); d.next = None; self.load_seq = seq; self.start_at = None; flushed = true }
                    Cmd::Promote(url) => {
                        // If the deck already switched to it by itself, keep playing.
                        if d.promote(&url) { self.start_at = None; flushed = true }
                        d.next = None;
                        self.load_seq = seq;
                    }
                    Cmd::Preload(t) => d.next = t,
                    Cmd::Seek(ms) => { d.seek(ms); flushed = true }
                    Cmd::Play => { d.playing = true; self.start_at = None; flushed = true }
                    Cmd::Pause => { d.playing = false; self.start_at = None; flushed = true }
                    Cmd::StartAt(at) => { d.playing = false; self.start_at = Some(at); flushed = true }
                    Cmd::Volume(v) => d.volume = v,
                    Cmd::Crossfade(f) => d.xfade = f,
                }
            }
            if flushed { self.flush.store(true, Ordering::Relaxed) }
            // Scheduled start: begin at the exact frame that plays at `at`.
            if let Some(at) = self.start_at {
                let k = (at.saturating_duration_since(play_at).as_secs_f64() * self.dev_rate as f64) as usize;
                if k < frames {
                    skip = k;
                    d.playing = true;
                    self.start_at = None;
                } else {
                    skip = frames;
                }
            }
            let rate = self.rate.get();
            let left = if flushed { 0 } else { self.left.load(Ordering::Relaxed) as u64 };
            let pos = d.position().saturating_sub(left).max(d.base);
            *self.clock.lock().unwrap() = Clock {
                applied: self.applied,
                pos,
                base: d.base,
                span: ((frames - skip) as f64 * rate as f64) as u64,
                play_at: play_at + Duration::from_secs_f64(skip as f64 / self.dev_rate as f64),
                playing: d.playing,
                rate,
                out_rate: self.dev_rate,
            };
        }
        let (silent, rest) = data.split_at_mut(skip * self.channels);
        silent.fill(0.0);
        for x in rest { *x = self.chain.next().unwrap_or(0.0) }
    }
}

fn build_stream<T: cpal::SizedSample + cpal::FromSample<f32>>(
    dev: &cpal::Device,
    config: &cpal::StreamConfig,
    mut out: Output,
) -> Result<cpal::Stream, cpal::BuildStreamError> {
    let mut buf = Vec::new();
    dev.build_output_stream(
        config,
        move |data: &mut [T], info: &cpal::OutputCallbackInfo| {
            buf.resize(data.len(), 0f32);
            out.fill(&mut buf, info);
            for (d, s) in data.iter_mut().zip(&buf) { *d = T::from_sample(*s) }
        },
        |e| eprintln!("audio output error: {e}"),
        None,
    )
}

struct Wiring { rx: Receiver<(u64, Cmd)>, events: Sender<(u64, Event)>, clock: Arc<Mutex<Clock>>, eq: Arc<EqControl>, rate: Arc<Rate> }

/// Opens the default output device with our own cpal stream (instead of rodio's mixer) so each
/// callback sees cpal's playback timestamp.
fn open_output(w: Wiring) -> Res<(cpal::Stream, u32)> {
    let dev = cpal::default_host().default_output_device().ok_or("no audio output device")?;
    let cfg = dev.default_output_config().map_err(|e| e.to_string())?;
    let (dev_rate, channels) = (cfg.sample_rate().0, cfg.channels());
    let deck = Arc::new(Mutex::new(Deck::new(dev_rate)));
    *w.clock.lock().unwrap() = Clock::new(dev_rate);
    let src = DeckSource::new(deck.clone());
    let (left, flush) = (src.left.clone(), src.flush.clone());
    let chain = UniformSourceIterator::new(Speed::new(Limiter::new(Equalizer::new(src, w.eq)), w.rate.clone()), channels, dev_rate);
    let out = Output {
        deck, rx: w.rx, events: w.events, clock: w.clock, left, flush, rate: w.rate, chain,
        start_at: None, applied: 0, load_seq: 0, dev_rate, channels: channels.max(1) as usize,
    };
    let config = cfg.config();
    let stream = match cfg.sample_format() {
        SampleFormat::F32 => build_stream::<f32>(&dev, &config, out),
        SampleFormat::F64 => build_stream::<f64>(&dev, &config, out),
        SampleFormat::I16 => build_stream::<i16>(&dev, &config, out),
        SampleFormat::I32 => build_stream::<i32>(&dev, &config, out),
        SampleFormat::U16 => build_stream::<u16>(&dev, &config, out),
        SampleFormat::U8 => build_stream::<u8>(&dev, &config, out),
        SampleFormat::I8 => build_stream::<i8>(&dev, &config, out),
        f => return Err(format!("unsupported output sample format {f}")),
    }.map_err(|e| e.to_string())?;
    stream.play().map_err(|e| e.to_string())?;
    Ok((stream, dev_rate))
}

thread_local! {
    /// souvlaki controls live on the main thread (required on macOS/Windows).
    static CONTROLS: RefCell<Option<MediaControls>> = const { RefCell::new(None) };
}

pub fn setup(app: &AppHandle) -> Result<(), Box<dyn std::error::Error>> {
    let (tx, rx) = mpsc::channel();
    let (ev_tx, ev_rx) = mpsc::channel::<(u64, Event)>();
    let clock = Arc::new(Mutex::new(Clock::new(48_000)));
    let (eq, rate) = (Arc::<EqControl>::default(), Arc::<Rate>::default());
    let wiring = Wiring { rx, events: ev_tx, clock: clock.clone(), eq: eq.clone(), rate: rate.clone() };
    // cpal::Stream is !Send: keep it alive on its own thread.
    let (otx, orx) = mpsc::channel();
    std::thread::spawn(move || match open_output(wiring) {
        Ok((_stream, out_rate)) => {
            let _ = otx.send(Ok(out_rate));
            loop { std::thread::park() } // keeps `_stream` alive
        }
        Err(e) => { let _ = otx.send(Err(e)); }
    });
    let out_rate = orx.recv()??;
    let cap = Arc::new(AtomicUsize::new(cap_frames(0.0, out_rate)));
    app.manage(Engine { tx, ctl: Mutex::default(), clock, eq, rate, cap, out_rate });

    // Deck events → frontend, plus time updates.
    let app2 = app.clone();
    std::thread::spawn(move || {
        for tick in 0u64.. {
            std::thread::sleep(Duration::from_millis(50));
            let engine = app2.state::<Engine>();
            while let Ok((seq, ev)) = ev_rx.try_recv() {
                let mut c = engine.ctl.lock().unwrap();
                if seq < c.load_seq { continue } // the frontend already loaded something else
                if let Event::Switched(url) = &ev {
                    c.handoff = Some(url.clone());
                    c.next = None;
                }
                drop(c);
                // Same semantics as a natural end: the frontend reports the play and advances
                // its queue; its load() of the next URL then finds it already playing.
                let _ = app2.emit("player://ended", ());
                if let Event::Switched(url) = ev { let _ = app2.emit("player://track-changed", url); }
            }
            if tick % 5 == 0 && engine.clock.lock().unwrap().playing {
                let _ = app2.emit("player://time", engine.position_ms());
            }
        }
    });

    // Media keys / MPRIS.
    #[cfg(windows)]
    let hwnd = app.get_webview_window("main").and_then(|w| w.hwnd().ok()).map(|h| h.0 as *mut std::ffi::c_void);
    #[cfg(not(windows))]
    let hwnd = None;
    let config = PlatformConfig { dbus_name: "app_mesic_player", display_name: "Mesic", hwnd };
    match MediaControls::new(config) {
        Ok(mut c) => {
            let app3 = app.clone();
            let attached = c.attach(move |ev| {
                let key = match ev {
                    MediaControlEvent::Play => "play",
                    MediaControlEvent::Pause => "pause",
                    MediaControlEvent::Toggle => "toggle",
                    MediaControlEvent::Next => "next",
                    MediaControlEvent::Previous => "previous",
                    _ => return,
                };
                let _ = app3.emit("media-key", key);
            });
            if attached.is_ok() { CONTROLS.with(|cell| *cell.borrow_mut() = Some(c)) }
        }
        Err(e) => eprintln!("media controls unavailable: {e:?}"),
    }
    Ok(())
}

fn controls(app: &AppHandle, f: impl FnOnce(&mut MediaControls) + Send + 'static) {
    let _ = app.run_on_main_thread(move || CONTROLS.with(|c| if let Some(c) = c.borrow_mut().as_mut() { f(c) }));
}

fn set_playback(app: &AppHandle, playing: bool) {
    controls(app, move |c| {
        let _ = c.set_playback(if playing { MediaPlayback::Playing { progress: None } } else { MediaPlayback::Paused { progress: None } });
    });
}

// ---------------------------------------------------------------- commands

#[tauri::command]
#[allow(clippy::too_many_arguments)]
pub async fn player_load(app: AppHandle, engine: State<'_, Engine>, url: String, start_ms: u64, gain_db: Option<f32>, title: String, artist: String, album: String, token: Option<u64>) -> Res<()> {
    {
        let mut c = engine.ctl.lock().unwrap();
        if !c.claim_load(token) { return Ok(()) } // superseded before it started
        controls(&app, move |c| {
            let _ = c.set_metadata(MediaMetadata { title: Some(&title), artist: Some(&artist), album: Some(&album), ..Default::default() });
        });
        let handoff = c.handoff.take();
        if handoff.as_deref() == Some(url.as_str()) && start_ms == 0 { return Ok(()) } // already playing (gapless/crossfade)
        c.preload_gen += 1;
        if c.next.as_deref() == Some(url.as_str()) {
            c.next = None;
            let seq = engine.send(&mut c, Cmd::Promote(url));
            c.load_seq = seq;
            c.pending = Some((seq, 0));
            if start_ms > 0 {
                let seq = engine.send(&mut c, Cmd::Seek(start_ms));
                c.pending = Some((seq, start_ms));
            }
            return Ok(());
        }
    }
    let track = engine.open(url, start_ms, gain_db).await?;
    let mut c = engine.ctl.lock().unwrap();
    // A newer load was requested while this one was opening (opens finish in any order).
    if !c.is_latest_load(token) { return Ok(()) }
    c.next = None; // a fresh load drops the preloaded track; the frontend preloads again
    let seq = engine.send(&mut c, Cmd::Load(track));
    c.load_seq = seq;
    c.pending = Some((seq, start_ms));
    Ok(())
}

/// Opens and pre-decodes the track that follows, so it continues without a gap (or crossfades).
/// `None` drops a preloaded track (queue changed).
#[tauri::command]
pub async fn player_preload(engine: State<'_, Engine>, url: Option<String>, gain_db: Option<f32>) -> Res<()> {
    let Some(url) = url else {
        let mut c = engine.ctl.lock().unwrap();
        c.preload_gen += 1; // also cancels a preload still opening
        if c.next.take().is_some() { engine.send(&mut c, Cmd::Preload(None)); }
        return Ok(());
    };
    let (load_seq, gen) = {
        let mut c = engine.ctl.lock().unwrap();
        if c.next.as_deref() == Some(url.as_str()) { return Ok(()) }
        c.preload_gen += 1;
        (c.load_seq, c.preload_gen)
    };
    let track = engine.open(url.clone(), 0, gain_db).await?;
    let mut c = engine.ctl.lock().unwrap();
    // A load, a drop or another preload happened meanwhile: this one is stale (dropping `track`
    // stops its download and decoder right away).
    if c.load_seq != load_seq || c.preload_gen != gen { return Ok(()) }
    c.next = Some(url);
    engine.send(&mut c, Cmd::Preload(Some(track)));
    Ok(())
}

#[tauri::command]
pub fn player_play(app: AppHandle, engine: State<Engine>) {
    engine.cmd(Cmd::Play);
    set_playback(&app, true);
}

#[tauri::command]
pub fn player_pause(app: AppHandle, engine: State<Engine>) {
    engine.cmd(Cmd::Pause);
    set_playback(&app, false);
}

/// Starts playback when the wall clock (`Date.now()`) reads `at_ms`; the audio callback picks the
/// exact output frame, so the loaded track must already be pre-buffered (load() does that).
#[tauri::command]
pub fn player_schedule_start(app: AppHandle, engine: State<Engine>, at_ms: f64) {
    let now_ms = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_secs_f64() * 1000.0;
    let at = Instant::now() + Duration::from_secs_f64((at_ms - now_ms).max(0.0) / 1000.0);
    engine.cmd(Cmd::StartAt(at));
    set_playback(&app, true);
}

#[tauri::command]
pub fn player_seek(engine: State<Engine>, ms: u64) {
    let mut c = engine.ctl.lock().unwrap();
    let seq = engine.send(&mut c, Cmd::Seek(ms));
    c.pending = Some((seq, ms));
}

/// Speed changes pitch along with tempo (resampling, like rodio's `speed`): inaudible for the
/// 0.97–1.03 range group sync uses, noticeable as a pitch shift beyond that.
#[tauri::command]
pub fn player_set_rate(engine: State<Engine>, rate: f32) { engine.rate.set(rate) }

#[tauri::command]
pub fn player_set_volume(engine: State<Engine>, volume: f32) { engine.cmd(Cmd::Volume(volume.clamp(0.0, 1.0))) }

#[tauri::command]
pub fn player_set_crossfade(engine: State<Engine>, seconds: f32) {
    let s = seconds.clamp(0.0, 12.0);
    engine.cap.store(cap_frames(s, engine.out_rate), Ordering::Relaxed);
    engine.cmd(Cmd::Crossfade((s * engine.out_rate as f32) as u64));
}

/// 10 gains in dB (31 Hz … 16 kHz), applied from the next ~5 ms block.
#[tauri::command]
pub fn player_set_eq(engine: State<Engine>, gains: Vec<f32>) { engine.eq.set(&gains) }

#[tauri::command]
pub fn player_position(engine: State<Engine>) -> u64 { engine.position_ms() }

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};

    /// Minimal HTTP server with Range support.
    fn serve(body: Vec<u8>) -> String { serve_cut(body, usize::MAX, true) }

    /// Same, but the first response drops the connection after `cut` body bytes; with
    /// `ranges: false` it advertises ranges yet answers every request with the whole file.
    fn serve_cut(body: Vec<u8>, cut: usize, ranges: bool) -> String {
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = l.local_addr().unwrap();
        std::thread::spawn(move || {
            for (n, s) in l.incoming().enumerate() {
                let mut s = s.unwrap();
                let body = body.clone();
                let limit = if n == 0 { cut } else { usize::MAX };
                std::thread::spawn(move || {
                    let mut start = 0;
                    for line in BufReader::new(&s).lines() {
                        let line = line.unwrap();
                        if line.is_empty() { break }
                        if let Some(r) = line.to_lowercase().strip_prefix("range: bytes=") {
                            start = r.trim_end_matches('-').parse().unwrap();
                        }
                    }
                    if !ranges { start = 0 }
                    let status = if start > 0 { format!("206 Partial Content\r\ncontent-range: bytes {start}-{}/{}", body.len() - 1, body.len()) } else { "200 OK".into() };
                    let head = format!("HTTP/1.1 {status}\r\naccept-ranges: bytes\r\ncontent-length: {}\r\nconnection: close\r\n\r\n", body.len() - start);
                    let _ = s.write_all(head.as_bytes());
                    for c in body[start..start + (body.len() - start).min(limit)].chunks(16 * 1024) {
                        if s.write_all(c).is_err() { return }
                        std::thread::sleep(Duration::from_millis(1));
                    }
                });
            }
        });
        format!("http://{addr}/x")
    }

    /// Two loads in flight (B requested first, C second): whichever open finishes last, only C
    /// is applied, and a request that arrives after a newer one is dropped up front.
    #[test]
    fn only_the_newest_load_wins() {
        let mut c = Ctl::default();
        assert!(c.claim_load(Some(1))); // B starts opening (slow network stream)
        assert!(c.claim_load(Some(2))); // C starts opening (local download)
        assert!(c.is_latest_load(Some(2))); // C finishes first: applied
        assert!(!c.is_latest_load(Some(1))); // B finishes later: dropped
        assert!(!c.claim_load(Some(1)), "a stale request is refused before opening");
        assert!(c.claim_load(None) && c.is_latest_load(None), "untokened loads keep working");
    }

    #[test]
    fn remote_file_reads_and_seeks_with_ranges() {
        let body: Vec<u8> = (0..4_000_000u32).map(|i| (i % 251) as u8).collect();
        let mut f = RemoteFile::open(&serve(body.clone())).unwrap();
        let mut buf = vec![0; 1000];
        f.seek(SeekFrom::Start(3_500_000)).unwrap();
        f.read_exact(&mut buf).unwrap();
        assert_eq!(buf, body[3_500_000..3_501_000]);
        f.seek(SeekFrom::Start(10)).unwrap();
        f.read_exact(&mut buf).unwrap();
        assert_eq!(buf, body[10..1010]);
        let mut all = vec![];
        f.seek(SeekFrom::Start(0)).unwrap();
        f.read_to_end(&mut all).unwrap();
        assert!(all == body);
    }

    #[test]
    fn remote_file_resumes_after_a_dropped_connection() {
        let body: Vec<u8> = (0..1_000_000u32).map(|i| (i % 253) as u8).collect();
        let mut f = RemoteFile::open(&serve_cut(body.clone(), 300_000, true)).unwrap();
        let mut all = vec![];
        f.read_to_end(&mut all).unwrap();
        assert!(all == body);
    }

    /// First response breaks off; every Range request after it gets 206 with an empty body.
    #[test]
    fn empty_range_responses_fail_after_the_retry_budget() {
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = l.local_addr().unwrap();
        let requests = Arc::new(AtomicUsize::new(0));
        let count = requests.clone();
        const LEN: usize = 1_000_000;
        std::thread::spawn(move || {
            for (n, s) in l.incoming().enumerate() {
                let mut s = s.unwrap();
                count.fetch_add(1, Ordering::SeqCst);
                let mut start = 0;
                for line in BufReader::new(&s).lines() {
                    let line = line.unwrap();
                    if line.is_empty() { break }
                    if let Some(r) = line.to_lowercase().strip_prefix("range: bytes=") {
                        start = r.trim_end_matches('-').parse().unwrap();
                    }
                }
                if n == 0 {
                    let _ = s.write_all(format!("HTTP/1.1 200 OK\r\naccept-ranges: bytes\r\ncontent-length: {LEN}\r\nconnection: close\r\n\r\n").as_bytes());
                    let _ = s.write_all(&vec![7u8; 100_000]);
                } else {
                    let _ = s.write_all(format!("HTTP/1.1 206 Partial Content\r\ncontent-range: bytes {start}-{}/{LEN}\r\naccept-ranges: bytes\r\ncontent-length: 0\r\nconnection: close\r\n\r\n", LEN - 1).as_bytes());
                }
            }
        });
        let mut f = RemoteFile::open(&format!("http://{addr}/x")).unwrap();
        let mut all = vec![];
        assert!(f.read_to_end(&mut all).is_err());
        assert_eq!(all.len(), 100_000);
        let n = requests.load(Ordering::SeqCst);
        assert!(n <= RETRIES as usize + 2, "{n} requests");
    }

    #[test]
    fn ignored_range_fails_instead_of_misplacing_bytes() {
        let body: Vec<u8> = (0..1_000_000u32).map(|i| (i % 253) as u8).collect();
        let mut f = RemoteFile::open(&serve_cut(body.clone(), 300_000, false)).unwrap();
        let mut all = vec![];
        assert!(f.read_to_end(&mut all).is_err());
        assert!(all[..] == body[..all.len()], "only correctly placed bytes were read");
    }
}
