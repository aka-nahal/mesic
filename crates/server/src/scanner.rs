//! Library scanner: incremental walk (mtime+size), tags via lofty, covers, file watcher,
//! and a low-priority EBU R128 loudness pass for tracks without ReplayGain.
use crate::db::{now, set_setting, setting};
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use lofty::picture::PictureType;
use lofty::prelude::*;
use lofty::tag::ItemKey;
use mesic_core::Id;
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

const AUDIO_EXT: &[&str] = &["mp3", "flac", "m4a", "mp4", "aac", "ogg", "opus", "wav"];
/// Setting holding the unix time the last scan finished (shown after a restart).
const KEY_LAST_SCAN: &str = "last_scan_finished";
/// Allowed thumbnail sizes (requests are rounded up to one of these).
pub const COVER_SIZES: &[u32] = &[64, 128, 256, 512];

/// Starts a scan in the background (or queues another pass if one is running).
pub async fn trigger_scan(state: &AppState) {
    let st = state.clone();
    tokio::spawn(async move {
        if let Err(e) = run_scan(&st).await {
            tracing::error!("scan failed: {e:#}");
        }
    });
}

/// Runs a scan to completion (repeating while new triggers arrive), then wakes transcoding and loudness analysis.
pub async fn run_scan(state: &AppState) -> anyhow::Result<()> {
    let Ok(_guard) = state.scan_lock.try_lock() else {
        state.scan_again.store(true, Ordering::Relaxed);
        return Ok(());
    };
    loop {
        state.scan_again.store(false, Ordering::Relaxed);
        let res = scan_once(state).await;
        let finished = now();
        {
            let mut s = state.scan.lock().unwrap();
            s.running = false;
            s.last_finished = Some(finished);
        }
        if let Err(e) = set_setting(&state.db, KEY_LAST_SCAN, &finished.to_string()).await {
            tracing::warn!("saving last scan time: {e}");
        }
        res?;
        if !state.scan_again.load(Ordering::Relaxed) {
            break;
        }
    }
    crate::transcode::wake(state);
    spawn_loudness(state);
    Ok(())
}

/// Loads the persisted last scan finish time into the live status (call once at startup).
pub async fn restore_last_finished(state: &AppState) {
    let t = setting(&state.db, KEY_LAST_SCAN)
        .await
        .and_then(|v| v.parse::<i64>().ok());
    if let Some(t) = t {
        let mut s = state.scan.lock().unwrap();
        if s.last_finished.is_none() {
            s.last_finished = Some(t);
        }
    }
}

fn mtime_of(m: &std::fs::Metadata) -> i64 {
    m.modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

fn is_audio(p: &Path) -> bool {
    p.extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| AUDIO_EXT.contains(&e.to_ascii_lowercase().as_str()))
}

async fn scan_once(state: &AppState) -> anyhow::Result<()> {
    let roots = state.config.scan_roots();
    let _ = tokio::fs::create_dir_all(state.config.uploads_dir()).await;
    tokio::fs::create_dir_all(state.config.covers_dir()).await?;
    {
        let mut s = state.scan.lock().unwrap();
        *s = mesic_core::ScanStatus {
            running: true,
            scanned: 0,
            total: 0,
            added: 0,
            updated: 0,
            removed: 0,
            last_finished: s.last_finished,
        };
    }
    // Walk only roots that exist: a missing (unmounted) root must not delete its tracks.
    let (files, live_roots) = tokio::task::spawn_blocking(move || {
        let live: Vec<PathBuf> = roots.into_iter().filter(|r| r.is_dir()).collect();
        let mut files = Vec::new();
        for root in &live {
            for e in walkdir::WalkDir::new(root)
                .follow_links(true)
                .into_iter()
                .filter_map(Result::ok)
            {
                if e.file_type().is_file() && is_audio(e.path()) {
                    if let Ok(m) = e.metadata() {
                        files.push((
                            e.path().to_string_lossy().into_owned(),
                            mtime_of(&m),
                            m.len() as i64,
                        ));
                    }
                }
            }
        }
        (files, live)
    })
    .await?;
    state.scan.lock().unwrap().total = files.len() as u64;

    let existing: HashMap<String, (Id, i64, i64)> =
        sqlx::query_as::<_, (Id, String, i64, i64)>("SELECT id, path, mtime, size FROM tracks")
            .fetch_all(&state.db)
            .await?
            .into_iter()
            .map(|(id, p, m, s)| (p, (id, m, s)))
            .collect();
    let folder_covers: Arc<Mutex<HashMap<PathBuf, Option<String>>>> = Default::default();
    let mut seen = HashSet::with_capacity(files.len());
    let mut changed = false;
    for (path, mtime, size) in files {
        let prev = existing.get(&path).copied();
        seen.insert(path.clone());
        if prev.is_none_or(|(_, m, s)| m != mtime || s != size) {
            let covers_dir = state.config.covers_dir();
            let fc = folder_covers.clone();
            let p = PathBuf::from(&path);
            let meta = tokio::task::spawn_blocking(move || read_meta(&p, &covers_dir, &fc)).await?;
            if let Err(e) = upsert_track(state, prev.map(|p| p.0), &path, mtime, size, meta).await {
                tracing::warn!("{path}: {e:#}");
            } else {
                changed = true;
                let mut s = state.scan.lock().unwrap();
                if prev.is_some() {
                    s.updated += 1
                } else {
                    s.added += 1
                }
            }
        }
        state.scan.lock().unwrap().scanned += 1;
    }
    for (path, (id, _, _)) in &existing {
        if !seen.contains(path) && live_roots.iter().any(|r| Path::new(path).starts_with(r)) {
            sqlx::query("DELETE FROM tracks WHERE id = ?")
                .bind(id)
                .execute(&state.db)
                .await?;
            let _ = crate::transcode::remove_track(state, *id).await;
            state.scan.lock().unwrap().removed += 1;
            changed = true;
        }
    }
    if changed {
        sqlx::query(
            "DELETE FROM albums WHERE NOT EXISTS (SELECT 1 FROM tracks WHERE album_id = albums.id)",
        )
        .execute(&state.db)
        .await?;
        sqlx::query("DELETE FROM artists WHERE NOT EXISTS (SELECT 1 FROM tracks WHERE artist_id = artists.id) \
                     AND NOT EXISTS (SELECT 1 FROM albums WHERE artist_id = artists.id)").execute(&state.db).await?;
    }
    let s = state.scan_status();
    tracing::info!(
        "scan done: {} files, {} added, {} updated, {} removed",
        s.total,
        s.added,
        s.updated,
        s.removed
    );
    Ok(())
}

#[derive(Debug, Default)]
pub struct Meta {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub album_artist: Option<String>,
    pub track_no: Option<u32>,
    pub disc_no: Option<u32>,
    pub year: Option<u32>,
    pub genre: Option<String>,
    pub duration_ms: i64,
    pub sample_rate: Option<u32>,
    pub channels: Option<u8>,
    pub bitrate: Option<u32>,
    pub format: String,
    pub gain_db: Option<f64>,
    pub cover_id: Option<String>,
    pub lyrics: Option<String>,
}

fn clean(s: Option<std::borrow::Cow<'_, str>>) -> Option<String> {
    s.map(|s| s.trim().to_string()).filter(|s| !s.is_empty())
}

/// Reads tags/properties with lofty, with fallbacks (title = file stem, "Unknown Artist/Album").
pub fn read_meta(
    path: &Path,
    covers_dir: &Path,
    folder_covers: &Mutex<HashMap<PathBuf, Option<String>>>,
) -> Meta {
    let mut m = Meta {
        format: path
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_ascii_lowercase(),
        ..Default::default()
    };
    match lofty::read_from_path(path) {
        Ok(f) => {
            let p = f.properties();
            m.duration_ms = p.duration().as_millis() as i64;
            m.sample_rate = p.sample_rate();
            m.channels = p.channels();
            m.bitrate = p.audio_bitrate();
            if let Some(t) = f.primary_tag().or_else(|| f.first_tag()) {
                m.title = clean(t.title()).unwrap_or_default();
                m.artist = clean(t.artist()).unwrap_or_default();
                m.album = clean(t.album()).unwrap_or_default();
                m.album_artist = t
                    .get_string(&ItemKey::AlbumArtist)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(String::from);
                m.track_no = t.track();
                m.disc_no = t.disk();
                m.year = t.year();
                m.genre = clean(t.genre());
                m.gain_db = t
                    .get_string(&ItemKey::ReplayGainTrackGain)
                    .and_then(parse_gain);
                m.lyrics = t
                    .get_string(&ItemKey::Lyrics)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(String::from);
                let pic = t
                    .pictures()
                    .iter()
                    .find(|p| p.pic_type() == PictureType::CoverFront)
                    .or_else(|| t.pictures().first());
                m.cover_id = pic.and_then(|p| save_cover(covers_dir, p.data()).ok());
            }
        }
        Err(e) => tracing::warn!("tags {}: {e}", path.display()),
    }
    if m.title.is_empty() {
        m.title = path
            .file_stem()
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_default();
    }
    if m.artist.is_empty() {
        m.artist = "Unknown Artist".into();
    }
    if m.album.is_empty() {
        m.album = "Unknown Album".into();
    }
    if m.cover_id.is_none() {
        if let Some(dir) = path.parent() {
            let mut fc = folder_covers.lock().unwrap();
            m.cover_id = fc
                .entry(dir.to_path_buf())
                .or_insert_with(|| folder_cover(dir, covers_dir))
                .clone();
        }
    }
    m
}

/// "-6.50 dB" -> -6.5
fn parse_gain(s: &str) -> Option<f64> {
    s.trim()
        .trim_end_matches(|c: char| c.is_alphabetic() || c.is_whitespace())
        .trim()
        .parse()
        .ok()
        .filter(|g: &f64| g.is_finite())
}

fn folder_cover(dir: &Path, covers_dir: &Path) -> Option<String> {
    let mut found: Vec<PathBuf> = std::fs::read_dir(dir)
        .ok()?
        .filter_map(Result::ok)
        .map(|e| e.path())
        .filter(|p| {
            let stem = p
                .file_stem()
                .and_then(|s| s.to_str())
                .unwrap_or("")
                .to_ascii_lowercase();
            let ext = p
                .extension()
                .and_then(|s| s.to_str())
                .unwrap_or("")
                .to_ascii_lowercase();
            ["cover", "folder", "front"].contains(&stem.as_str())
                && ["jpg", "jpeg", "png"].contains(&ext.as_str())
        })
        .collect();
    found.sort();
    let data = std::fs::read(found.first()?).ok()?;
    save_cover(covers_dir, &data).ok()
}

/// Stores original cover bytes as covers/<id>.jpg (id = content hash) and returns the id.
pub fn save_cover(covers_dir: &Path, data: &[u8]) -> std::io::Result<String> {
    if data.is_empty() || image::guess_format(data).is_err() {
        return Err(std::io::Error::other("not an image"));
    }
    let id = hex::encode(&Sha256::digest(data)[..16]);
    let path = covers_dir.join(format!("{id}.jpg"));
    if !path.exists() {
        let tmp = covers_dir.join(format!("{id}.tmp-{}", crate::auth::random_token(6)));
        std::fs::write(&tmp, data)?;
        std::fs::rename(&tmp, &path)?;
    }
    Ok(id)
}

/// Path of a cover (original when `size` is None, else a cached JPEG thumbnail of the next allowed size).
pub async fn cover_file(state: &AppState, cover_id: &str, size: Option<u32>) -> AppResult<PathBuf> {
    if cover_id.len() != 32 || !cover_id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(AppError::NotFound);
    }
    let dir = state.config.covers_dir();
    let orig = dir.join(format!("{cover_id}.jpg"));
    if !orig.exists() {
        return Err(AppError::NotFound);
    }
    let Some(size) = size else { return Ok(orig) };
    let size = COVER_SIZES
        .iter()
        .copied()
        .find(|s| *s >= size)
        .unwrap_or(*COVER_SIZES.last().unwrap());
    let thumb = dir.join(format!("{cover_id}_{size}.jpg"));
    if thumb.exists() {
        return Ok(thumb);
    }
    let t = thumb.clone();
    tokio::task::spawn_blocking(move || -> anyhow::Result<()> {
        let img = image::ImageReader::open(&orig)?
            .with_guessed_format()?
            .decode()?;
        let img = img
            .resize(size, size, image::imageops::FilterType::Triangle)
            .to_rgb8();
        let tmp = t.with_extension(format!("tmp-{}", crate::auth::random_token(6)));
        let mut out = std::io::BufWriter::new(std::fs::File::create(&tmp)?);
        image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, 85).encode_image(&img)?;
        drop(out);
        std::fs::rename(&tmp, &t)?;
        Ok(())
    })
    .await??;
    Ok(thumb)
}

async fn upsert_track(
    state: &AppState,
    id: Option<Id>,
    path: &str,
    mtime: i64,
    size: i64,
    mut m: Meta,
) -> anyhow::Result<()> {
    let db = &state.db;
    let t = now();
    if let Some(id) = id {
        apply_override(state, id, &mut m).await?;
    }
    let artist_id = artist_id_for(state, &m.artist).await?;
    let album_artist_id = match &m.album_artist {
        Some(a) => artist_id_for(state, a).await?,
        None => artist_id,
    };
    sqlx::query("INSERT OR IGNORE INTO albums(artist_id, title, year, genre, cover_id, added_at) VALUES (?, ?, ?, ?, ?, ?)")
        .bind(album_artist_id).bind(&m.album).bind(m.year).bind(&m.genre).bind(&m.cover_id).bind(t).execute(db).await?;
    let album_id: Id =
        sqlx::query_scalar("SELECT id FROM albums WHERE artist_id = ? AND title = ?")
            .bind(album_artist_id)
            .bind(&m.album)
            .fetch_one(db)
            .await?;
    sqlx::query("UPDATE albums SET cover_id = COALESCE(cover_id, ?), year = COALESCE(year, ?), genre = COALESCE(genre, ?) \
                 WHERE id = ? AND (cover_id IS NULL OR year IS NULL OR genre IS NULL)")
        .bind(&m.cover_id).bind(m.year).bind(&m.genre).bind(album_id).execute(db).await?;
    let q = match id {
        Some(_) => "UPDATE tracks SET path = ?1, mtime = ?2, size = ?3, title = ?4, artist_id = ?5, album_id = ?6, album_artist = ?7, \
            track_no = ?8, disc_no = ?9, year = ?10, genre = ?11, duration_ms = ?12, sample_rate = ?13, channels = ?14, bitrate = ?15, \
            format = ?16, gain_db = ?17, gain_checked = ?18, cover_id = ?19, lyrics = ?20, updated_at = ?21 WHERE id = ?22",
        None => "INSERT INTO tracks(path, mtime, size, title, artist_id, album_id, album_artist, track_no, disc_no, year, genre, \
            duration_ms, sample_rate, channels, bitrate, format, gain_db, gain_checked, cover_id, lyrics, updated_at, added_at) \
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21, ?21)",
    };
    sqlx::query(q)
        .bind(path)
        .bind(mtime)
        .bind(size)
        .bind(&m.title)
        .bind(artist_id)
        .bind(album_id)
        .bind(&m.album_artist)
        .bind(m.track_no)
        .bind(m.disc_no)
        .bind(m.year)
        .bind(&m.genre)
        .bind(m.duration_ms)
        .bind(m.sample_rate)
        .bind(m.channels.map(i64::from))
        .bind(m.bitrate)
        .bind(&m.format)
        .bind(m.gain_db)
        .bind(m.gain_db.is_some())
        .bind(&m.cover_id)
        .bind(&m.lyrics)
        .bind(t)
        .bind(id)
        .execute(db)
        .await?;
    if let Some(id) = id {
        // Source changed: drop derived data.
        crate::transcode::remove_track(state, id).await?;
        sqlx::query("DELETE FROM analysis WHERE track_id = ?")
            .bind(id)
            .execute(db)
            .await?;
        sqlx::query("DELETE FROM lyrics_cache WHERE track_id = ?")
            .bind(id)
            .execute(db)
            .await?;
    }
    Ok(())
}

/// Admin tag edits that could not be written to the file (`tag_overrides`) win over the
/// file's tags, so they survive rescans.
async fn apply_override(state: &AppState, id: Id, m: &mut Meta) -> anyhow::Result<()> {
    type Row = (
        String,
        String,
        String,
        Option<u32>,
        Option<u32>,
        Option<String>,
    );
    let o: Option<Row> = sqlx::query_as(
        "SELECT title, artist, album, track_no, year, genre FROM tag_overrides WHERE track_id = ?",
    )
    .bind(id)
    .fetch_optional(&state.db)
    .await?;
    if let Some((title, artist, album, track_no, year, genre)) = o {
        m.title = title;
        m.artist = artist;
        m.album = album;
        m.track_no = track_no;
        m.year = year;
        m.genre = genre;
    }
    Ok(())
}

/// Id of the artist named `name`, creating it if needed.
pub async fn artist_id_for(state: &AppState, name: &str) -> anyhow::Result<Id> {
    sqlx::query("INSERT OR IGNORE INTO artists(name, created_at) VALUES (?, ?)")
        .bind(name)
        .bind(now())
        .execute(&state.db)
        .await?;
    Ok(sqlx::query_scalar("SELECT id FROM artists WHERE name = ?")
        .bind(name)
        .fetch_one(&state.db)
        .await?)
}

/// Watches MUSIC_DIR and DATA_DIR/uploads; changes (not reads) trigger an incremental scan after ~2 s of quiet.
/// Keep the returned watcher alive.
pub fn start_watcher(state: &AppState) -> Option<notify::RecommendedWatcher> {
    use notify::{EventKind, RecursiveMode, Watcher};
    let _ = std::fs::create_dir_all(state.config.uploads_dir());
    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<()>();
    let mut w = notify::recommended_watcher(move |res: notify::Result<notify::Event>| {
        if res.is_ok_and(|e| !matches!(e.kind, EventKind::Access(_))) {
            let _ = tx.send(());
        }
    })
    .map_err(|e| tracing::warn!("file watcher unavailable: {e}"))
    .ok()?;
    for root in state.config.scan_roots() {
        if let Err(e) = w.watch(&root, RecursiveMode::Recursive) {
            tracing::warn!("cannot watch {}: {e}", root.display());
        }
    }
    let st = state.clone();
    tokio::spawn(async move {
        while rx.recv().await.is_some() {
            // Debounce: wait for 2 s without events.
            loop {
                match tokio::time::timeout(Duration::from_secs(2), rx.recv()).await {
                    Ok(Some(())) => continue,
                    Ok(None) => return,
                    Err(_) => break,
                }
            }
            trigger_scan(&st).await;
        }
    });
    Some(w)
}

// ---------- Loudness (EBU R128) ----------

static LOUDNESS_RUNNING: AtomicBool = AtomicBool::new(false);

/// Analyses tracks without gain one by one on a nice-19 thread; never blocks scanning or streaming.
pub fn spawn_loudness(state: &AppState) {
    if LOUDNESS_RUNNING.swap(true, Ordering::SeqCst) {
        return;
    }
    let st = state.clone();
    tokio::spawn(async move {
        let (tx, rx) =
            std::sync::mpsc::channel::<(PathBuf, tokio::sync::oneshot::Sender<Option<f64>>)>();
        let thread = std::thread::Builder::new()
            .name("loudness".into())
            .spawn(move || {
                #[cfg(target_os = "linux")]
                unsafe {
                    libc::setpriority(libc::PRIO_PROCESS, libc::gettid() as libc::id_t, 19);
                }
                for (path, reply) in rx {
                    let _ = reply.send(r128_gain(&path));
                }
            });
        if thread.is_ok() {
            loop {
                let next: Option<(Id, String)> =
                    sqlx::query_as("SELECT id, path FROM tracks WHERE gain_checked = 0 LIMIT 1")
                        .fetch_optional(&st.db)
                        .await
                        .unwrap_or(None);
                let Some((id, path)) = next else { break };
                let (rtx, rrx) = tokio::sync::oneshot::channel();
                if tx.send((PathBuf::from(path), rtx)).is_err() {
                    break;
                }
                let gain = rrx.await.ok().flatten();
                if sqlx::query("UPDATE tracks SET gain_db = COALESCE(gain_db, ?), gain_checked = 1 WHERE id = ?")
                    .bind(gain).bind(id).execute(&st.db).await.is_err() {
                    break;
                }
            }
        }
        LOUDNESS_RUNNING.store(false, Ordering::SeqCst);
    });
}

/// Decodes the file with symphonia and returns the gain to reach -18 LUFS (ReplayGain 2 reference).
pub fn r128_gain(path: &Path) -> Option<f64> {
    use symphonia::core::{
        audio::SampleBuffer, codecs::DecoderOptions, errors::Error, formats::FormatOptions,
        io::MediaSourceStream, meta::MetadataOptions, probe::Hint,
    };
    let mss = MediaSourceStream::new(
        Box::new(std::fs::File::open(path).ok()?),
        Default::default(),
    );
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
        .ok()?
        .format;
    let track = format
        .tracks()
        .iter()
        .find(|t| t.codec_params.codec != symphonia::core::codecs::CODEC_TYPE_NULL)?;
    let tid = track.id;
    let mut dec = symphonia::default::get_codecs()
        .make(&track.codec_params, &DecoderOptions::default())
        .ok()?;
    let mut ebu: Option<ebur128::EbuR128> = None;
    let mut buf: Option<SampleBuffer<f32>> = None;
    while let Ok(packet) = format.next_packet() {
        if packet.track_id() != tid {
            continue;
        }
        let audio = match dec.decode(&packet) {
            Ok(a) => a,
            Err(Error::DecodeError(_)) => continue,
            Err(_) => break,
        };
        let spec = *audio.spec();
        if buf.as_ref().is_none_or(|b| b.capacity() < audio.capacity()) {
            buf = Some(SampleBuffer::new(audio.capacity() as u64, spec));
        }
        let b = buf.as_mut()?;
        b.copy_interleaved_ref(audio);
        let e = match &mut ebu {
            Some(e) => e,
            None => ebu.insert(
                ebur128::EbuR128::new(spec.channels.count() as u32, spec.rate, ebur128::Mode::I)
                    .ok()?,
            ),
        };
        e.add_frames_f32(b.samples()).ok()?;
    }
    let lufs = ebu?.loudness_global().ok()?;
    lufs.is_finite().then_some(-18.0 - lufs)
}

#[cfg(test)]
mod tests {
    #[test]
    fn gain_parse() {
        assert_eq!(super::parse_gain("-6.50 dB"), Some(-6.5));
        assert_eq!(super::parse_gain("+1.2"), Some(1.2));
        assert_eq!(super::parse_gain("x"), None);
    }
}
