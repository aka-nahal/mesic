//! Library browser (artists → albums → tracks, search), tag editing and uploads.
use super::{flash, fmt_bytes, fmt_dur, fmt_time, render, Admin, Ctx, FlashQ, OrFail, PageResult};
use crate::db::now;
use crate::scanner;
use crate::state::AppState;
use askama::Template;
use axum::body::{Body, Bytes};
use axum::extract::{Path, Query, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::{Form, Json};
use futures_util::StreamExt;
use mesic_core::Id;
use serde::Deserialize;
use std::io::Write;
use std::path::{Path as FsPath, PathBuf};

/// Extensions accepted by the uploader (same set the scanner indexes).
pub(crate) const UPLOAD_EXT: &[&str] = &["mp3", "flac", "m4a", "mp4", "aac", "ogg", "opus", "wav"];
/// Max size of one uploaded file.
pub(crate) const MAX_UPLOAD: u64 = 500 * 1024 * 1024;
const PAGE: i64 = 200;

pub(crate) struct ArtistRow {
    pub id: Id,
    pub name: String,
    pub albums: i64,
    pub tracks: i64,
}

pub(crate) struct AlbumRow {
    pub id: Id,
    pub title: String,
    pub artist: String,
    pub year: String,
    pub tracks: i64,
    pub cover: Option<String>,
}

pub(crate) struct TrackRow {
    pub id: Id,
    pub no: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub album_id: Id,
    pub duration: String,
    pub format: String,
    pub uploaded: bool,
    /// Missing fields (only filled in the "Missing metadata" view).
    pub missing: String,
}

const TRACK_ROW_SQL: &str = "SELECT t.id, t.disc_no, t.track_no, t.title, ar.name, al.title, al.id, t.duration_ms, \
    COALESCE(t.format, ''), t.path FROM tracks t JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id";

type TrackTuple = (
    Id,
    Option<i64>,
    Option<i64>,
    String,
    String,
    String,
    Id,
    i64,
    String,
    String,
);

fn track_rows(st: &AppState, rows: Vec<TrackTuple>) -> Vec<TrackRow> {
    let uploads = st.config.uploads_dir();
    rows.into_iter()
        .map(
            |(id, disc, no, title, artist, album, album_id, dur, format, path)| TrackRow {
                id,
                no: match (disc, no) {
                    (Some(d), Some(n)) if d > 1 => format!("{d}-{n}"),
                    (_, Some(n)) => n.to_string(),
                    _ => String::new(),
                },
                title,
                artist,
                album,
                album_id,
                duration: fmt_dur(dur),
                format,
                uploaded: FsPath::new(&path).starts_with(&uploads),
                missing: String::new(),
            },
        )
        .collect()
}

type AlbumTuple = (Id, String, String, Option<i64>, i64, Option<String>);

fn album_rows(rows: Vec<AlbumTuple>) -> Vec<AlbumRow> {
    rows.into_iter()
        .map(|(id, title, artist, year, tracks, cover)| AlbumRow {
            id,
            title,
            artist,
            year: year.map(|y| y.to_string()).unwrap_or_default(),
            tracks,
            cover,
        })
        .collect()
}

const ALBUM_ROW_SQL: &str = "SELECT al.id, al.title, ar.name, al.year, \
    (SELECT COUNT(*) FROM tracks t WHERE t.album_id = al.id), al.cover_id FROM albums al JOIN artists ar ON ar.id = al.artist_id";

#[derive(Template)]
#[template(path = "admin/library.html")]
struct LibraryPage {
    c: Ctx,
    q: String,
    artists: Vec<ArtistRow>,
    albums: Vec<AlbumRow>,
    tracks: Vec<TrackRow>,
    page: i64,
    has_more: bool,
    total_artists: i64,
    missing: bool,
    online: bool,
}

/// Tracks with placeholder artist/album, no year, no genre or no cover.
const MISSING_SQL: &str =
    "ar.name = 'Unknown Artist' OR al.title = 'Unknown Album' OR t.year IS NULL \
    OR COALESCE(t.genre, '') = '' OR COALESCE(t.cover_id, al.cover_id) IS NULL";

#[derive(Deserialize, Default)]
pub(crate) struct LibQ {
    #[serde(default)]
    q: String,
    /// String: numbers don't deserialize through `flatten` with urlencoded.
    #[serde(default)]
    page: String,
    #[serde(default)]
    missing: String,
    #[serde(flatten)]
    flash: FlashQ,
}

pub(crate) async fn index(
    State(st): State<AppState>,
    a: Admin,
    Query(q): Query<LibQ>,
) -> PageResult {
    let term = q.q.trim().to_lowercase();
    let page = q.page.parse::<i64>().unwrap_or(0).clamp(0, 100_000);
    let db = &st.db;
    let (artists, albums, mut tracks, has_more);
    let missing = !q.missing.is_empty();
    if missing {
        let rows: Vec<TrackTuple> = sqlx::query_as(&format!(
            "{TRACK_ROW_SQL} WHERE {MISSING_SQL} ORDER BY ar.name, al.title, t.disc_no, t.track_no, t.title LIMIT ? OFFSET ?"
        ))
        .bind(PAGE + 1)
        .bind(page * PAGE)
        .fetch_all(db)
        .await
        .or_fail()?;
        has_more = rows.len() as i64 > PAGE;
        tracks = track_rows(&st, rows.into_iter().take(PAGE as usize).collect());
        for t in &mut tracks {
            let (y, g, c, ar, al): (bool, bool, bool, String, String) = sqlx::query_as(
                "SELECT t.year IS NULL, COALESCE(t.genre, '') = '', COALESCE(t.cover_id, al.cover_id) IS NULL, ar.name, al.title \
                 FROM tracks t JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id WHERE t.id = ?",
            )
            .bind(t.id)
            .fetch_one(db)
            .await
            .or_fail()?;
            let mut m = Vec::new();
            if ar == "Unknown Artist" {
                m.push("artist");
            }
            if al == "Unknown Album" {
                m.push("album");
            }
            if y {
                m.push("year");
            }
            if g {
                m.push("genre");
            }
            if c {
                m.push("cover");
            }
            t.missing = m.join(", ");
        }
        artists = Vec::new();
        albums = Vec::new();
    } else if term.is_empty() {
        let rows: Vec<(Id, String, i64, i64)> = sqlx::query_as(
            "SELECT ar.id, ar.name, (SELECT COUNT(*) FROM albums al WHERE al.artist_id = ar.id), \
             (SELECT COUNT(*) FROM tracks t WHERE t.artist_id = ar.id) FROM artists ar ORDER BY ar.name LIMIT ? OFFSET ?",
        )
        .bind(PAGE + 1)
        .bind(page * PAGE)
        .fetch_all(db)
        .await
        .or_fail()?;
        has_more = rows.len() as i64 > PAGE;
        artists = rows
            .into_iter()
            .take(PAGE as usize)
            .map(|(id, name, albums, tracks)| ArtistRow {
                id,
                name,
                albums,
                tracks,
            })
            .collect();
        albums = Vec::new();
        tracks = Vec::new();
    } else {
        has_more = false;
        let rows: Vec<(Id, String, i64, i64)> = sqlx::query_as(
            "SELECT ar.id, ar.name, (SELECT COUNT(*) FROM albums al WHERE al.artist_id = ar.id), \
             (SELECT COUNT(*) FROM tracks t WHERE t.artist_id = ar.id) FROM artists ar \
             WHERE instr(lower(ar.name), ?) > 0 ORDER BY ar.name LIMIT 50",
        )
        .bind(&term)
        .fetch_all(db)
        .await
        .or_fail()?;
        artists = rows
            .into_iter()
            .map(|(id, name, albums, tracks)| ArtistRow {
                id,
                name,
                albums,
                tracks,
            })
            .collect();
        albums = album_rows(
            sqlx::query_as(&format!(
                "{ALBUM_ROW_SQL} WHERE instr(lower(al.title), ?) > 0 ORDER BY al.title LIMIT 50"
            ))
            .bind(&term)
            .fetch_all(db)
            .await
            .or_fail()?,
        );
        tracks = track_rows(
            &st,
            sqlx::query_as(&format!(
                "{TRACK_ROW_SQL} WHERE instr(lower(t.title), ?1) > 0 OR instr(lower(ar.name), ?1) > 0 \
                 OR instr(lower(al.title), ?1) > 0 ORDER BY ar.name, al.title, t.disc_no, t.track_no, t.title LIMIT 200"
            ))
            .bind(&term)
            .fetch_all(db)
            .await
            .or_fail()?,
        );
    }
    let total_artists: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM artists")
        .fetch_one(db)
        .await
        .or_fail()?;
    Ok(render(&LibraryPage {
        c: Ctx::new(&st, &a, "library", &q.flash),
        q: q.q.trim().to_string(),
        artists,
        albums,
        tracks,
        page,
        has_more,
        total_artists,
        missing,
        online: super::meta::online(&st).await,
    }))
}

#[derive(Template)]
#[template(path = "admin/artist.html")]
struct ArtistPage {
    c: Ctx,
    name: String,
    albums: Vec<AlbumRow>,
}

pub(crate) async fn artist(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    Query(f): Query<FlashQ>,
) -> PageResult {
    let name: String = sqlx::query_scalar("SELECT name FROM artists WHERE id = ?")
        .bind(id)
        .fetch_optional(&st.db)
        .await
        .or_fail()?
        .ok_or_else(|| StatusCode::NOT_FOUND.into_response())?;
    // Own albums plus albums the artist appears on.
    let albums = album_rows(
        sqlx::query_as(&format!(
            "{ALBUM_ROW_SQL} WHERE al.artist_id = ?1 OR EXISTS (SELECT 1 FROM tracks t WHERE t.album_id = al.id AND t.artist_id = ?1) \
             ORDER BY al.year, al.title"
        ))
        .bind(id)
        .fetch_all(&st.db)
        .await
        .or_fail()?,
    );
    Ok(render(&ArtistPage {
        c: Ctx::new(&st, &a, "library", &f),
        name,
        albums,
    }))
}

#[derive(Template)]
#[template(path = "admin/album.html")]
struct AlbumPage {
    c: Ctx,
    album: AlbumRow,
    artist_id: Id,
    tracks: Vec<TrackRow>,
    online: bool,
}

pub(crate) async fn album(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    Query(f): Query<FlashQ>,
) -> PageResult {
    let row: Option<AlbumTuple> = sqlx::query_as(&format!("{ALBUM_ROW_SQL} WHERE al.id = ?"))
        .bind(id)
        .fetch_optional(&st.db)
        .await
        .or_fail()?;
    let album = album_rows(row.into_iter().collect())
        .pop()
        .ok_or_else(|| StatusCode::NOT_FOUND.into_response())?;
    let artist_id: Id = sqlx::query_scalar("SELECT artist_id FROM albums WHERE id = ?")
        .bind(id)
        .fetch_one(&st.db)
        .await
        .or_fail()?;
    let tracks = track_rows(
        &st,
        sqlx::query_as(&format!(
            "{TRACK_ROW_SQL} WHERE t.album_id = ? ORDER BY t.disc_no, t.track_no, t.title"
        ))
        .bind(id)
        .fetch_all(&st.db)
        .await
        .or_fail()?,
    );
    Ok(render(&AlbumPage {
        c: Ctx::new(&st, &a, "library", &f),
        album,
        artist_id,
        tracks,
        online: super::meta::online(&st).await,
    }))
}

// ---------- tag editing ----------

#[derive(Template)]
#[template(path = "admin/track.html")]
struct TrackPage {
    c: Ctx,
    id: Id,
    title: String,
    artist: String,
    album: String,
    album_id: Id,
    track_no: String,
    year: String,
    genre: String,
    path: String,
    info: String,
    added: String,
    writable: bool,
    overridden: bool,
    cover: Option<String>,
    online: bool,
}

/// True when the file can be opened for writing (false on read-only mounts / permissions).
pub(crate) fn is_writable(p: &FsPath) -> bool {
    use std::os::unix::ffi::OsStrExt;
    let Ok(c) = std::ffi::CString::new(p.as_os_str().as_bytes()) else {
        return false;
    };
    // SAFETY: valid NUL-terminated path.
    unsafe { libc::access(c.as_ptr(), libc::W_OK) == 0 }
}

type TrackDetail = (
    String,
    String,
    String,
    Id,
    Option<i64>,
    Option<i64>,
    Option<String>,
    String,
    Option<String>,
    i64,
    Option<i64>,
    Option<i64>,
    i64,
    i64,
    Option<String>,
);

pub(crate) async fn track(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    Query(f): Query<FlashQ>,
) -> PageResult {
    let row: Option<TrackDetail> = sqlx::query_as(
        "SELECT t.title, ar.name, al.title, al.id, t.track_no, t.year, t.genre, t.path, t.format, t.duration_ms, \
         t.bitrate, t.sample_rate, t.size, t.added_at, COALESCE(t.cover_id, al.cover_id) \
         FROM tracks t JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id WHERE t.id = ?",
    )
    .bind(id)
    .fetch_optional(&st.db)
    .await
    .or_fail()?;
    let (
        title,
        artist,
        album,
        album_id,
        no,
        year,
        genre,
        path,
        format,
        dur,
        bitrate,
        rate,
        size,
        added,
        cover,
    ) = row.ok_or_else(|| StatusCode::NOT_FOUND.into_response())?;
    let overridden: bool =
        sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM tag_overrides WHERE track_id = ?)")
            .bind(id)
            .fetch_one(&st.db)
            .await
            .or_fail()?;
    let mut info = vec![
        format.unwrap_or_default().to_uppercase(),
        fmt_dur(dur),
        fmt_bytes(size),
    ];
    if let Some(b) = bitrate {
        info.push(format!("{b} kbps"));
    }
    if let Some(r) = rate {
        info.push(format!("{:.1} kHz", r as f64 / 1000.0));
    }
    let p = PathBuf::from(&path);
    let writable = tokio::task::spawn_blocking(move || is_writable(&p))
        .await
        .unwrap_or(false);
    Ok(render(&TrackPage {
        c: Ctx::new(&st, &a, "library", &f),
        id,
        title,
        artist,
        album,
        album_id,
        track_no: no.map(|v| v.to_string()).unwrap_or_default(),
        year: year.map(|v| v.to_string()).unwrap_or_default(),
        genre: genre.unwrap_or_default(),
        path,
        info: info.join(" · "),
        added: fmt_time(Some(added)),
        writable,
        overridden,
        cover,
        online: super::meta::online(&st).await,
    }))
}

#[derive(Deserialize)]
pub(crate) struct TagForm {
    pub title: String,
    pub artist: String,
    pub album: String,
    #[serde(default)]
    pub track_no: String,
    #[serde(default)]
    pub year: String,
    #[serde(default)]
    pub genre: String,
}

#[derive(Clone)]
pub(crate) struct Tags {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub track_no: Option<u32>,
    pub year: Option<u32>,
    pub genre: Option<String>,
}

fn parse_num(s: &str, max: u32) -> Result<Option<u32>, ()> {
    let s = s.trim();
    if s.is_empty() {
        return Ok(None);
    }
    s.parse::<u32>()
        .ok()
        .filter(|v| *v <= max)
        .map(Some)
        .ok_or(())
}

impl TagForm {
    pub fn validate(&self) -> Result<Tags, &'static str> {
        let text = |s: &str| {
            let s = s.trim();
            (!s.is_empty() && s.chars().count() <= 300 && !s.chars().any(char::is_control))
                .then(|| s.to_string())
        };
        let genre = self.genre.trim();
        Ok(Tags {
            title: text(&self.title).ok_or("Title is required (max 300 characters).")?,
            artist: text(&self.artist).ok_or("Artist is required (max 300 characters).")?,
            album: text(&self.album).ok_or("Album is required (max 300 characters).")?,
            track_no: parse_num(&self.track_no, 9999)
                .map_err(|_| "Track number must be 0-9999.")?,
            year: parse_num(&self.year, 9999).map_err(|_| "Year must be 0-9999.")?,
            genre: match genre {
                "" => None,
                g if g.chars().count() <= 100 && !g.chars().any(char::is_control) => {
                    Some(g.to_string())
                }
                _ => return Err("Genre is too long."),
            },
        })
    }
}

/// Writes the tags (and, if given, a front cover image) into the audio file's primary tag
/// with lofty, atomically.
pub(crate) fn write_file_tags(path: &FsPath, t: &Tags, cover: Option<&[u8]>) -> anyhow::Result<()> {
    use lofty::config::WriteOptions;
    use lofty::picture::{MimeType, Picture, PictureType};
    use lofty::prelude::*;
    use lofty::tag::Tag;
    let mut f = lofty::read_from_path(path)?;
    if f.primary_tag().is_none() {
        let tt = f.primary_tag_type();
        f.insert_tag(Tag::new(tt));
    }
    let tag = f
        .primary_tag_mut()
        .ok_or_else(|| anyhow::anyhow!("no tag"))?;
    tag.set_title(t.title.clone());
    tag.set_artist(t.artist.clone());
    tag.set_album(t.album.clone());
    match t.track_no {
        Some(n) => tag.set_track(n),
        None => tag.remove_track(),
    }
    match t.year {
        Some(y) => tag.set_year(y),
        None => tag.remove_year(),
    }
    match &t.genre {
        Some(g) => tag.set_genre(g.clone()),
        None => tag.remove_genre(),
    }
    if let Some(img) = cover {
        let mime = match image::guess_format(img) {
            Ok(image::ImageFormat::Png) => MimeType::Png,
            Ok(image::ImageFormat::Jpeg) => MimeType::Jpeg,
            _ => anyhow::bail!("cover is not a JPEG or PNG image"),
        };
        tag.remove_picture_type(PictureType::CoverFront);
        tag.push_picture(Picture::new_unchecked(
            PictureType::CoverFront,
            Some(mime),
            None,
            img.to_vec(),
        ));
    }
    // Write into a copy and swap it in atomically: lofty truncates and rewrites in place, so a
    // failed write (disk full, I/O error, crash) would otherwise cut the audio off.
    let name = path
        .file_name()
        .ok_or_else(|| anyhow::anyhow!("no file name"))?
        .to_string_lossy();
    let tmp = path.with_file_name(format!(
        ".{name}.{}.mesic-tmp",
        crate::auth::random_token(6)
    ));
    let res = (|| -> anyhow::Result<()> {
        std::fs::copy(path, &tmp)?;
        tag.save_to_path(&tmp, WriteOptions::default())?;
        std::fs::File::open(&tmp)?.sync_all()?;
        std::fs::rename(&tmp, path)?;
        Ok(())
    })();
    if res.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    res
}

/// Unicode format characters (general category Cf: bidi controls, zero-width characters,
/// invisible operators...), which can make a displayed file name lie about the real one.
pub(crate) fn is_format_char(c: char) -> bool {
    matches!(c as u32,
        0x00AD | 0x0600..=0x0605 | 0x061C | 0x06DD | 0x070F | 0x0890..=0x0891 | 0x08E2
        | 0x180E | 0x200B..=0x200F | 0x202A..=0x202E | 0x2060..=0x2064 | 0x2066..=0x206F
        | 0xFEFF | 0xFFF9..=0xFFFB | 0x110BD | 0x110CD | 0x13430..=0x1343F
        | 0x1BCA0..=0x1BCA3 | 0x1D173..=0x1D17A | 0xE0001 | 0xE0020..=0xE007F)
}

/// Removes leftovers of uploads interrupted by a crash or restart (call at startup).
pub fn clean_upload_tmp(data_dir: &FsPath) {
    let dir = data_dir.join("upload-tmp");
    if let Ok(entries) = std::fs::read_dir(&dir) {
        for e in entries.flatten() {
            if e.file_type().is_ok_and(|t| t.is_file()) {
                let _ = std::fs::remove_file(e.path());
            }
        }
    }
}

/// Applies tags to the DB row (artist/album rows created as needed, orphans removed).
/// `file` = new (mtime, size) after the file was rewritten, so the scanner doesn't redo it.
pub(crate) async fn apply_db_tags(
    st: &AppState,
    id: Id,
    t: &Tags,
    file: Option<(i64, i64)>,
) -> anyhow::Result<()> {
    let album_artist: Option<String> =
        sqlx::query_scalar("SELECT album_artist FROM tracks WHERE id = ?")
            .bind(id)
            .fetch_one(&st.db)
            .await?;
    let artist_id = scanner::artist_id_for(st, &t.artist).await?;
    let album_artist_id = match album_artist.as_deref().filter(|s| !s.trim().is_empty()) {
        Some(a) => scanner::artist_id_for(st, a).await?,
        None => artist_id,
    };
    let mut tx = st.db.begin().await?;
    sqlx::query("INSERT OR IGNORE INTO albums(artist_id, title, year, genre, added_at) VALUES (?, ?, ?, ?, ?)")
        .bind(album_artist_id)
        .bind(&t.album)
        .bind(t.year)
        .bind(&t.genre)
        .bind(now())
        .execute(&mut *tx)
        .await?;
    let album_id: Id =
        sqlx::query_scalar("SELECT id FROM albums WHERE artist_id = ? AND title = ?")
            .bind(album_artist_id)
            .bind(&t.album)
            .fetch_one(&mut *tx)
            .await?;
    // Carry the cover over to a newly created album.
    sqlx::query("UPDATE albums SET cover_id = COALESCE(cover_id, (SELECT cover_id FROM tracks WHERE id = ?)), \
                 year = COALESCE(year, ?), genre = COALESCE(genre, ?) WHERE id = ?")
        .bind(id)
        .bind(t.year)
        .bind(&t.genre)
        .bind(album_id)
        .execute(&mut *tx)
        .await?;
    sqlx::query(
        "UPDATE tracks SET title = ?, artist_id = ?, album_id = ?, track_no = ?, year = ?, genre = ?, updated_at = ?, \
         mtime = COALESCE(?, mtime), size = COALESCE(?, size) WHERE id = ?",
    )
    .bind(&t.title)
    .bind(artist_id)
    .bind(album_id)
    .bind(t.track_no)
    .bind(t.year)
    .bind(&t.genre)
    .bind(now())
    .bind(file.map(|f| f.0))
    .bind(file.map(|f| f.1))
    .bind(id)
    .execute(&mut *tx)
    .await?;
    sqlx::query(
        "DELETE FROM albums WHERE NOT EXISTS (SELECT 1 FROM tracks WHERE album_id = albums.id)",
    )
    .execute(&mut *tx)
    .await?;
    sqlx::query(
        "DELETE FROM artists WHERE NOT EXISTS (SELECT 1 FROM tracks WHERE artist_id = artists.id) \
         AND NOT EXISTS (SELECT 1 FROM albums WHERE artist_id = artists.id)",
    )
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(())
}

pub(crate) async fn save_track(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    Form(f): Form<TagForm>,
) -> PageResult {
    let back = format!("/admin/library/track/{id}");
    let tags = match f.validate() {
        Ok(t) => t,
        Err(m) => return Ok(flash(&st, &back, &format!("!{m}"))),
    };
    let msg = match store_tags(&st, id, &tags, None).await {
        Ok(Some(m)) => m,
        Ok(None) => return Err(StatusCode::NOT_FOUND.into_response()),
        Err(e) => return Err(super::fail(e)),
    };
    tracing::info!("tags of track {id} edited by {}", a.0.username);
    Ok(flash(&st, &back, &msg))
}

/// Saves tags (and optionally a front cover) for a track: into the file when it is writable
/// (atomic rewrite), else into `tag_overrides` (and the cover as the album cover in the
/// database). Updates the library rows. Returns a user message, `None` if the track is unknown.
pub(crate) async fn store_tags(
    st: &AppState,
    id: Id,
    tags: &Tags,
    cover: Option<Vec<u8>>,
) -> anyhow::Result<Option<String>> {
    let Some(path) = sqlx::query_scalar::<_, String>("SELECT path FROM tracks WHERE id = ?")
        .bind(id)
        .fetch_optional(&st.db)
        .await?
    else {
        return Ok(None);
    };
    let p = PathBuf::from(&path);
    let (t2, c2) = (tags.clone(), cover.clone());
    let written = tokio::task::spawn_blocking(move || -> Result<(i64, i64), String> {
        if !is_writable(&p) {
            return Err("file is read-only".into());
        }
        write_file_tags(&p, &t2, c2.as_deref()).map_err(|e| e.to_string())?;
        let m = std::fs::metadata(&p).map_err(|e| e.to_string())?;
        let mtime = m
            .modified()
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        Ok((mtime, m.len() as i64))
    })
    .await?;
    apply_db_tags(st, id, tags, written.as_ref().ok().copied()).await?;
    let mut msg = match &written {
        Ok(_) => {
            sqlx::query("DELETE FROM tag_overrides WHERE track_id = ?")
                .bind(id)
                .execute(&st.db)
                .await?;
            "Tags saved to the file and the library.".to_string()
        }
        Err(why) => {
            sqlx::query(
                "INSERT INTO tag_overrides(track_id, title, artist, album, track_no, year, genre, updated_at) \
                 VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT(track_id) DO UPDATE SET title = excluded.title, \
                 artist = excluded.artist, album = excluded.album, track_no = excluded.track_no, year = excluded.year, \
                 genre = excluded.genre, updated_at = excluded.updated_at",
            )
            .bind(id)
            .bind(&tags.title)
            .bind(&tags.artist)
            .bind(&tags.album)
            .bind(tags.track_no)
            .bind(tags.year)
            .bind(&tags.genre)
            .bind(now())
            .execute(&st.db)
            .await?;
            format!("Saved in the library database only ({why}); the file itself was not changed.")
        }
    };
    if let Some(img) = cover {
        // Embedded in the file (writable) or kept as the album cover in the database.
        let dir = st.config.covers_dir();
        let cover_id = tokio::task::spawn_blocking(move || {
            std::fs::create_dir_all(&dir)?;
            scanner::save_cover(&dir, &img)
        })
        .await??;
        sqlx::query("UPDATE tracks SET cover_id = ? WHERE id = ?")
            .bind(&cover_id)
            .bind(id)
            .execute(&st.db)
            .await?;
        sqlx::query(
            "UPDATE albums SET cover_id = ? WHERE id = (SELECT album_id FROM tracks WHERE id = ?)",
        )
        .bind(&cover_id)
        .bind(id)
        .execute(&st.db)
        .await?;
        if written.is_err() {
            msg.push_str(" The cover was saved as the album cover in the library.");
        }
    }
    Ok(Some(msg))
}

// ---------- upload ----------

#[derive(Template)]
#[template(path = "admin/upload.html")]
struct UploadPage {
    c: Ctx,
    exts: String,
    exts_csv: String,
    accept: String,
    max_mb: u64,
    max_bytes: u64,
}

pub(crate) async fn upload_page(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> Response {
    render(&UploadPage {
        c: Ctx::new(&st, &a, "upload", &f),
        exts: UPLOAD_EXT.join(", "),
        exts_csv: UPLOAD_EXT.join(","),
        max_bytes: MAX_UPLOAD,
        accept: UPLOAD_EXT
            .iter()
            .map(|e| format!(".{e}"))
            .collect::<Vec<_>>()
            .join(","),
        max_mb: MAX_UPLOAD / 1024 / 1024,
    })
}

#[derive(Deserialize)]
pub(crate) struct UploadQ {
    name: String,
}

fn bad(code: StatusCode, msg: &str) -> Response {
    (code, Json(serde_json::json!({ "error": msg }))).into_response()
}

/// Validates a client file name: a single plain path segment with an allowed audio extension.
/// Anything that looks like a path (separators, `..`, leading dot, control chars) is rejected.
pub(crate) fn check_upload_name(name: &str) -> Result<(String, String), &'static str> {
    let clean = check_name(name)?;
    let ext = clean
        .rsplit_once('.')
        .map(|(_, e)| e.to_ascii_lowercase())
        .filter(|e| UPLOAD_EXT.contains(&e.as_str()))
        .ok_or("not an allowed audio file type")?;
    Ok((clean, ext))
}

/// Validates a file or folder name (no extension rule): a single plain path segment without
/// separators, leading dot, control or format characters; Windows-hostile characters become `_`.
pub(crate) fn check_name(name: &str) -> Result<String, &'static str> {
    let n = name.trim();
    if n.is_empty() || n.len() > 200 {
        return Err("bad file name length");
    }
    if n.contains(['/', '\\'])
        || n.starts_with('.')
        || n.chars().any(|c| c.is_control() || is_format_char(c))
    {
        return Err("invalid file name");
    }
    let clean: String = n
        .chars()
        .map(|c| {
            if matches!(c, ':' | '*' | '?' | '"' | '<' | '>' | '|') {
                '_'
            } else {
                c
            }
        })
        .collect();
    Ok(clean)
}

/// Folder name from a tag value: no separators/specials/format characters, no leading/trailing
/// dots or spaces, at most 200 bytes (file systems limit names to 255 bytes, not characters).
pub(crate) fn dir_segment(s: Option<String>, fallback: &str) -> String {
    const MAX_BYTES: usize = 200;
    let mut s: String = s
        .unwrap_or_default()
        .chars()
        .filter(|c| !is_format_char(*c))
        .map(|c| {
            if c.is_control() || matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|') {
                '_'
            } else {
                c
            }
        })
        .collect();
    if s.len() > MAX_BYTES {
        let mut cut = MAX_BYTES;
        while !s.is_char_boundary(cut) {
            cut -= 1;
        }
        s.truncate(cut);
    }
    let s = s.trim_matches(|c: char| c == '.' || c.is_whitespace());
    if s.is_empty() {
        fallback.into()
    } else {
        s.into()
    }
}

/// Moves a fully received upload to uploads/<artist>/<album>/<name> (unique name), returns the final path.
fn place_upload(tmp: &FsPath, uploads: &FsPath, name: &str) -> Result<PathBuf, String> {
    use lofty::prelude::*;
    let tagged = lofty::read_from_path(tmp).map_err(|_| "not a readable audio file".to_string())?;
    let tag = tagged.primary_tag().or_else(|| tagged.first_tag());
    let artist = dir_segment(
        tag.and_then(|t| t.artist().map(|s| s.into_owned())),
        "Unknown Artist",
    );
    let album = dir_segment(
        tag.and_then(|t| t.album().map(|s| s.into_owned())),
        "Unknown Album",
    );
    let dir = uploads.join(artist).join(album);
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    // Defence in depth: the target must resolve inside the uploads dir.
    let real_dir = dir.canonicalize().map_err(|e| e.to_string())?;
    let real_root = uploads.canonicalize().map_err(|e| e.to_string())?;
    if !real_dir.starts_with(&real_root) {
        return Err("invalid target folder".into());
    }
    let (stem, ext) = name.rsplit_once('.').unwrap_or((name, ""));
    for i in 0..1000 {
        let file = if i == 0 {
            name.to_string()
        } else {
            format!("{stem} ({i}).{ext}")
        };
        let dest = real_dir.join(file);
        // hard_link fails if dest exists: no overwrite races.
        match std::fs::hard_link(tmp, &dest) {
            Ok(()) => {
                let _ = std::fs::remove_file(tmp);
                return Ok(dest);
            }
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(_) => {
                if dest.exists() {
                    continue;
                }
                std::fs::rename(tmp, &dest).map_err(|e| e.to_string())?;
                return Ok(dest);
            }
        }
    }
    Err("too many files with this name".into())
}

/// `POST /admin/upload?name=<file name>` with the raw file as body. Streams to a temp file
/// (size-capped), checks it's readable audio, moves it under DATA_DIR/uploads and triggers a scan.
pub(crate) async fn upload(
    State(st): State<AppState>,
    a: Admin,
    Query(q): Query<UploadQ>,
    headers: HeaderMap,
    body: Body,
) -> Response {
    let (name, ext) = match check_upload_name(&q.name) {
        Ok(v) => v,
        Err(m) => return bad(StatusCode::BAD_REQUEST, m),
    };
    let too_big = headers
        .get(header::CONTENT_LENGTH)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.parse::<u64>().ok())
        .is_some_and(|n| n > MAX_UPLOAD);
    if too_big {
        return bad(
            StatusCode::PAYLOAD_TOO_LARGE,
            "file is larger than the upload limit",
        );
    }
    let tmp_dir = st.config.data_dir.join("upload-tmp");
    if let Err(e) = tokio::fs::create_dir_all(&tmp_dir).await {
        return super::fail(e);
    }
    let tmp = tmp_dir.join(format!("{}.{ext}", crate::auth::random_token(12)));

    // Blocking writer fed through a small channel (bounded memory, backpressure).
    let (tx, mut rx) = tokio::sync::mpsc::channel::<Bytes>(8);
    let tmp_w = tmp.clone();
    let writer = tokio::task::spawn_blocking(move || -> std::io::Result<()> {
        let mut f =
            std::io::BufWriter::with_capacity(256 * 1024, std::fs::File::create_new(&tmp_w)?);
        while let Some(b) = rx.blocking_recv() {
            f.write_all(&b)?;
        }
        f.into_inner().map_err(|e| e.into_error())?.sync_all()
    });
    let mut stream = body.into_data_stream();
    let mut total: u64 = 0;
    let mut err: Option<Response> = None;
    while let Some(chunk) = stream.next().await {
        match chunk {
            Ok(b) => {
                total += b.len() as u64;
                if total > MAX_UPLOAD {
                    err = Some(bad(
                        StatusCode::PAYLOAD_TOO_LARGE,
                        "file is larger than the upload limit",
                    ));
                    break;
                }
                if tx.send(b).await.is_err() {
                    break; // writer failed; its error is reported below
                }
            }
            Err(_) => {
                err = Some(bad(StatusCode::BAD_REQUEST, "upload interrupted"));
                break;
            }
        }
    }
    drop(tx);
    let wres = writer.await;
    if err.is_none() {
        match wres {
            Ok(Ok(())) if total > 0 => {}
            Ok(Ok(())) => err = Some(bad(StatusCode::BAD_REQUEST, "empty file")),
            Ok(Err(e)) => err = Some(super::fail(e)),
            Err(e) => err = Some(super::fail(e)),
        }
    }
    if let Some(r) = err {
        let _ = tokio::fs::remove_file(&tmp).await;
        return r;
    }
    let uploads = st.config.uploads_dir();
    let (t2, n2) = (tmp.clone(), name.clone());
    let placed = tokio::task::spawn_blocking(move || place_upload(&t2, &uploads, &n2)).await;
    match placed {
        Ok(Ok(dest)) => {
            let rel = dest
                .strip_prefix(st.config.uploads_dir().canonicalize().unwrap_or_default())
                .map(|p| p.to_string_lossy().into_owned())
                .unwrap_or_else(|_| name.clone());
            tracing::info!(
                "upload by {}: {rel} ({})",
                a.0.username,
                fmt_bytes(total as i64)
            );
            scanner::trigger_scan(&st).await;
            (
                StatusCode::CREATED,
                Json(serde_json::json!({ "path": rel, "size": total })),
            )
                .into_response()
        }
        Ok(Err(m)) => {
            let _ = tokio::fs::remove_file(&tmp).await;
            bad(StatusCode::UNPROCESSABLE_ENTITY, &m)
        }
        Err(e) => {
            let _ = tokio::fs::remove_file(&tmp).await;
            super::fail(e)
        }
    }
}
