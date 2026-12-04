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
use std::sync::atomic::Ordering;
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

pub(crate) fn is_audio(p: &Path) -> bool {
    p.extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| AUDIO_EXT.contains(&e.to_ascii_lowercase().as_str()))
}

/// Result of walking the scan roots.
#[derive(Default)]
struct Walk {
    /// (path, mtime, size) of every audio file found.
    files: Vec<(String, i64, i64)>,
    /// Roots that exist (a missing, unmounted root must not delete its tracks).
    live_roots: Vec<PathBuf>,
    /// Roots whose walk can't be trusted to list everything: no audio file at all (an empty
    /// mount point) or an error without a path. Nothing under them is deleted.
    untrusted_roots: Vec<PathBuf>,
    /// Paths the walk failed to read (unreadable dirs, broken links): nothing below is deleted.
    error_paths: Vec<PathBuf>,
}

/// True for paths inside the file manager's trash (never indexed, even through a link).
fn in_trash(p: &Path, trash: &Path, real_trash: Option<&Path>) -> bool {
    p.starts_with(trash)
        || real_trash.is_some_and(|t| p.canonicalize().is_ok_and(|c| c.starts_with(t)))
}

fn walk(roots: Vec<PathBuf>, trash: PathBuf) -> Walk {
    let mut w = Walk {
        live_roots: roots.into_iter().filter(|r| r.is_dir()).collect(),
        ..Default::default()
    };
    let real_trash = trash.canonicalize().ok();
    for root in &w.live_roots {
        let before = w.files.len();
        let entries = walkdir::WalkDir::new(root)
            .follow_links(true)
            .into_iter()
            .filter_entry(|e| {
                !(e.file_type().is_dir()
                    && (e.path().starts_with(&trash)
                        || (e.path_is_symlink()
                            && in_trash(e.path(), &trash, real_trash.as_deref()))))
            });
        for e in entries {
            let e = match e {
                Ok(e) => e,
                Err(err) => {
                    tracing::warn!("scan: {err}");
                    match err.path() {
                        Some(p) => w.error_paths.push(p.to_path_buf()),
                        None => w.untrusted_roots.push(root.clone()),
                    }
                    continue;
                }
            };
            if !(e.file_type().is_file() && is_audio(e.path())) {
                continue;
            }
            // Paths are stored as text; a non-UTF-8 name can't be stored losslessly.
            let Some(path) = e.path().to_str() else {
                tracing::warn!(
                    "scan: skipping {}: the file name is not valid UTF-8; rename it to index it",
                    e.path().display()
                );
                continue;
            };
            match e.metadata() {
                Ok(m) => w
                    .files
                    .push((path.to_string(), mtime_of(&m), m.len() as i64)),
                Err(err) => {
                    tracing::warn!("scan: {err}");
                    w.error_paths.push(e.path().to_path_buf());
                }
            }
        }
        if w.files.len() == before {
            w.untrusted_roots.push(root.clone());
        }
    }
    w
}

/// True when `path` (under `root`) is really gone: it doesn't exist and the nearest existing
/// folder above it can be read (so the file isn't just hidden by a permission or mount problem).
fn confirmed_missing(path: &Path, root: &Path) -> bool {
    match std::fs::symlink_metadata(path) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        _ => return false,
    }
    let mut dir = path.parent();
    while let Some(d) = dir {
        if d.exists() {
            return std::fs::read_dir(d).is_ok();
        }
        if d == root {
            return false;
        }
        dir = d.parent();
    }
    false
}

/// A track whose file vanished in this scan; a new file with the same content is a rename.
struct Gone {
    id: Id,
    path: String,
    size: i64,
    duration_ms: i64,
    title: String,
    artist: String,
    album: String,
}

impl Gone {
    fn same_content(&self, size: i64, m: &Meta) -> bool {
        self.size == size
            && self.duration_ms == m.duration_ms
            && self.title == m.title
            && self.artist.eq_ignore_ascii_case(&m.artist)
            && self.album.eq_ignore_ascii_case(&m.album)
    }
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
    let trash = state.config.trash_dir();
    let w = tokio::task::spawn_blocking(move || walk(roots, trash)).await?;
    state.scan.lock().unwrap().total = w.files.len() as u64;

    type Existing = (Id, String, i64, i64, i64, String, String, String);
    let rows: Vec<Existing> = sqlx::query_as(
        "SELECT t.id, t.path, t.mtime, t.size, t.duration_ms, t.title, ar.name, al.title \
         FROM tracks t JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id",
    )
    .fetch_all(&state.db)
    .await?;
    let walked: HashSet<&str> = w.files.iter().map(|f| f.0.as_str()).collect();
    let mut existing: HashMap<String, (Id, i64, i64)> = HashMap::with_capacity(rows.len());
    let mut gone: Vec<Gone> = Vec::new();
    for (id, path, mtime, size, duration_ms, title, artist, album) in rows {
        existing.insert(path.clone(), (id, mtime, size));
        if !walked.contains(path.as_str()) {
            let p = Path::new(&path);
            let Some(root) = w.live_roots.iter().find(|r| p.starts_with(r)) else {
                continue; // under a missing root: kept
            };
            if w.untrusted_roots.contains(root)
                || w.error_paths.iter().any(|e| p.starts_with(e))
                || !confirmed_missing(p, root)
            {
                continue;
            }
            gone.push(Gone {
                id,
                path: path.clone(),
                size,
                duration_ms,
                title,
                artist,
                album,
            });
        }
    }
    let mut warned = HashSet::new();
    for r in &w.untrusted_roots {
        if warned.insert(r) && existing.keys().any(|p| Path::new(p).starts_with(r)) {
            tracing::warn!(
                "scan: {} is empty or could not be read fully (unmounted?); keeping its tracks",
                r.display()
            );
        }
    }
    let skipped: HashMap<String, (i64, i64)> =
        sqlx::query_as::<_, (String, i64, i64)>("SELECT path, mtime, size FROM scan_skipped")
            .fetch_all(&state.db)
            .await?
            .into_iter()
            .map(|(p, m, s)| (p, (m, s)))
            .collect();

    let folder_covers: Arc<Mutex<HashMap<PathBuf, Option<String>>>> = Default::default();
    let mut changed = false;
    for (path, mtime, size) in &w.files {
        let (mtime, size) = (*mtime, *size);
        let prev = existing.get(path).copied();
        let unchanged = |p: Option<(i64, i64)>| p.is_some_and(|(m, s)| m == mtime && s == size);
        if unchanged(prev.map(|p| (p.1, p.2)))
            || (prev.is_none() && unchanged(skipped.get(path).copied()))
        {
            state.scan.lock().unwrap().scanned += 1;
            continue;
        }
        let covers_dir = state.config.covers_dir();
        let fc = folder_covers.clone();
        let p = PathBuf::from(path);
        let meta = tokio::task::spawn_blocking(move || read_meta(&p, &covers_dir, &fc)).await?;
        let mut id = prev.map(|p| p.0);
        let mut renamed = false;
        if id.is_none() {
            if let Some(i) = gone.iter().position(|g| g.same_content(size, &meta)) {
                let g = gone.swap_remove(i);
                tracing::info!("scan: {} was renamed to {path}", g.path);
                id = Some(g.id);
                renamed = true;
            } else if meta.duration_ms == 0 && !meta.has_tag {
                tracing::warn!("scan: {path}: no decodable audio; skipped until the file changes");
                sqlx::query(
                    "INSERT OR REPLACE INTO scan_skipped(path, mtime, size) VALUES (?, ?, ?)",
                )
                .bind(path)
                .bind(mtime)
                .bind(size)
                .execute(&state.db)
                .await?;
                state.scan.lock().unwrap().scanned += 1;
                continue;
            }
        }
        if let Err(e) = upsert_track(state, id, path, mtime, size, meta, renamed).await {
            tracing::warn!("{path}: {e:#}");
        } else {
            changed = true;
            if skipped.contains_key(path) {
                sqlx::query("DELETE FROM scan_skipped WHERE path = ?")
                    .bind(path)
                    .execute(&state.db)
                    .await?;
            }
            let mut s = state.scan.lock().unwrap();
            if id.is_some() {
                s.updated += 1
            } else {
                s.added += 1
            }
        }
        state.scan.lock().unwrap().scanned += 1;
    }
    for p in skipped.keys().filter(|p| !walked.contains(p.as_str())) {
        sqlx::query("DELETE FROM scan_skipped WHERE path = ?")
            .bind(p)
            .execute(&state.db)
            .await?;
    }
    for g in &gone {
        sqlx::query("DELETE FROM tracks WHERE id = ?")
            .bind(g.id)
            .execute(&state.db)
            .await?;
        let _ = crate::transcode::remove_track(state, g.id).await;
        state.scan.lock().unwrap().removed += 1;
        changed = true;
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
    /// The file had a readable tag.
    pub has_tag: bool,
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
                m.has_tag = true;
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

/// Whether `data` decodes as an image (within memory limits), not just starts like one.
fn decodes(data: &[u8]) -> bool {
    let mut r = image::ImageReader::new(std::io::Cursor::new(data));
    let mut limits = image::Limits::default();
    limits.max_image_width = Some(10_000);
    limits.max_image_height = Some(10_000);
    limits.max_alloc = Some(256 * 1024 * 1024);
    r.limits(limits);
    r.with_guessed_format().is_ok_and(|r| r.decode().is_ok())
}

/// Stores original cover bytes as covers/<id>.jpg (id = content hash) and returns the id.
/// The image is decoded once before it is stored, so a broken cover is never adopted.
pub fn save_cover(covers_dir: &Path, data: &[u8]) -> std::io::Result<String> {
    if data.is_empty() || image::guess_format(data).is_err() {
        return Err(std::io::Error::other("not an image"));
    }
    let id = hex::encode(&Sha256::digest(data)[..16]);
    let path = covers_dir.join(format!("{id}.jpg"));
    if !path.exists() {
        if !decodes(data) {
            return Err(std::io::Error::other("image does not decode"));
        }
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

/// Inserts or updates a track. `renamed`: same content at a new path, so derived data
/// (transcodes, analysis, lyrics) stays.
async fn upsert_track(
    state: &AppState,
    id: Option<Id>,
    path: &str,
    mtime: i64,
    size: i64,
    mut m: Meta,
    renamed: bool,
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
    if let Some(id) = id.filter(|_| !renamed) {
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
    let trash = state.config.trash_dir();
    let mut w = notify::recommended_watcher(move |res: notify::Result<notify::Event>| {
        // Changes inside the trash never trigger a scan.
        if res.is_ok_and(|e| {
            !matches!(e.kind, EventKind::Access(_))
                && (e.paths.is_empty() || e.paths.iter().any(|p| !p.starts_with(&trash)))
        }) {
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

/// Longest one loudness measurement may take before its child is killed.
const LOUDNESS_TIMEOUT: Duration = Duration::from_secs(300);
/// Address space limit of the loudness child: a corrupt header asking for gigabytes fails there.
const LOUDNESS_MEMORY_LIMIT: u64 = 1 << 30;

/// Analyses tracks without gain one by one, each in a `mesic-server loudness <file>` child
/// process at nice 19 (memory-capped, killed after a timeout), so a corrupt file that makes the
/// decoder abort or allocate wildly can't take the server down. A track is marked checked
/// before it is measured, so a crash never makes it retry forever.
pub fn spawn_loudness(state: &AppState) {
    if state.loudness_running.swap(true, Ordering::SeqCst) {
        return;
    }
    let st = state.clone();
    // Tests run in-process (the test binary has no `loudness` subcommand).
    let exe = if cfg!(test) {
        None
    } else {
        std::env::current_exe().ok()
    };
    tokio::spawn(async move {
        /// Clears the running flag on drop, so a worker cancelled mid-run (runtime shut down)
        /// doesn't block every later start.
        struct Running<'a>(&'a AppState);
        impl Drop for Running<'_> {
            fn drop(&mut self) {
                self.0.loudness_running.store(false, Ordering::SeqCst);
            }
        }
        loop {
            {
                let _running = Running(&st);
                loudness_pass(&st, exe.as_deref()).await;
            }
            // A track queued after the last query but before the flag was cleared found the
            // worker still running and didn't start one: pick it up here.
            let more: Option<Id> =
                sqlx::query_scalar("SELECT id FROM tracks WHERE gain_checked = 0 LIMIT 1")
                    .fetch_optional(&st.db)
                    .await
                    .unwrap_or(None);
            if more.is_none() || st.loudness_running.swap(true, Ordering::SeqCst) {
                break;
            }
        }
    });
}

/// Measures tracks without gain until none is left (or the database fails).
async fn loudness_pass(st: &AppState, exe: Option<&Path>) {
    loop {
        let next: Option<(Id, String)> =
            sqlx::query_as("SELECT id, path FROM tracks WHERE gain_checked = 0 LIMIT 1")
                .fetch_optional(&st.db)
                .await
                .unwrap_or(None);
        let Some((id, path)) = next else { break };
        if sqlx::query("UPDATE tracks SET gain_checked = 1 WHERE id = ?")
            .bind(id)
            .execute(&st.db)
            .await
            .is_err()
        {
            break;
        }
        let gain = match exe {
            Some(exe) => loudness_in_child(exe, &path).await,
            None => {
                let p = PathBuf::from(&path);
                tokio::task::spawn_blocking(move || {
                    std::panic::catch_unwind(|| r128_gain(&p)).ok().flatten()
                })
                .await
                .ok()
                .flatten()
            }
        };
        if let Some(g) = gain {
            let _ = sqlx::query("UPDATE tracks SET gain_db = COALESCE(gain_db, ?) WHERE id = ?")
                .bind(g)
                .bind(id)
                .execute(&st.db)
                .await;
        }
    }
}

async fn loudness_in_child(exe: &Path, path: &str) -> Option<f64> {
    let child = tokio::process::Command::new(exe)
        .args(["loudness", path])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .env("RUST_LOG", "error")
        .kill_on_drop(true)
        .spawn();
    let child = match child {
        Ok(c) => c,
        Err(e) => {
            tracing::warn!("loudness: can't start analyser: {e}");
            return None;
        }
    };
    match tokio::time::timeout(LOUDNESS_TIMEOUT, child.wait_with_output()).await {
        Ok(Ok(o)) if o.status.success() => String::from_utf8_lossy(&o.stdout).trim().parse().ok(),
        Ok(Ok(o)) => {
            tracing::warn!("loudness of {path}: analyser exited with {}", o.status);
            None
        }
        Ok(Err(e)) => {
            tracing::warn!("loudness of {path}: {e}");
            None
        }
        Err(_) => {
            tracing::warn!("loudness of {path}: timed out");
            None
        }
    }
}

/// Entry point of `mesic-server loudness <file>`: prints the gain in dB, or nothing when the
/// file can't be measured. Runs at nice 19 with a 1 GiB address space limit.
pub fn loudness_cli(args: &[String]) -> ! {
    #[cfg(target_os = "linux")]
    unsafe {
        libc::setpriority(libc::PRIO_PROCESS, 0, 19);
        let lim = libc::rlimit {
            rlim_cur: LOUDNESS_MEMORY_LIMIT,
            rlim_max: LOUDNESS_MEMORY_LIMIT,
        };
        libc::setrlimit(libc::RLIMIT_AS, &lim);
    }
    let Some(path) = args.first() else {
        eprintln!("usage: mesic-server loudness <file>");
        std::process::exit(2);
    };
    if let Some(g) = r128_gain(Path::new(path)) {
        println!("{g}");
    }
    std::process::exit(0)
}

/// Upper bounds for one measurement (a corrupt header can claim anything).
const MAX_CHANNELS: usize = 32;
const MAX_RATE: u32 = 768_000;
const MAX_PACKET_BYTES: usize = 16 << 20;
const MAX_SECONDS: u64 = 4 * 3600;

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
    let mut frames: u64 = 0;
    while let Ok(packet) = format.next_packet() {
        if packet.track_id() != tid {
            continue;
        }
        if packet.data.len() > MAX_PACKET_BYTES {
            return None;
        }
        let audio = match dec.decode(&packet) {
            Ok(a) => a,
            Err(Error::DecodeError(_)) => continue,
            Err(_) => break,
        };
        let spec = *audio.spec();
        let channels = spec.channels.count();
        if channels == 0
            || channels > MAX_CHANNELS
            || spec.rate == 0
            || spec.rate > MAX_RATE
            || audio.capacity() > spec.rate as usize * 10
        {
            return None;
        }
        frames += audio.frames() as u64;
        if frames > MAX_SECONDS * spec.rate as u64 {
            break;
        }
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
