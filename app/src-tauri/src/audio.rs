//! Desktop playback engine: HTTP (Range) → growing buffer → symphonia decode → rodio output.
//! OS media keys / MPRIS via souvlaki.
use std::{
    cell::RefCell,
    io::{self, Read, Seek, SeekFrom},
    sync::{Arc, Condvar, Mutex},
    time::Duration,
};

use rodio::{OutputStream, OutputStreamHandle, Sink, Source};
use souvlaki::{MediaControlEvent, MediaControls, MediaMetadata, MediaPlayback, PlatformConfig};
use symphonia::core::{
    audio::SampleBuffer,
    codecs::{Decoder, DecoderOptions},
    formats::{FormatOptions, FormatReader, SeekMode, SeekTo},
    io::{MediaSource, MediaSourceStream},
    meta::MetadataOptions,
    probe::Hint,
    units::Time,
};
use tauri::{AppHandle, Emitter, Manager, State};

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

impl RemoteFile {
    fn open(url: &str) -> Res<Self> {
        let mut http = reqwest::blocking::Client::builder().timeout(None);
        if url.starts_with("http://127.0.0.1:") {
            http = http.no_proxy(); // downloads' local server
        }
        let http = http.build().map_err(|e| e.to_string())?;
        let first = http.get(url).send().and_then(|r| r.error_for_status()).map_err(|e| e.to_string())?;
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
    loop {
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
            let n = resp.read(&mut chunk).map_err(|e| e.to_string())?;
            if n == 0 { break }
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
        off = next;
        resp = http.get(url).header("Range", format!("bytes={next}-")).send()
            .and_then(|r| r.error_for_status()).map_err(|e| e.to_string())?;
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

// ---------------------------------------------------------------- decoder source

struct Decoded {
    format: Box<dyn FormatReader>,
    decoder: Box<dyn Decoder>,
    track: u32,
    channels: u16,
    rate: u32,
    buf: Vec<f32>,
    pos: usize,
}

impl Decoded {
    fn open(url: &str) -> Res<Self> {
        let mss = MediaSourceStream::new(Box::new(RemoteFile::open(url)?), Default::default());
        let probed = symphonia::default::get_probe()
            .format(&Hint::new(), mss, &FormatOptions { enable_gapless: true, ..Default::default() }, &MetadataOptions::default())
            .map_err(|e| e.to_string())?;
        let format = probed.format;
        let track = format.default_track().ok_or("no audio track")?;
        let params = &track.codec_params;
        let decoder = symphonia::default::get_codecs().make(params, &DecoderOptions::default()).map_err(|e| e.to_string())?;
        Ok(Self {
            track: track.id,
            channels: params.channels.map_or(2, |c| c.count() as u16),
            rate: params.sample_rate.unwrap_or(44_100),
            format,
            decoder,
            buf: vec![],
            pos: 0,
        })
    }

    fn refill(&mut self) -> bool {
        loop {
            let Ok(packet) = self.format.next_packet() else { return false };
            if packet.track_id() != self.track { continue }
            match self.decoder.decode(&packet) {
                Ok(audio) => {
                    let mut sb = SampleBuffer::<f32>::new(audio.capacity() as u64, *audio.spec());
                    sb.copy_interleaved_ref(audio);
                    self.buf.clear();
                    self.buf.extend_from_slice(sb.samples());
                    self.pos = 0;
                    if !self.buf.is_empty() { return true }
                }
                Err(symphonia::core::errors::Error::DecodeError(_)) => continue,
                Err(_) => return false,
            }
        }
    }

    fn seek_to(&mut self, pos: Duration) -> Res<()> {
        let to = SeekTo::Time { time: Time::from(pos.as_secs_f64()), track_id: Some(self.track) };
        self.format.seek(SeekMode::Accurate, to).map_err(|e| e.to_string())?;
        self.decoder.reset();
        self.buf.clear();
        self.pos = 0;
        Ok(())
    }
}

impl Iterator for Decoded {
    type Item = f32;
    fn next(&mut self) -> Option<f32> {
        while self.pos >= self.buf.len() {
            if !self.refill() { return None }
        }
        self.pos += 1;
        Some(self.buf[self.pos - 1])
    }
}

impl Source for Decoded {
    fn current_frame_len(&self) -> Option<usize> { None }
    fn channels(&self) -> u16 { self.channels }
    fn sample_rate(&self) -> u32 { self.rate }
    fn total_duration(&self) -> Option<Duration> { None }
    fn try_seek(&mut self, pos: Duration) -> Result<(), rodio::source::SeekError> {
        self.seek_to(pos).map_err(|e| rodio::source::SeekError::Other(Box::new(io::Error::other(e))))
    }
}

// ---------------------------------------------------------------- engine

struct Inner {
    sink: Option<Sink>,
    /// Position the current source started at (rodio counts from 0 until the first seek).
    offset: Duration,
    volume: f32,
    gain: f32,
    rate: f32,
    playing: bool,
}

pub struct Engine { handle: OutputStreamHandle, inner: Mutex<Inner> }

impl Inner {
    fn apply_volume(&self) {
        if let Some(s) = &self.sink { s.set_volume(self.volume * self.gain) }
    }
    fn position(&self) -> Duration {
        self.sink.as_ref().map_or(Duration::ZERO, |s| self.offset + s.get_pos())
    }
}

thread_local! {
    /// souvlaki controls live on the main thread (required on macOS/Windows).
    static CONTROLS: RefCell<Option<MediaControls>> = const { RefCell::new(None) };
}

pub fn setup(app: &AppHandle) -> Result<(), Box<dyn std::error::Error>> {
    // OutputStream is !Send: keep it alive on its own thread.
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || match OutputStream::try_default() {
        Ok((_stream, handle)) => {
            let _ = tx.send(Ok(handle));
            loop { std::thread::park() } // keeps `_stream` alive
        }
        Err(e) => { let _ = tx.send(Err(e.to_string())); }
    });
    let handle = rx.recv()??;
    app.manage(Engine { handle, inner: Mutex::new(Inner { sink: None, offset: Duration::ZERO, volume: 1.0, gain: 1.0, rate: 1.0, playing: false }) });

    // Time updates + end detection.
    let app2 = app.clone();
    std::thread::spawn(move || loop {
        std::thread::sleep(Duration::from_millis(250));
        let engine = app2.state::<Engine>();
        let mut i = engine.inner.lock().unwrap();
        let Some(sink) = &i.sink else { continue };
        if !i.playing { continue }
        if sink.empty() {
            i.playing = false;
            let _ = app2.emit("player://ended", ());
        } else {
            let _ = app2.emit("player://time", i.position().as_millis() as u64);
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

#[tauri::command]
#[allow(clippy::too_many_arguments)]
pub async fn player_load(app: AppHandle, engine: State<'_, Engine>, url: String, start_ms: u64, gain_db: Option<f32>, title: String, artist: String, album: String) -> Res<()> {
    let start = Duration::from_millis(start_ms);
    let source = tauri::async_runtime::spawn_blocking(move || {
        let mut d = Decoded::open(&url)?;
        if start_ms > 0 { d.seek_to(start)? }
        Ok::<_, String>(d)
    }).await.map_err(|e| e.to_string())??;

    let mut i = engine.inner.lock().unwrap();
    if let Some(old) = i.sink.take() { old.stop() }
    let sink = Sink::try_new(&engine.handle).map_err(|e| e.to_string())?;
    sink.pause();
    sink.set_speed(i.rate);
    sink.append(source);
    i.sink = Some(sink);
    i.offset = start;
    i.playing = false;
    i.gain = 10f32.powf(gain_db.unwrap_or(0.0) / 20.0);
    i.apply_volume();
    controls(&app, move |c| {
        let _ = c.set_metadata(MediaMetadata { title: Some(&title), artist: Some(&artist), album: Some(&album), ..Default::default() });
    });
    Ok(())
}

#[tauri::command]
pub fn player_play(app: AppHandle, engine: State<Engine>) {
    let mut i = engine.inner.lock().unwrap();
    if let Some(s) = &i.sink { s.play() }
    i.playing = true;
    set_playback(&app, true);
}

#[tauri::command]
pub fn player_pause(app: AppHandle, engine: State<Engine>) {
    let mut i = engine.inner.lock().unwrap();
    if let Some(s) = &i.sink { s.pause() }
    i.playing = false;
    set_playback(&app, false);
}

#[tauri::command]
pub async fn player_seek(engine: State<'_, Engine>, ms: u64) -> Res<()> {
    let mut i = engine.inner.lock().unwrap();
    if let Some(s) = &i.sink {
        s.try_seek(Duration::from_millis(ms)).map_err(|e| e.to_string())?;
        i.offset = Duration::ZERO; // rodio's position now includes the seek target
    }
    Ok(())
}

#[tauri::command]
pub fn player_set_rate(engine: State<Engine>, rate: f32) {
    let mut i = engine.inner.lock().unwrap();
    i.rate = rate;
    if let Some(s) = &i.sink { s.set_speed(rate) }
}

#[tauri::command]
pub fn player_set_volume(engine: State<Engine>, volume: f32) {
    let mut i = engine.inner.lock().unwrap();
    i.volume = volume.clamp(0.0, 1.0);
    i.apply_volume();
}

#[tauri::command]
pub fn player_position(engine: State<Engine>) -> u64 {
    engine.inner.lock().unwrap().position().as_millis() as u64
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};

    /// Minimal HTTP server with Range support.
    fn serve(body: Vec<u8>) -> String {
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = l.local_addr().unwrap();
        std::thread::spawn(move || {
            for s in l.incoming() {
                let mut s = s.unwrap();
                let body = body.clone();
                std::thread::spawn(move || {
                    let mut start = 0;
                    for line in BufReader::new(&s).lines() {
                        let line = line.unwrap();
                        if line.is_empty() { break }
                        if let Some(r) = line.to_lowercase().strip_prefix("range: bytes=") {
                            start = r.trim_end_matches('-').parse().unwrap();
                        }
                    }
                    let status = if start > 0 { "206 Partial Content" } else { "200 OK" };
                    let head = format!("HTTP/1.1 {status}\r\naccept-ranges: bytes\r\ncontent-length: {}\r\nconnection: close\r\n\r\n", body.len() - start);
                    let _ = s.write_all(head.as_bytes());
                    for c in body[start..].chunks(16 * 1024) {
                        if s.write_all(c).is_err() { return }
                        std::thread::sleep(Duration::from_millis(1));
                    }
                });
            }
        });
        format!("http://{addr}/x")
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
}
