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
/// Albums per page in the cover grid / list.
const ALBUM_PAGE: i64 = 120;

pub(crate) struct ArtistRow {
    pub id: Id,
    pub name: String,
    pub albums: i64,
    pub tracks: i64,
    /// The artist's picture, else the cover of one of their albums.
    pub cover: Option<String>,
}

pub(crate) struct AlbumRow {
    pub id: Id,
    pub title: String,
    pub artist: String,
    pub artist_id: Id,
    pub year: String,
    pub tracks: i64,
    pub cover: Option<String>,
    pub genre: String,
    pub added: String,
}

pub(crate) struct TrackRow {
    pub id: Id,
    pub no: String,
    pub title: String,
    pub artist: String,
    pub artist_id: Id,
    pub album: String,
    pub album_id: Id,
    pub duration: String,
    pub format: String,
    pub uploaded: bool,
    pub cover: Option<String>,
    /// Missing fields (only filled in the "Missing metadata" view).
    pub missing: Vec<&'static str>,
}

const TRACK_ROW_SQL: &str =
    "SELECT t.id, t.disc_no, t.track_no, t.title, ar.name, ar.id, al.title, al.id, t.duration_ms, \
    COALESCE(t.format, ''), t.path, COALESCE(t.cover_id, al.cover_id) \
    FROM tracks t JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id";

type TrackTuple = (
    Id,
    Option<i64>,
    Option<i64>,
    String,
    String,
    Id,
    String,
    Id,
    i64,
    String,
    String,
    Option<String>,
);

fn track_rows(st: &AppState, rows: Vec<TrackTuple>) -> Vec<TrackRow> {
    let uploads = st.config.uploads_dir();
    rows.into_iter()
        .map(
            |(
                id,
                disc,
                no,
                title,
                artist,
                artist_id,
                album,
                album_id,
                dur,
                format,
                path,
                cover,
            )| {
                TrackRow {
                    id,
                    no: match (disc, no) {
                        (Some(d), Some(n)) if d > 1 => format!("{d}-{n}"),
                        (_, Some(n)) => n.to_string(),
                        _ => String::new(),
                    },
                    title,
                    artist,
                    artist_id,
                    album,
                    album_id,
                    duration: fmt_dur(dur),
                    format: format.to_uppercase(),
                    uploaded: FsPath::new(&path).starts_with(&uploads),
                    cover,
                    missing: Vec::new(),
                }
            },
        )
        .collect()
}

type AlbumTuple = (
    Id,
    String,
    String,
    Id,
    Option<i64>,
    i64,
    Option<String>,
    String,
    i64,
);

fn album_rows(rows: Vec<AlbumTuple>) -> Vec<AlbumRow> {
    rows.into_iter()
        .map(
            |(id, title, artist, artist_id, year, tracks, cover, genre, added)| AlbumRow {
                id,
                title,
                artist,
                artist_id,
                year: year.map(|y| y.to_string()).unwrap_or_default(),
                tracks,
                cover,
                genre,
                added: fmt_time(Some(added)),
            },
        )
        .collect()
}

const ALBUM_ROW_SQL: &str = "SELECT al.id, al.title, ar.name, ar.id, al.year, \
    (SELECT COUNT(*) FROM tracks t WHERE t.album_id = al.id), al.cover_id, COALESCE(al.genre, ''), al.added_at \
    FROM albums al JOIN artists ar ON ar.id = al.artist_id";

const ARTIST_ROW_SQL: &str = "SELECT ar.id, ar.name, \
    (SELECT COUNT(*) FROM albums al WHERE al.artist_id = ar.id) AS n_albums, \
    (SELECT COUNT(*) FROM tracks t WHERE t.artist_id = ar.id) AS n_tracks, \
    COALESCE(ar.cover_id, (SELECT al.cover_id FROM albums al WHERE al.artist_id = ar.id AND al.cover_id IS NOT NULL \
    ORDER BY al.year DESC LIMIT 1)) FROM artists ar";

impl ArtistRow {
    /// First letter, for the placeholder picture.
    pub fn initial(&self) -> String {
        self.name
            .chars()
            .find(|c| c.is_alphanumeric())
            .map_or_else(|| "?".into(), |c| c.to_uppercase().collect())
    }
}

fn artist_rows(rows: Vec<(Id, String, i64, i64, Option<String>)>) -> Vec<ArtistRow> {
    rows.into_iter()
        .map(|(id, name, albums, tracks, cover)| ArtistRow {
            id,
            name,
            albums,
            tracks,
            cover,
        })
        .collect()
}

/// A link in a list of choices (tabs, sort orders, filters).
pub(crate) struct Opt {
    /// Value of the choice in a form ("" = none).
    pub key: String,
    pub label: String,
    pub href: String,
    pub on: bool,
    pub count: Option<i64>,
}

pub(crate) struct PageLink {
    pub label: String,
    pub href: String,
    pub on: bool,
    pub gap: bool,
}

#[derive(Default)]
pub(crate) struct Pager {
    /// "1–200 of 412"
    pub info: String,
    pub prev: Option<String>,
    pub next: Option<String>,
    pub pages: Vec<PageLink>,
}

impl Pager {
    /// `page` is 0-based; `href(n)` links page n.
    fn new(page: i64, per: i64, total: i64, href: impl Fn(i64) -> String) -> Pager {
        let last = ((total + per - 1) / per).max(1) - 1;
        let from = (page * per + 1).min(total);
        let to = ((page + 1) * per).min(total);
        let mut pages = Vec::new();
        if last > 0 {
            let mut prev_shown = -1;
            for n in 0..=last {
                if n == 0 || n == last || (n - page).abs() <= 2 {
                    if prev_shown >= 0 && n - prev_shown > 1 {
                        pages.push(PageLink {
                            label: "…".into(),
                            href: String::new(),
                            on: false,
                            gap: true,
                        });
                    }
                    pages.push(PageLink {
                        label: (n + 1).to_string(),
                        href: href(n),
                        on: n == page,
                        gap: false,
                    });
                    prev_shown = n;
                }
            }
        }
        Pager {
            info: if total == 0 {
                String::new()
            } else {
                format!("{from}–{to} of {total}")
            },
            prev: (page > 0).then(|| href(page - 1)),
            next: (page < last).then(|| href(page + 1)),
            pages,
        }
    }
}

/// `page` (0-based) clamped to the last page that has rows, so an out-of-range page number
/// shows the last page instead of an empty table.
fn last_page(page: i64, per: i64, total: i64) -> i64 {
    page.min(((total + per - 1) / per - 1).max(0))
}

pub(crate) struct LibStats {
    pub artists: i64,
    pub albums: i64,
    pub tracks: i64,
    pub playtime: String,
    pub size: String,
    pub missing: i64,
}

#[derive(Template)]
#[template(path = "admin/library.html")]
struct LibraryPage {
    c: Ctx,
    q: String,
    /// artists | albums | tracks | missing
    view: &'static str,
    grid: bool,
    tabs: Vec<Opt>,
    sorts: Vec<Opt>,
    formats: Vec<Opt>,
    layouts: Vec<Opt>,
    kinds: Vec<Opt>,
    stats: LibStats,
    artists: Vec<ArtistRow>,
    albums: Vec<AlbumRow>,
    tracks: Vec<TrackRow>,
    pager: Pager,
    online: bool,
}

/// Tracks with placeholder artist/album, no year, no genre or no cover.
const MISSING_SQL: &str =
    "(ar.name = 'Unknown Artist' OR al.title = 'Unknown Album' OR t.year IS NULL \
    OR COALESCE(t.genre, '') = '' OR COALESCE(t.cover_id, al.cover_id) IS NULL)";

/// Filters of the "Missing metadata" view: (key, label, condition).
const MISSING_KINDS: [(&str, &str, &str); 6] = [
    ("1", "Anything", MISSING_SQL),
    ("artist", "Artist", "ar.name = 'Unknown Artist'"),
    ("album", "Album", "al.title = 'Unknown Album'"),
    ("year", "Year", "t.year IS NULL"),
    ("genre", "Genre", "COALESCE(t.genre, '') = ''"),
    (
        "cover",
        "Cover",
        "COALESCE(t.cover_id, al.cover_id) IS NULL",
    ),
];

/// Sort orders per view: (key, label, ORDER BY). The first is the default.
const ARTIST_SORTS: [(&str, &str, &str); 4] = [
    ("name", "Name", "ar.name"),
    ("albums", "Most albums", "n_albums DESC, ar.name"),
    ("tracks", "Most tracks", "n_tracks DESC, ar.name"),
    ("recent", "Recently added", "ar.created_at DESC, ar.id DESC"),
];
const ALBUM_SORTS: [(&str, &str, &str); 4] = [
    ("recent", "Recently added", "al.added_at DESC, al.id DESC"),
    ("title", "Title", "al.title"),
    ("artist", "Artist", "ar.name, al.year, al.title"),
    (
        "year",
        "Newest first",
        "al.year IS NULL, al.year DESC, al.title",
    ),
];
const TRACK_SORTS: [(&str, &str, &str); 5] = [
    ("recent", "Recently added", "t.added_at DESC, t.id DESC"),
    ("title", "Title", "t.title, ar.name"),
    (
        "artist",
        "Artist",
        "ar.name, al.title, t.disc_no, t.track_no, t.title",
    ),
    ("album", "Album", "al.title, t.disc_no, t.track_no, t.title"),
    ("length", "Longest", "t.duration_ms DESC, t.title"),
];

#[derive(Deserialize, Default)]
pub(crate) struct LibQ {
    #[serde(default)]
    q: String,
    /// String: numbers don't deserialize through `flatten` with urlencoded.
    #[serde(default)]
    page: String,
    #[serde(default)]
    missing: String,
    #[serde(default)]
    view: String,
    #[serde(default)]
    sort: String,
    #[serde(default)]
    layout: String,
    #[serde(default)]
    format: String,
    #[serde(flatten)]
    flash: FlashQ,
}

/// The browsing state, for building links.
#[derive(Clone)]
struct LibState {
    view: &'static str,
    sort: &'static str,
    /// Default sort of the view (left out of links).
    default_sort: &'static str,
    list: bool,
    format: String,
    missing: &'static str,
}

impl LibState {
    fn href(&self, page: i64) -> String {
        let mut q: Vec<String> = Vec::new();
        if self.view == "missing" {
            q.push(format!("missing={}", self.missing));
        } else if self.view != "artists" {
            q.push(format!("view={}", self.view));
        }
        if self.sort != self.default_sort {
            q.push(format!("sort={}", self.sort));
        }
        if self.list {
            q.push("layout=list".into());
        }
        if !self.format.is_empty() {
            q.push(format!("format={}", super::enc(&self.format)));
        }
        if page > 0 {
            q.push(format!("page={page}"));
        }
        if q.is_empty() {
            "/admin/library".into()
        } else {
            format!("/admin/library?{}", q.join("&"))
        }
    }
}

fn pick<'a>(opts: &'a [(&'a str, &'a str, &'a str)], key: &str) -> &'a (&'a str, &'a str, &'a str) {
    opts.iter().find(|o| o.0 == key).unwrap_or(&opts[0])
}

pub(crate) async fn index(
    State(st): State<AppState>,
    a: Admin,
    Query(q): Query<LibQ>,
) -> PageResult {
    let term = q.q.trim().to_lowercase();
    let page = q.page.parse::<i64>().unwrap_or(0).clamp(0, 100_000);
    let db = &st.db;

    // Numbers for the header tiles and the tabs.
    let (n_artists, n_albums, n_tracks, ms, bytes): (i64, i64, i64, i64, i64) = sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM artists), (SELECT COUNT(*) FROM albums), COUNT(*), \
         COALESCE(SUM(duration_ms), 0), COALESCE(SUM(size), 0) FROM tracks",
    )
    .fetch_one(db)
    .await
    .or_fail()?;
    let miss: (i64, i64, i64, i64, i64, i64) = sqlx::query_as(&format!(
        "SELECT COUNT(*), COALESCE(SUM(ar.name = 'Unknown Artist'), 0), COALESCE(SUM(al.title = 'Unknown Album'), 0), \
         COALESCE(SUM(t.year IS NULL), 0), COALESCE(SUM(COALESCE(t.genre, '') = ''), 0), \
         COALESCE(SUM(COALESCE(t.cover_id, al.cover_id) IS NULL), 0) \
         FROM tracks t JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id WHERE {MISSING_SQL}"
    ))
    .fetch_one(db)
    .await
    .or_fail()?;
    let miss_counts = [miss.0, miss.1, miss.2, miss.3, miss.4, miss.5];
    let known_formats: Vec<String> = sqlx::query_scalar(
        "SELECT DISTINCT lower(format) FROM tracks WHERE COALESCE(format, '') <> '' ORDER BY 1",
    )
    .fetch_all(db)
    .await
    .or_fail()?;

    let missing = MISSING_KINDS
        .iter()
        .position(|k| k.0 == q.missing)
        .or((!q.missing.is_empty()).then_some(0));
    let view: &'static str = match (missing, q.view.as_str()) {
        (Some(_), _) => "missing",
        (None, "albums") => "albums",
        (None, "tracks") => "tracks",
        _ => "artists",
    };
    let sorts: &'static [(&'static str, &'static str, &'static str)] = match view {
        "albums" => &ALBUM_SORTS,
        "tracks" => &TRACK_SORTS,
        "missing" => &TRACK_SORTS[2..3],
        _ => &ARTIST_SORTS,
    };
    let sort = pick(sorts, &q.sort);
    let format = if view == "tracks" {
        known_formats
            .iter()
            .find(|f| **f == q.format.to_lowercase())
            .cloned()
            .unwrap_or_default()
    } else {
        String::new()
    };
    let state = LibState {
        view,
        sort: sort.0,
        default_sort: sorts[0].0,
        list: view == "albums" && q.layout == "list",
        format,
        missing: MISSING_KINDS[missing.unwrap_or(0)].0,
    };

    let mut artists = Vec::new();
    let mut albums = Vec::new();
    let mut tracks = Vec::new();
    let mut pager = Pager::default();
    if !term.is_empty() {
        // SQLite's lower() only folds ASCII; the trigram full-text index folds Unicode case
        // (É/é, Ö/ö, ...), so terms of 3+ characters also match through it.
        let fts = |cols: &str| {
            (term.chars().count() >= 3)
                .then(|| format!("{{{cols}}} : \"{}\"", term.replace('"', "\"\"")))
        };
        let (fts_artist, fts_album, fts_track) =
            (fts("artist"), fts("album"), fts("title artist album"));
        let or_fts = |on: &Option<String>, sql: &str| {
            if on.is_some() {
                format!(" OR {sql}")
            } else {
                String::new()
            }
        };
        let sql = format!(
            "{ARTIST_ROW_SQL} WHERE instr(lower(ar.name), ?1) > 0{} ORDER BY ar.name LIMIT 50",
            or_fts(
                &fts_artist,
                "ar.id IN (SELECT t.artist_id FROM tracks_fts f JOIN tracks t ON t.id = f.rowid \
                 WHERE tracks_fts MATCH ?2)"
            )
        );
        let mut qa = sqlx::query_as(&sql).bind(&term);
        if let Some(f) = &fts_artist {
            qa = qa.bind(f);
        }
        artists = artist_rows(qa.fetch_all(db).await.or_fail()?);
        let sql = format!(
            "{ALBUM_ROW_SQL} WHERE instr(lower(al.title), ?1) > 0{} ORDER BY al.title LIMIT 50",
            or_fts(
                &fts_album,
                "al.id IN (SELECT t.album_id FROM tracks_fts f JOIN tracks t ON t.id = f.rowid \
                 WHERE tracks_fts MATCH ?2)"
            )
        );
        let mut qb = sqlx::query_as(&sql).bind(&term);
        if let Some(f) = &fts_album {
            qb = qb.bind(f);
        }
        albums = album_rows(qb.fetch_all(db).await.or_fail()?);
        let sql = format!(
            "{TRACK_ROW_SQL} WHERE instr(lower(t.title), ?1) > 0 OR instr(lower(ar.name), ?1) > 0 \
             OR instr(lower(al.title), ?1) > 0{} ORDER BY ar.name, al.title, t.disc_no, t.track_no, t.title LIMIT 200",
            or_fts(
                &fts_track,
                "t.id IN (SELECT rowid FROM tracks_fts WHERE tracks_fts MATCH ?2)"
            )
        );
        let mut qt = sqlx::query_as(&sql).bind(&term);
        if let Some(f) = &fts_track {
            qt = qt.bind(f);
        }
        tracks = track_rows(&st, qt.fetch_all(db).await.or_fail()?);
    } else {
        match view {
            "missing" => {
                let (_, _, cond) = MISSING_KINDS[missing.unwrap_or(0)];
                let total = miss_counts[missing.unwrap_or(0)];
                let page = last_page(page, PAGE, total);
                let rows: Vec<TrackTuple> = sqlx::query_as(&format!(
                    "{TRACK_ROW_SQL} WHERE {cond} ORDER BY ar.name, al.title, t.disc_no, t.track_no, t.title LIMIT ? OFFSET ?"
                ))
                .bind(PAGE)
                .bind(page * PAGE)
                .fetch_all(db)
                .await
                .or_fail()?;
                tracks = track_rows(&st, rows);
                fill_missing(&st, &mut tracks).await.or_fail()?;
                pager = Pager::new(page, PAGE, total, |p| state.href(p));
            }
            "albums" => {
                let page = last_page(page, ALBUM_PAGE, n_albums);
                albums = album_rows(
                    sqlx::query_as(&format!(
                        "{ALBUM_ROW_SQL} ORDER BY {} LIMIT ? OFFSET ?",
                        sort.2
                    ))
                    .bind(ALBUM_PAGE)
                    .bind(page * ALBUM_PAGE)
                    .fetch_all(db)
                    .await
                    .or_fail()?,
                );
                pager = Pager::new(page, ALBUM_PAGE, n_albums, |p| state.href(p));
            }
            "tracks" => {
                let filter = if state.format.is_empty() {
                    "1"
                } else {
                    "lower(COALESCE(t.format, '')) = ?1"
                };
                let total: i64 = if state.format.is_empty() {
                    n_tracks
                } else {
                    sqlx::query_scalar(
                        "SELECT COUNT(*) FROM tracks WHERE lower(COALESCE(format, '')) = ?",
                    )
                    .bind(&state.format)
                    .fetch_one(db)
                    .await
                    .or_fail()?
                };
                let page = last_page(page, PAGE, total);
                tracks = track_rows(
                    &st,
                    sqlx::query_as(&format!(
                        "{TRACK_ROW_SQL} WHERE {filter} ORDER BY {} LIMIT ?2 OFFSET ?3",
                        sort.2
                    ))
                    .bind(&state.format)
                    .bind(PAGE)
                    .bind(page * PAGE)
                    .fetch_all(db)
                    .await
                    .or_fail()?,
                );
                pager = Pager::new(page, PAGE, total, |p| state.href(p));
            }
            _ => {
                let page = last_page(page, PAGE, n_artists);
                artists = artist_rows(
                    sqlx::query_as(&format!(
                        "{ARTIST_ROW_SQL} ORDER BY {} LIMIT ? OFFSET ?",
                        sort.2
                    ))
                    .bind(PAGE)
                    .bind(page * PAGE)
                    .fetch_all(db)
                    .await
                    .or_fail()?,
                );
                pager = Pager::new(page, PAGE, n_artists, |p| state.href(p));
            }
        }
    }

    let with = |f: &dyn Fn(&mut LibState)| {
        let mut s = state.clone();
        f(&mut s);
        s
    };
    let tab = |v: &'static str, label: &'static str, count: i64| {
        let s = with(&|s| {
            s.view = v;
            s.list = state.list && v == "albums";
            s.format = String::new();
            let d = match v {
                "albums" => ALBUM_SORTS[0].0,
                "tracks" => TRACK_SORTS[0].0,
                "missing" => TRACK_SORTS[2].0,
                _ => ARTIST_SORTS[0].0,
            };
            s.sort = d;
            s.default_sort = d;
            s.missing = "1";
        });
        Opt {
            key: v.into(),
            label: label.into(),
            href: s.href(0),
            on: term.is_empty() && view == v,
            count: Some(count),
        }
    };
    let tabs = vec![
        tab("artists", "Artists", n_artists),
        tab("albums", "Albums", n_albums),
        tab("tracks", "Tracks", n_tracks),
        tab("missing", "Missing metadata", miss.0),
    ];
    let sort_opts = sorts
        .iter()
        .map(|(k, label, _)| Opt {
            key: k.to_string(),
            label: label.to_string(),
            href: with(&|s| s.sort = *k).href(0),
            on: *k == state.sort,
            count: None,
        })
        .collect();
    let mut formats = vec![Opt {
        key: String::new(),
        label: "All formats".into(),
        href: with(&|s| s.format = String::new()).href(0),
        on: state.format.is_empty(),
        count: None,
    }];
    for f in &known_formats {
        formats.push(Opt {
            key: f.clone(),
            label: f.to_uppercase(),
            href: with(&|s| s.format = f.clone()).href(0),
            on: state.format == *f,
            count: None,
        });
    }
    let layouts = vec![
        Opt {
            key: "grid".into(),
            label: "Grid".into(),
            href: with(&|s| s.list = false).href(page),
            on: !state.list,
            count: None,
        },
        Opt {
            key: "list".into(),
            label: "List".into(),
            href: with(&|s| s.list = true).href(page),
            on: state.list,
            count: None,
        },
    ];
    let kinds = MISSING_KINDS
        .iter()
        .zip(miss_counts)
        .map(|((k, label, _), n)| Opt {
            key: k.to_string(),
            label: label.to_string(),
            href: with(&|s| s.missing = *k).href(0),
            on: view == "missing" && state.missing == *k,
            count: Some(n),
        })
        .collect();
    Ok(render(&LibraryPage {
        c: Ctx::new(&st, &a, "library", &q.flash),
        q: q.q.trim().to_string(),
        view,
        grid: !state.list,
        tabs,
        sorts: sort_opts,
        formats,
        layouts,
        kinds,
        stats: LibStats {
            artists: n_artists,
            albums: n_albums,
            tracks: n_tracks,
            playtime: fmt_playtime(ms),
            size: fmt_bytes(bytes),
            missing: miss.0,
        },
        artists,
        albums,
        tracks,
        pager,
        online: super::meta::online(&st).await,
    }))
}

/// "3 h 12 min", "45 min", "2 d 4 h".
pub(crate) fn fmt_playtime(ms: i64) -> String {
    let min = ms / 60_000;
    let (d, h, m) = (min / 1440, (min / 60) % 24, min % 60);
    match (d, h) {
        (0, 0) => format!("{m} min"),
        (0, _) => format!("{h} h {m} min"),
        _ => format!("{d} d {h} h"),
    }
}

/// Fills in which fields are missing for each track (one query).
async fn fill_missing(st: &AppState, tracks: &mut [TrackRow]) -> anyhow::Result<()> {
    if tracks.is_empty() {
        return Ok(());
    }
    let ids: Vec<Id> = tracks.iter().map(|t| t.id).collect();
    let flags: Vec<(Id, bool, bool, bool, bool, bool)> = sqlx::query_as(
        "SELECT t.id, ar.name = 'Unknown Artist', al.title = 'Unknown Album', t.year IS NULL, \
         COALESCE(t.genre, '') = '', COALESCE(t.cover_id, al.cover_id) IS NULL \
         FROM tracks t JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id \
         WHERE t.id IN (SELECT value FROM json_each(?))",
    )
    .bind(serde_json::to_string(&ids)?)
    .fetch_all(&st.db)
    .await?;
    for t in tracks.iter_mut() {
        if let Some((_, ar, al, y, g, c)) = flags.iter().find(|f| f.0 == t.id) {
            for (on, name) in [
                (*ar, "artist"),
                (*al, "album"),
                (*y, "year"),
                (*g, "genre"),
                (*c, "cover"),
            ] {
                if on {
                    t.missing.push(name);
                }
            }
        }
    }
    Ok(())
}

#[derive(Template)]
#[template(path = "admin/artist.html")]
struct ArtistPage {
    c: Ctx,
    name: String,
    cover: Option<String>,
    albums: Vec<AlbumRow>,
    tracks: Vec<TrackRow>,
    /// Tracks by the artist (all of them; `tracks` may be cut off).
    n_tracks: i64,
    playtime: String,
    online: bool,
}

/// Most tracks listed on an artist page.
const ARTIST_TRACKS: i64 = 500;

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
             ORDER BY al.year IS NULL, al.year, al.title"
        ))
        .bind(id)
        .fetch_all(&st.db)
        .await
        .or_fail()?,
    );
    let tracks = track_rows(
        &st,
        sqlx::query_as(&format!(
            "{TRACK_ROW_SQL} WHERE t.artist_id = ? ORDER BY al.year IS NULL, al.year, al.title, t.disc_no, t.track_no, t.title LIMIT ?"
        ))
        .bind(id)
        .bind(ARTIST_TRACKS)
        .fetch_all(&st.db)
        .await
        .or_fail()?,
    );
    let (n_tracks, ms): (i64, i64) = sqlx::query_as(
        "SELECT COUNT(*), COALESCE(SUM(duration_ms), 0) FROM tracks WHERE artist_id = ?",
    )
    .bind(id)
    .fetch_one(&st.db)
    .await
    .or_fail()?;
    let artist_cover: Option<String> =
        sqlx::query_scalar("SELECT cover_id FROM artists WHERE id = ?")
            .bind(id)
            .fetch_one(&st.db)
            .await
            .or_fail()?;
    let cover = artist_cover.or_else(|| albums.iter().rev().find_map(|al| al.cover.clone()));
    Ok(render(&ArtistPage {
        c: Ctx::new(&st, &a, "library", &f),
        name,
        cover,
        albums,
        tracks,
        n_tracks,
        playtime: fmt_playtime(ms),
        online: super::meta::online(&st).await,
    }))
}

#[derive(Template)]
#[template(path = "admin/album.html")]
struct AlbumPage {
    c: Ctx,
    album: AlbumRow,
    tracks: Vec<TrackRow>,
    playtime: String,
    size: String,
    formats: String,
    /// The album's folder in the file manager (first track's folder).
    folder: Option<String>,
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
    let (ms, bytes, formats, first): (i64, i64, String, Option<String>) = sqlx::query_as(
        "SELECT COALESCE(SUM(duration_ms), 0), COALESCE(SUM(size), 0), \
         COALESCE(upper(group_concat(DISTINCT format)), ''), MIN(path) FROM tracks WHERE album_id = ?",
    )
    .bind(id)
    .fetch_one(&st.db)
    .await
    .or_fail()?;
    Ok(render(&AlbumPage {
        c: Ctx::new(&st, &a, "library", &f),
        album,
        tracks,
        playtime: fmt_playtime(ms),
        size: fmt_bytes(bytes),
        formats: formats.replace(',', " · "),
        folder: first.and_then(|p| super::files::folder_href(&st.config, &p)),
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
    artist_id: Id,
    album: String,
    album_id: Id,
    track_no: String,
    year: String,
    genre: String,
    path: String,
    file_name: String,
    /// (label, value) facts about the file.
    facts: Vec<(&'static str, String)>,
    added: String,
    writable: bool,
    overridden: bool,
    cover: Option<String>,
    online: bool,
    folder: Option<String>,
    /// Neighbours in the album: (id, title).
    prev: Option<(Id, String)>,
    next: Option<(Id, String)>,
    /// Suggestions for the tag fields.
    genres: Vec<String>,
    artists: Vec<String>,
    albums: Vec<String>,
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
    let (artist_id, channels, disc): (Id, Option<i64>, Option<i64>) =
        sqlx::query_as("SELECT artist_id, channels, disc_no FROM tracks WHERE id = ?")
            .bind(id)
            .fetch_one(&st.db)
            .await
            .or_fail()?;
    let overridden: bool =
        sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM tag_overrides WHERE track_id = ?)")
            .bind(id)
            .fetch_one(&st.db)
            .await
            .or_fail()?;
    let mut facts = vec![
        ("Format", format.unwrap_or_default().to_uppercase()),
        ("Duration", fmt_dur(dur)),
        ("Size", fmt_bytes(size)),
    ];
    if let Some(b) = bitrate {
        facts.push(("Bitrate", format!("{b} kbps")));
    }
    if let Some(r) = rate {
        facts.push(("Sample rate", format!("{:.1} kHz", r as f64 / 1000.0)));
    }
    if let Some(c) = channels {
        facts.push((
            "Channels",
            match c {
                1 => "Mono".to_string(),
                2 => "Stereo".to_string(),
                n => n.to_string(),
            },
        ));
    }
    if let Some(d) = disc {
        facts.push(("Disc", d.to_string()));
    }
    // Neighbours in the album, in album order.
    let near = |cmp: &str, dir: &str| {
        format!(
            "SELECT id, title FROM tracks WHERE album_id = ?1 AND (COALESCE(disc_no, 0), COALESCE(track_no, 0), title, id) {cmp} \
             (SELECT COALESCE(disc_no, 0), COALESCE(track_no, 0), title, id FROM tracks WHERE id = ?2) \
             ORDER BY COALESCE(disc_no, 0) {dir}, COALESCE(track_no, 0) {dir}, title {dir}, id {dir} LIMIT 1"
        )
    };
    let prev: Option<(Id, String)> = sqlx::query_as(&near("<", "DESC"))
        .bind(album_id)
        .bind(id)
        .fetch_optional(&st.db)
        .await
        .or_fail()?;
    let next: Option<(Id, String)> = sqlx::query_as(&near(">", "ASC"))
        .bind(album_id)
        .bind(id)
        .fetch_optional(&st.db)
        .await
        .or_fail()?;
    let genres: Vec<String> = sqlx::query_scalar(
        "SELECT genre FROM tracks WHERE COALESCE(genre, '') <> '' GROUP BY genre ORDER BY COUNT(*) DESC LIMIT 200",
    )
    .fetch_all(&st.db)
    .await
    .or_fail()?;
    let artists: Vec<String> =
        sqlx::query_scalar("SELECT name FROM artists ORDER BY name LIMIT 1000")
            .fetch_all(&st.db)
            .await
            .or_fail()?;
    let albums: Vec<String> = sqlx::query_scalar(
        "SELECT DISTINCT al.title FROM albums al WHERE al.artist_id = ? OR EXISTS \
         (SELECT 1 FROM tracks t WHERE t.album_id = al.id AND t.artist_id = ?) ORDER BY al.title LIMIT 500",
    )
    .bind(artist_id)
    .bind(artist_id)
    .fetch_all(&st.db)
    .await
    .or_fail()?;
    let p = PathBuf::from(&path);
    let file_name = p
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    let writable = tokio::task::spawn_blocking(move || is_writable(&p))
        .await
        .unwrap_or(false);
    Ok(render(&TrackPage {
        c: Ctx::new(&st, &a, "library", &f),
        id,
        title,
        artist,
        artist_id,
        album,
        album_id,
        track_no: no.map(|v| v.to_string()).unwrap_or_default(),
        year: year.map(|v| v.to_string()).unwrap_or_default(),
        genre: genre.unwrap_or_default(),
        folder: super::files::folder_href(&st.config, &path),
        path,
        file_name,
        facts,
        added: fmt_time(Some(added)),
        writable,
        overridden,
        cover,
        online: super::meta::online(&st).await,
        prev,
        next,
        genres,
        artists,
        albums,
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
    exts_list: Vec<String>,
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
        exts_list: UPLOAD_EXT.iter().map(|e| e.to_uppercase()).collect(),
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
