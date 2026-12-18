//! Lyrics: embedded tag -> sidecar .lrc -> LRCLIB (cached in `lyrics_cache`), and an LRC parser.
//!
//! Synced local lyrics win outright. Unsynced local lyrics are upgraded to LRCLIB's synced
//! ones when online lookup is on. The LRCLIB lookup normalises titles/artists and ranks
//! search results; the client's `LrclibClient` (client/lib/core/local/local_library.dart)
//! follows the same rules.
//!
//! `lyrics_cache` rows (one per track):
//! - `sidecar`: text of the sidecar .lrc (kept so search-in-lyrics indexes it), LRCLIB not consulted.
//! - `sidecar-checked`: same, and LRCLIB had nothing synced at `fetched_at` (retried after [`MISS_TTL`]).
//! - `lrclib`: LRCLIB's lyrics, or NULL for "nothing found" (retried after [`MISS_TTL`]).
//! - `matched`: lyrics of an LRCLIB record the user picked from [`find_matches`] (a close, not
//!   exact, name match). Kept for good: only synced lyrics in the file or an .lrc beat them,
//!   and Search again leaves them alone; [`detach_match`] forgets them.
use crate::db::{now, setting_bool};
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use mesic_core::{Id, LyricLine, Lyrics, LyricsMatch};
use serde::Deserialize;
use std::time::Duration;

/// Parses LRC (`[mm:ss.xx]text`, several stamps per line, `[offset:ms]`); text without stamps → unsynced.
pub fn parse_lrc(src: &str, source: &str) -> Lyrics {
    let mut lines = Vec::new();
    let mut plain = Vec::new();
    let mut offset = 0i64;
    for raw in src.lines() {
        let mut rest = raw.trim();
        let mut stamps = Vec::new();
        while let Some(end) = rest.strip_prefix('[').and_then(|r| r.find(']')) {
            let tag = &rest[1..end + 1];
            if let Some(o) = tag.strip_prefix("offset:") {
                offset = o.trim().parse().unwrap_or(0);
            } else if let Some(ms) = parse_stamp(tag) {
                stamps.push(ms);
            }
            rest = rest[end + 2..].trim_start();
        }
        if stamps.is_empty() {
            if !raw.trim_start().starts_with('[') && !raw.trim().is_empty() {
                plain.push(raw.trim().to_string());
            }
        } else {
            for ms in stamps {
                lines.push(LyricLine {
                    time_ms: Some((ms - offset).max(0)),
                    text: rest.to_string(),
                });
            }
        }
    }
    if lines.is_empty() {
        return Lyrics {
            synced: false,
            lines: plain
                .into_iter()
                .map(|text| LyricLine {
                    time_ms: None,
                    text,
                })
                .collect(),
            source: source.into(),
        };
    }
    lines.sort_by_key(|l| l.time_ms);
    Lyrics {
        synced: true,
        lines,
        source: source.into(),
    }
}

/// "mm:ss.xx" / "mm:ss" -> ms
fn parse_stamp(t: &str) -> Option<i64> {
    let (m, s) = t.split_once(':')?;
    let m: i64 = m.trim().parse().ok()?;
    let secs: f64 = s.trim().replace(':', ".").parse().ok()?;
    (secs >= 0.0).then(|| m * 60_000 + (secs * 1000.0).round() as i64)
}

/// A cached "nothing found" is retried after this many seconds (7 days).
pub const MISS_TTL: i64 = 7 * 24 * 3600;
/// Refreshes within this many seconds of the last LRCLIB lookup return the cached answer.
pub const REFRESH_COOLDOWN: i64 = 30;
const SIDECAR_CHECKED: &str = "sidecar-checked";
/// Source of lyrics the user matched to the track by hand.
pub const MATCHED: &str = "matched";

/// Lyrics found next to / inside the file.
enum Local {
    None,
    Embedded(String),
    Sidecar(String),
}

/// A `lyrics_cache` row.
#[derive(Debug, Clone)]
struct Cached {
    lyrics: Option<String>,
    source: String,
    fetched_at: i64,
}

/// What the cache says, given the local lyrics (which are unsynced or absent).
#[derive(Debug)]
enum CacheView {
    /// Use these.
    Hit(Lyrics),
    /// LRCLIB was asked recently and had nothing (better): use the local lyrics / 404.
    FreshMiss,
    /// No (current) information: ask LRCLIB.
    Stale,
}

fn cache_view(local: &Local, cached: Option<&Cached>, now: i64) -> CacheView {
    let Some(c) = cached else {
        return CacheView::Stale;
    };
    if c.source == MATCHED {
        if let Some(l) = &c.lyrics {
            return CacheView::Hit(parse_lrc(l, MATCHED));
        }
    }
    let fresh = |c: &Cached| {
        if now - c.fetched_at < MISS_TTL {
            CacheView::FreshMiss
        } else {
            CacheView::Stale
        }
    };
    let synced_lrclib = || {
        c.lyrics
            .as_deref()
            .filter(|_| c.source == "lrclib")
            .map(|l| parse_lrc(l, "lrclib"))
            .filter(|l| l.synced)
    };
    match local {
        Local::Sidecar(text) => {
            if let Some(l) = synced_lrclib() {
                CacheView::Hit(l)
            } else if c.source == SIDECAR_CHECKED && c.lyrics.as_deref() == Some(text.as_str()) {
                fresh(c)
            } else {
                CacheView::Stale
            }
        }
        Local::Embedded(_) if c.source == "lrclib" => match synced_lrclib() {
            Some(l) => CacheView::Hit(l),
            None => fresh(c),
        },
        Local::Embedded(_) => CacheView::Stale,
        Local::None => match &c.lyrics {
            Some(l) => {
                let source = if c.source == "lrclib" {
                    "lrclib"
                } else {
                    "sidecar"
                };
                CacheView::Hit(parse_lrc(l, source))
            }
            None => fresh(c),
        },
    }
}

/// Lyrics for a track, or 404.
pub async fn get_lyrics(state: &AppState, id: Id) -> AppResult<Lyrics> {
    lyrics_for(state, id, false).await
}

/// Like [`get_lyrics`], but asks LRCLIB again even when the cache has an answer (unless it
/// was fetched in the last [`REFRESH_COOLDOWN`] seconds). Embedded and sidecar lyrics are
/// left alone; a network failure keeps the cached answer.
pub async fn refresh_lyrics(state: &AppState, id: Id) -> AppResult<Lyrics> {
    lyrics_for(state, id, true).await
}

/// The track's file path, embedded lyrics and what to look it up by.
async fn track_info(state: &AppState, id: Id) -> AppResult<(String, Option<String>, LookupQuery)> {
    let row: Option<(String, Option<String>, String, String, String, i64)> = sqlx::query_as(
        "SELECT t.path, t.lyrics, t.title, ar.name, al.title, t.duration_ms FROM tracks t \
         JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id WHERE t.id = ?",
    )
    .bind(id).fetch_optional(&state.db).await?;
    let (path, embedded, title, artist, album, duration_ms) = row.ok_or(AppError::NotFound)?;
    let q = LookupQuery {
        title,
        artist,
        album,
        duration_ms,
    };
    Ok((path, embedded, q))
}

async fn lyrics_for(state: &AppState, id: Id, force: bool) -> AppResult<Lyrics> {
    let (path, embedded, q) = track_info(state, id).await?;
    let local = match embedded {
        Some(l) => Local::Embedded(l),
        None => match tokio::fs::read_to_string(std::path::Path::new(&path).with_extension("lrc"))
            .await
        {
            Ok(l) => Local::Sidecar(l),
            Err(_) => Local::None,
        },
    };
    let local_lyrics = match &local {
        Local::None => None,
        Local::Embedded(l) => Some(parse_lrc(l, "embedded")),
        Local::Sidecar(l) => Some(parse_lrc(l, "sidecar")),
    };
    // Synced local lyrics win without any lookup.
    if let Some(l) = local_lyrics.as_ref().filter(|l| l.synced) {
        store_sidecar(state, id, &local).await;
        return Ok(l.clone());
    }

    let cached: Option<Cached> =
        sqlx::query_as("SELECT lyrics, source, fetched_at FROM lyrics_cache WHERE track_id = ?")
            .bind(id)
            .fetch_optional(&state.db)
            .await?
            .map(|(lyrics, source, fetched_at)| Cached {
                lyrics,
                source,
                fetched_at,
            });
    let t = now();
    let view = cache_view(&local, cached.as_ref(), t);
    // Lyrics the user matched by hand are not looked up again.
    let force = force
        && !cached.as_ref().is_some_and(|c| {
            (c.source == MATCHED && c.lyrics.is_some())
                || ((c.source == "lrclib" || c.source == SIDECAR_CHECKED)
                    && t - c.fetched_at < REFRESH_COOLDOWN)
        });
    // Without (another) lookup: the cached answer, else the local lyrics, else 404.
    let offline = |view: CacheView| async {
        if let CacheView::Hit(l) = view {
            return Ok(l);
        }
        store_sidecar(state, id, &local).await;
        local_lyrics.clone().ok_or(AppError::NotFound)
    };
    if (!force && !matches!(view, CacheView::Stale))
        || !setting_bool(&state.db, "lyrics_online", true).await
    {
        return offline(view).await;
    }

    let found = match lrclib(state, &q).await {
        Ok(v) => v,
        Err(e) => {
            tracing::debug!("lrclib: {e:#}");
            return offline(view).await; // not cached: retry next time
        }
    };
    let online = found.as_deref().map(|l| parse_lrc(l, "lrclib"));
    match (&local, local_lyrics) {
        (Local::Sidecar(text), Some(local)) => {
            if let Some(l) = online.filter(|l| l.synced) {
                store(state, id, found.as_deref(), "lrclib").await?;
                Ok(l)
            } else {
                // Keep the sidecar text (indexed for search) and remember that we looked.
                store(state, id, Some(text), SIDECAR_CHECKED).await?;
                Ok(local)
            }
        }
        (_, local) => {
            store(state, id, found.as_deref(), "lrclib").await?;
            match (online, local) {
                (Some(o), Some(l)) => Ok(if o.synced { o } else { l }),
                (o, l) => o.or(l).ok_or(AppError::NotFound),
            }
        }
    }
}

async fn store(state: &AppState, id: Id, lyrics: Option<&str>, source: &str) -> AppResult<()> {
    sqlx::query(
        "INSERT INTO lyrics_cache(track_id, lyrics, source, fetched_at) VALUES (?, ?, ?, ?) \
         ON CONFLICT(track_id) DO UPDATE SET lyrics = excluded.lyrics, source = excluded.source, \
         fetched_at = excluded.fetched_at",
    )
    .bind(id)
    .bind(lyrics)
    .bind(source)
    .bind(now())
    .execute(&state.db)
    .await?;
    Ok(())
}

/// Caches sidecar text so it is searchable (search inside lyrics); only written when it changed.
async fn store_sidecar(state: &AppState, id: Id, local: &Local) {
    let Local::Sidecar(l) = local else { return };
    let _ = sqlx::query("INSERT INTO lyrics_cache(track_id, lyrics, source, fetched_at) VALUES (?, ?, 'sidecar', ?) \
        ON CONFLICT(track_id) DO UPDATE SET lyrics = excluded.lyrics, source = excluded.source, fetched_at = excluded.fetched_at \
        WHERE lyrics IS NOT excluded.lyrics")
        .bind(id).bind(l).bind(now()).execute(&state.db).await;
}

// ---------- LRCLIB matching (mirrored in the client's LrclibClient) ----------

/// What we know about the track being looked up.
#[derive(Debug, Clone, Default)]
pub struct LookupQuery {
    pub title: String,
    pub artist: String,
    pub album: String,
    /// 0 = unknown.
    pub duration_ms: i64,
}

/// One LRCLIB request.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Step {
    /// `/api/get` (exact match; LRCLIB allows ±2 s on the duration).
    Get {
        title: String,
        artist: String,
        album: String,
    },
    /// `/api/search?track_name=&artist_name=`
    Search { title: String, artist: String },
    /// `/api/search?q=`
    Free(String),
}

/// A record from `/api/get` or `/api/search`.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Record {
    pub id: Option<i64>,
    pub track_name: Option<String>,
    pub artist_name: Option<String>,
    pub album_name: Option<String>,
    /// Seconds.
    pub duration: Option<f64>,
    pub instrumental: Option<bool>,
    pub plain_lyrics: Option<String>,
    pub synced_lyrics: Option<String>,
}

impl Record {
    fn synced(&self) -> Option<&str> {
        self.synced_lyrics
            .as_deref()
            .filter(|s| !s.trim().is_empty())
    }
    fn plain(&self) -> Option<&str> {
        self.plain_lyrics
            .as_deref()
            .filter(|s| !s.trim().is_empty())
    }
    fn instrumental(&self) -> bool {
        self.instrumental == Some(true)
    }
}

/// Words that mark a bracketed / dashed part of a title as a decoration, not the name.
const DECORATIONS: &[&str] = &[
    "remaster",
    "remastered",
    "remasterd",
    "live",
    "explicit",
    "clean",
    "edit",
    "version",
    "mono",
    "stereo",
    "deluxe",
    "bonus",
    "demo",
    "single",
    "mix",
    "remix",
    "edition",
    "anniversary",
    "extended",
    "acoustic",
    "unplugged",
    "session",
    "sessions",
    "radio",
    "original",
];
/// A bracketed part starting with one of these is a credit: "(feat. X)", "(with X)".
const CREDITS: &[&str] = &["feat", "ft", "featuring", "with", "prod"];

fn words(s: &str) -> Vec<String> {
    s.split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(str::to_lowercase)
        .collect()
}

fn is_decoration(part: &str) -> bool {
    let w = words(part);
    w.first().is_some_and(|f| CREDITS.contains(&f.as_str()))
        || w.iter().any(|w| DECORATIONS.contains(&w.as_str()))
}

/// Byte index of the first case-insensitive (ASCII) occurrence of `pat` in `s`.
fn find_ci(s: &str, pat: &str) -> Option<usize> {
    s.to_ascii_lowercase().find(pat)
}

/// Title without decorations: "(Remastered 2011)", "- 2011 Remaster", "[Explicit]",
/// "(Live at …)", "- Radio Edit", "(feat. X)", "(with X)", "ft. X".
pub fn normalize_title(title: &str) -> String {
    // Bracketed parts.
    let mut out = String::new();
    let mut rest = title;
    while let Some(i) = rest.find(['(', '[']) {
        out.push_str(&rest[..i]);
        let close = if rest[i..].starts_with('(') { ')' } else { ']' };
        match rest[i + 1..].find(close) {
            Some(j) => {
                let part = &rest[i + 1..i + 1 + j];
                if !is_decoration(part) {
                    out.push_str(&rest[i..i + 2 + j]);
                }
                rest = &rest[i + 2 + j..];
            }
            None => {
                out.push_str(&rest[i..]);
                rest = "";
            }
        }
    }
    out.push_str(rest);
    // " - 2011 Remaster", " - Radio Edit" (also en/em dashes).
    loop {
        let cut = [" - ", " \u{2013} ", " \u{2014} "]
            .iter()
            .filter_map(|d| out.rfind(d).map(|i| (i, d.len())))
            .max();
        match cut {
            Some((i, n)) if is_decoration(&out[i + n..]) => out.truncate(i),
            _ => break,
        }
    }
    // Unbracketed credits: "Song feat. X", "Song ft. X".
    if let Some(i) = [" feat. ", " feat ", " ft. ", " ft ", " featuring "]
        .iter()
        .filter_map(|p| find_ci(&out, p))
        .min()
    {
        out.truncate(i);
    }
    let out = out.split_whitespace().collect::<Vec<_>>().join(" ");
    if out.is_empty() {
        title.trim().to_string()
    } else {
        out
    }
}

/// The first artist of "A, B", "A & B", "A feat. B", "A ft. B", "A x B", "A; B", "A / B";
/// None when there is only one. Try the full name first ("Simon & Garfunkel").
pub fn primary_artist(artist: &str) -> Option<String> {
    let i = [
        ", ",
        " & ",
        " feat. ",
        " feat ",
        " ft. ",
        " ft ",
        " featuring ",
        " x ",
        "; ",
        " / ",
    ]
    .iter()
    .filter_map(|p| find_ci(artist, p))
    .min()?;
    let p = artist[..i].trim();
    (!p.is_empty()).then(|| p.to_string())
}

/// Comparison form: lowercase words, "&" = "and", punctuation ignored.
pub fn fold(s: &str) -> String {
    words(&s.replace('&', " and ")).join(" ")
}

/// `a` equals `b` or contains it as whole words.
fn contains_words(a: &str, b: &str) -> bool {
    !b.is_empty() && format!(" {a} ").contains(&format!(" {b} "))
}

/// The requests to try, in order (duplicates removed).
pub fn plan(q: &LookupQuery) -> Vec<Step> {
    let title = normalize_title(&q.title);
    let album = normalize_title(&q.album);
    let artist = q.artist.trim().to_string();
    let mut artists = vec![artist.clone()];
    artists.extend(primary_artist(&artist));
    let mut steps = Vec::new();
    let mut push = |s: Step| {
        if !steps.contains(&s) {
            steps.push(s);
        }
    };
    if !artist.is_empty() && q.duration_ms > 0 {
        push(Step::Get {
            title: q.title.trim().to_string(),
            artist: artist.clone(),
            album: q.album.trim().to_string(),
        });
        for a in &artists {
            push(Step::Get {
                title: title.clone(),
                artist: a.clone(),
                album: album.clone(),
            });
        }
    }
    for a in &artists {
        push(Step::Search {
            title: title.clone(),
            artist: a.clone(),
        });
    }
    let free = format!("{title} {}", artists.last().map_or("", |a| a.as_str()));
    push(Step::Free(free.trim().to_string()));
    steps
}

/// Duration check: off by at most max(5 s, 4 %) when both are known.
pub fn duration_ok(record_secs: Option<f64>, duration_ms: i64) -> bool {
    match record_secs {
        Some(d) if d > 0.0 && duration_ms > 0 => {
            let want = duration_ms as f64 / 1000.0;
            (d - want).abs() <= (want * 0.04).max(5.0)
        }
        _ => true,
    }
}

/// Score of a search result (higher is better); None = not this song / no lyrics.
pub fn score(r: &Record, q: &LookupQuery) -> Option<i32> {
    if r.instrumental() || (r.synced().is_none() && r.plain().is_none()) {
        return None;
    }
    if !duration_ok(r.duration, q.duration_ms) {
        return None;
    }
    let want = fold(&normalize_title(&q.title));
    let got = fold(&normalize_title(r.track_name.as_deref().unwrap_or("")));
    let title = if want == got && !want.is_empty() {
        3
    } else if contains_words(&got, &want) || contains_words(&want, &got) {
        1
    } else {
        return None;
    };
    let full = fold(&q.artist);
    let primary = primary_artist(&q.artist).map_or_else(|| full.clone(), |p| fold(&p));
    let ra = r.artist_name.as_deref().unwrap_or("");
    let got = fold(ra);
    let got_primary = primary_artist(ra).map_or_else(|| got.clone(), |p| fold(&p));
    let artist = if full.is_empty() {
        0
    } else if got == full || got == primary {
        3
    } else if got_primary == primary {
        2
    } else if contains_words(&got, &primary) || contains_words(&primary, &got) {
        1
    } else {
        return None;
    };
    let album = (!q.album.trim().is_empty()
        && fold(&normalize_title(&q.album))
            == fold(&normalize_title(r.album_name.as_deref().unwrap_or(""))))
        as i32;
    let close = match r.duration {
        Some(d) if q.duration_ms > 0 => ((d - q.duration_ms as f64 / 1000.0).abs() <= 2.0) as i32,
        _ => 0,
    };
    let synced = r.synced().is_some() as i32;
    Some(title * 10 + artist * 4 + synced * 3 + album + close)
}

/// Index of the best search result (the first among equals).
pub fn rank(records: &[Record], q: &LookupQuery) -> Option<usize> {
    records
        .iter()
        .enumerate()
        .filter_map(|(i, r)| score(r, q).map(|s| (s, std::cmp::Reverse(i))))
        .max()
        .map(|(_, std::cmp::Reverse(i))| i)
}

#[cfg(test)]
tokio::task_local! {
    /// Test-only LRCLIB base URL (a local fake server).
    pub static LRCLIB_BASE: String;
}

fn lrclib_base() -> String {
    #[cfg(test)]
    if let Ok(b) = LRCLIB_BASE.try_with(Clone::clone) {
        return b;
    }
    "https://lrclib.net/api".into()
}

/// Ok(None) = LRCLIB has no lyrics for this track. Synced lyrics are preferred: plain ones
/// are only returned when no step finds synced ones.
async fn lrclib(state: &AppState, q: &LookupQuery) -> anyhow::Result<Option<String>> {
    let base = lrclib_base();
    let dur = (q.duration_ms / 1000).to_string();
    let mut plain: Option<String> = None;
    for step in plan(q) {
        let req = match &step {
            Step::Get {
                title,
                artist,
                album,
            } => state.http.get(format!("{base}/get")).query(&[
                ("track_name", title.as_str()),
                ("artist_name", artist),
                ("album_name", album),
                ("duration", &dur),
            ]),
            Step::Search { title, artist } if artist.is_empty() => state
                .http
                .get(format!("{base}/search"))
                .query(&[("track_name", title)]),
            Step::Search { title, artist } => state
                .http
                .get(format!("{base}/search"))
                .query(&[("track_name", title), ("artist_name", artist)]),
            Step::Free(text) => state
                .http
                .get(format!("{base}/search"))
                .query(&[("q", text)]),
        };
        let res = req.timeout(Duration::from_secs(8)).send().await?;
        if res.status() == reqwest::StatusCode::NOT_FOUND {
            continue;
        }
        let res = res.error_for_status()?;
        let best = if matches!(step, Step::Get { .. }) {
            let r: Record = res.json().await?;
            if r.instrumental() {
                return Ok(plain);
            }
            r
        } else {
            let list: Vec<Record> = res.json().await?;
            match rank(&list, q) {
                Some(i) => list.into_iter().nth(i).unwrap_or_default(),
                None => continue,
            }
        };
        if let Some(s) = best.synced() {
            return Ok(Some(s.to_string()));
        }
        if plain.is_none() {
            plain = best.plain().map(String::from);
        }
    }
    Ok(plain)
}

// ---------- close matches, confirmed by the user ----------

/// How alike two names are, 0..1: the Dice coefficient of the character pairs of their
/// comparison forms ([`fold`]), so a typo or a missing word still scores high.
pub fn similarity(a: &str, b: &str) -> f64 {
    fn pairs(s: &str) -> Vec<(char, char)> {
        let c: Vec<char> = fold(s).chars().collect();
        c.windows(2).map(|w| (w[0], w[1])).collect()
    }
    let (fa, fb) = (fold(a), fold(b));
    if fa.is_empty() || fb.is_empty() {
        return 0.0;
    }
    if fa == fb {
        return 1.0;
    }
    let (pa, mut pb) = (pairs(a), pairs(b));
    if pa.is_empty() || pb.is_empty() {
        return 0.0;
    }
    let total = (pa.len() + pb.len()) as f64;
    let mut common = 0;
    for p in &pa {
        if let Some(i) = pb.iter().position(|q| q == p) {
            pb.swap_remove(i);
            common += 1;
        }
    }
    2.0 * common as f64 / total
}

/// Smallest [`match_score`] worth asking the user about.
pub const MATCH_MIN: f64 = 0.5;

/// How likely record `r` is the song `q`, 0..1 (None: no lyrics, instrumental, or the title
/// is not close). Unlike [`score`] it forgives typos, other spellings, a different artist
/// credit and a different length; the user confirms the match.
pub fn match_score(r: &Record, q: &LookupQuery) -> Option<f64> {
    if r.instrumental() || (r.synced().is_none() && r.plain().is_none()) {
        return None;
    }
    let want = normalize_title(&q.title);
    let got = normalize_title(r.track_name.as_deref().unwrap_or(""));
    let mut title = similarity(&want, &got);
    if contains_words(&fold(&got), &fold(&want)) || contains_words(&fold(&want), &fold(&got)) {
        title = title.max(0.8);
    }
    if title < 0.45 {
        return None;
    }
    let ra = r.artist_name.as_deref().unwrap_or("");
    let artist = if q.artist.trim().is_empty() {
        0.5
    } else {
        let primary = primary_artist(&q.artist).unwrap_or_else(|| q.artist.clone());
        let got_primary = primary_artist(ra).unwrap_or_else(|| ra.to_string());
        similarity(&q.artist, ra).max(similarity(&primary, &got_primary))
    };
    let length = match r.duration {
        Some(d) if d > 0.0 && q.duration_ms > 0 => {
            1.0 - ((d - q.duration_ms as f64 / 1000.0).abs() / 30.0).min(1.0)
        }
        _ => 0.5,
    };
    let synced = if r.synced().is_some() { 0.04 } else { 0.0 };
    Some((0.6 * title + 0.28 * artist + 0.08 * length + synced).min(1.0))
}

/// The searches for close matches: looser than [`plan`] (no artist, the artist's songs).
pub fn match_plan(q: &LookupQuery) -> Vec<Step> {
    let title = normalize_title(&q.title);
    let artist = q.artist.trim().to_string();
    let primary = primary_artist(&artist).unwrap_or_else(|| artist.clone());
    let mut steps = Vec::new();
    let mut push = |s: Step| {
        if !steps.contains(&s) {
            steps.push(s);
        }
    };
    push(Step::Search {
        title: title.clone(),
        artist: String::new(),
    });
    if !primary.is_empty() {
        push(Step::Free(format!("{title} {primary}")));
        push(Step::Free(primary));
    }
    push(Step::Free(title));
    steps
}

/// The lines of LRC text without timestamps or tags, first `n` with words.
fn preview(text: &str, n: usize) -> Vec<String> {
    parse_lrc(text, "")
        .lines
        .into_iter()
        .map(|l| l.text)
        .filter(|t| !t.trim().is_empty())
        .take(n)
        .collect()
}

impl Record {
    fn to_match(&self, score: f64) -> Option<LyricsMatch> {
        Some(LyricsMatch {
            lrclib_id: self.id?,
            title: self.track_name.clone().unwrap_or_default(),
            artist: self.artist_name.clone().unwrap_or_default(),
            album: self.album_name.clone().unwrap_or_default(),
            duration_ms: self
                .duration
                .filter(|d| *d > 0.0)
                .map(|d| (d * 1000.0).round() as i64),
            synced: self.synced().is_some(),
            preview: preview(self.synced().or(self.plain()).unwrap_or(""), 4),
            score: score as f32,
        })
    }
}

/// Ranks LRCLIB records as close matches of `q`: best first, at most `limit`, one per id.
pub fn rank_matches(records: Vec<Record>, q: &LookupQuery, limit: usize) -> Vec<LyricsMatch> {
    let mut scored: Vec<(f64, Record)> = Vec::new();
    for r in records {
        let Some(s) = match_score(&r, q).filter(|s| *s >= MATCH_MIN) else {
            continue;
        };
        if r.id.is_none() || scored.iter().any(|(_, o)| o.id == r.id) {
            continue;
        }
        scored.push((s, r));
    }
    // Stable: equal scores keep LRCLIB's order.
    scored.sort_by(|a, b| b.0.total_cmp(&a.0));
    scored
        .into_iter()
        .filter_map(|(s, r)| r.to_match(s))
        .take(limit)
        .collect()
}

/// Songs on LRCLIB whose name is close to track `id`'s, best first, for the user to pick
/// from when no lyrics were found. Forbidden when online lookup is off.
pub async fn find_matches(state: &AppState, id: Id) -> AppResult<Vec<LyricsMatch>> {
    if !setting_bool(&state.db, "lyrics_online", true).await {
        return Err(AppError::Forbidden);
    }
    let (_, _, q) = track_info(state, id).await?;
    let base = lrclib_base();
    let mut all = Vec::new();
    let mut failed = None;
    for step in match_plan(&q) {
        let query: Vec<(&str, String)> = match step {
            Step::Search { title, artist } if artist.is_empty() => vec![("track_name", title)],
            Step::Search { title, artist } => {
                vec![("track_name", title), ("artist_name", artist)]
            }
            Step::Free(text) => vec![("q", text)],
            Step::Get { .. } => continue,
        };
        let res = state
            .http
            .get(format!("{base}/search"))
            .query(&query)
            .timeout(Duration::from_secs(8))
            .send()
            .await
            .and_then(|r| r.error_for_status());
        match res {
            Ok(r) => match r.json::<Vec<Record>>().await {
                Ok(list) => all.extend(list),
                Err(e) => failed = Some(e),
            },
            Err(e) => failed = Some(e),
        }
        // Enough strong candidates: skip the broader searches.
        let strong = all
            .iter()
            .filter(|r| match_score(r, &q).is_some_and(|s| s >= 0.85))
            .count();
        if strong >= 3 {
            break;
        }
    }
    if all.is_empty() {
        if let Some(e) = failed {
            return Err(AppError::Internal(e.into()));
        }
    }
    Ok(rank_matches(all, &q, 6))
}

/// Keeps the lyrics of LRCLIB record `lrclib_id` for track `id` (the user confirmed the match).
pub async fn attach_match(state: &AppState, id: Id, lrclib_id: i64) -> AppResult<Lyrics> {
    track_info(state, id).await?;
    let res = state
        .http
        .get(format!("{}/get/{lrclib_id}", lrclib_base()))
        .timeout(Duration::from_secs(8))
        .send()
        .await?;
    if res.status() == reqwest::StatusCode::NOT_FOUND {
        return Err(AppError::NotFound);
    }
    let r: Record = res.error_for_status()?.json().await?;
    let text = r
        .synced()
        .or(r.plain())
        .filter(|_| !r.instrumental())
        .ok_or_else(|| AppError::BadRequest("that song has no lyrics".into()))?;
    store(state, id, Some(text), MATCHED).await?;
    Ok(parse_lrc(text, MATCHED))
}

/// Forgets lyrics matched by hand to track `id`; the next request looks them up as usual.
pub async fn detach_match(state: &AppState, id: Id) -> AppResult<()> {
    // An update, not a delete, so search-in-lyrics drops the text too; fetched_at 0 = stale.
    sqlx::query(
        "UPDATE lyrics_cache SET lyrics = NULL, source = 'lrclib', fetched_at = 0 \
         WHERE track_id = ? AND source = ?",
    )
    .bind(id)
    .bind(MATCHED)
    .execute(&state.db)
    .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lrc_parsing() {
        let l = parse_lrc(
            "[ar:X]\n[00:12.50]Hello\n[00:01.00][01:02.3]Chorus\n\n[offset:0]",
            "t",
        );
        assert!(l.synced);
        let t: Vec<_> = l
            .lines
            .iter()
            .map(|l| (l.time_ms.unwrap(), l.text.as_str()))
            .collect();
        assert_eq!(
            t,
            vec![(1000, "Chorus"), (12500, "Hello"), (62300, "Chorus")]
        );
        let o = parse_lrc("[offset:500]\n[00:02.00]a", "t");
        assert_eq!(o.lines[0].time_ms, Some(1500));
        let p = parse_lrc("line one\nline two", "t");
        assert!(!p.synced);
        assert_eq!(p.lines.len(), 2);
        assert_eq!(p.lines[1].time_ms, None);
    }

    fn q(title: &str, artist: &str, album: &str, secs: i64) -> LookupQuery {
        LookupQuery {
            title: title.into(),
            artist: artist.into(),
            album: album.into(),
            duration_ms: secs * 1000,
        }
    }

    fn rec(title: &str, artist: &str, secs: f64, synced: bool) -> Record {
        Record {
            id: None,
            track_name: Some(title.into()),
            artist_name: Some(artist.into()),
            album_name: Some("Album".into()),
            duration: Some(secs),
            instrumental: Some(false),
            plain_lyrics: Some("words".into()),
            synced_lyrics: synced.then(|| "[00:01.00]words".into()),
        }
    }

    #[test]
    fn title_normalisation() {
        for (raw, want) in [
            ("Come Together (Remastered 2009)", "Come Together"),
            ("Come Together - 2009 Remaster", "Come Together"),
            ("Bad Guy [Explicit]", "Bad Guy"),
            ("Bad Guy (Live at Coachella 2019)", "Bad Guy"),
            ("Thriller - Radio Edit", "Thriller"),
            ("Stay (feat. Justin Bieber)", "Stay"),
            ("Stay (with Justin Bieber)", "Stay"),
            ("Stay ft. Justin Bieber", "Stay"),
            ("Stay feat. Justin Bieber", "Stay"),
            ("Song - Live / Remastered [Explicit] (feat. X)", "Song"),
            ("Love Me Do – Mono", "Love Me Do"),
            // Real parts of titles stay.
            (
                "(I Can't Get No) Satisfaction",
                "(I Can't Get No) Satisfaction",
            ),
            ("(Don't Fear) The Reaper", "(Don't Fear) The Reaper"),
            ("Live and Let Die", "Live and Let Die"),
            ("Song (Instrumental)", "Song (Instrumental)"),
            ("Hey - You", "Hey - You"),
            ("Broken (bracket", "Broken (bracket"),
            ("(Remastered)", "(Remastered)"),
        ] {
            assert_eq!(normalize_title(raw), want, "{raw}");
        }
    }

    #[test]
    fn artist_splitting() {
        assert_eq!(
            primary_artist("Calvin Harris, Dua Lipa").as_deref(),
            Some("Calvin Harris")
        );
        assert_eq!(
            primary_artist("Simon & Garfunkel").as_deref(),
            Some("Simon")
        );
        assert_eq!(
            primary_artist("Drake feat. Rihanna").as_deref(),
            Some("Drake")
        );
        assert_eq!(
            primary_artist("Drake Ft. Rihanna").as_deref(),
            Some("Drake")
        );
        assert_eq!(primary_artist("Jack Ü x Diplo").as_deref(), Some("Jack Ü"));
        assert_eq!(primary_artist("A; B").as_deref(), Some("A"));
        assert_eq!(primary_artist("AC/DC"), None);
        assert_eq!(primary_artist("A / B").as_deref(), Some("A"));
        assert_eq!(primary_artist("Adele"), None);
        assert_eq!(fold("Simon & Garfunkel"), "simon and garfunkel");
        assert_eq!(fold("  Don't  Stop! "), "don t stop");
    }

    #[test]
    fn lookup_plan() {
        let p = plan(&q(
            "Bridge over Troubled Water (Remastered)",
            "Simon & Garfunkel",
            "Bridge (Deluxe Edition)",
            293,
        ));
        let get = |t: &str, a: &str, al: &str| Step::Get {
            title: t.into(),
            artist: a.into(),
            album: al.into(),
        };
        let search = |t: &str, a: &str| Step::Search {
            title: t.into(),
            artist: a.into(),
        };
        assert_eq!(
            p,
            vec![
                get(
                    "Bridge over Troubled Water (Remastered)",
                    "Simon & Garfunkel",
                    "Bridge (Deluxe Edition)"
                ),
                get("Bridge over Troubled Water", "Simon & Garfunkel", "Bridge"),
                get("Bridge over Troubled Water", "Simon", "Bridge"),
                search("Bridge over Troubled Water", "Simon & Garfunkel"),
                search("Bridge over Troubled Water", "Simon"),
                Step::Free("Bridge over Troubled Water Simon".into()),
            ]
        );
        // Nothing to normalise: one get, one search, one free search.
        assert_eq!(plan(&q("Hello", "Adele", "25", 295)).len(), 3);
        // Unknown duration: no exact lookup.
        let p = plan(&q("Hello", "Adele", "25", 0));
        assert!(p.iter().all(|s| !matches!(s, Step::Get { .. })));
    }

    #[test]
    fn ranking() {
        let want = q("Bad Guy (Explicit)", "Billie Eilish", "Album", 194);
        assert!(duration_ok(Some(201.0), 194_000)); // 4 % = 7.76 s
        assert!(!duration_ok(Some(202.0), 194_000));
        assert!(duration_ok(Some(65.0), 60_000)); // 5 s minimum
        assert!(!duration_ok(Some(65.5), 60_000));
        assert!(duration_ok(Some(600.0 * 1.039), 600_000));
        assert!(!duration_ok(Some(600.0 * 1.05), 600_000));
        assert!(duration_ok(None, 194_000) && duration_ok(Some(10.0), 0));

        // Too long / other song / other artist / instrumental / empty: rejected.
        let mut instrumental = rec("Bad Guy", "Billie Eilish", 194.0, true);
        instrumental.instrumental = Some(true);
        let mut empty = rec("Bad Guy", "Billie Eilish", 194.0, false);
        empty.plain_lyrics = Some(" ".into());
        for r in [
            rec("Bad Guy", "Billie Eilish", 230.0, true),
            rec("Good Guy", "Billie Eilish", 194.0, true),
            rec("Bad Guy", "Someone Else", 194.0, true),
            instrumental,
            empty,
        ] {
            assert_eq!(score(&r, &want), None, "{r:?}");
        }
        // Synced beats plain among equals; a better title/artist match beats synced.
        let list = vec![
            rec("Bad Guy", "Billie Eilish", 194.0, false),
            rec("bad guy (Live)", "Billie Eilish", 195.0, true),
        ];
        assert_eq!(rank(&list, &want), Some(1));
        let list = vec![
            rec("Bad Guy", "Billie Eilish & Justin Bieber", 194.0, true),
            rec("Bad Guy", "Billie Eilish", 194.0, false),
            rec("Bad Guy", "Billie Eilish", 194.0, false),
        ];
        assert_eq!(rank(&list, &want), Some(1));
        // Title containment and primary artist still count.
        let feat = q("Stay", "The Kid LAROI, Justin Bieber", "", 141);
        let list = vec![rec(
            "Stay (with Justin Bieber)",
            "The Kid LAROI",
            141.0,
            true,
        )];
        assert_eq!(rank(&list, &feat), Some(0));
        let list = vec![rec("Stay Together", "The Kid LAROI", 141.0, true)];
        assert_eq!(rank(&list, &feat), Some(0));
        assert_eq!(rank(&[], &feat), None);
    }

    #[test]
    fn close_matches() {
        assert_eq!(similarity("Bad Guy", "bad guy!"), 1.0);
        assert!(similarity("Bohemian Rhapsody", "Bohemian Rapsody") > 0.85);
        assert!(similarity("Yesterday", "Smells Like Teen Spirit") < 0.2);
        assert_eq!(similarity("", "x"), 0.0);

        let mut typo = rec("Bohemian Rhapsody", "Queen", 355.0, true);
        typo.id = Some(1);
        let q = q("Bohemain Rhapsody", "Queen", "", 354);
        // Too far for the automatic lookup, close enough to ask about.
        assert_eq!(score(&typo, &q), None);
        let s = match_score(&typo, &q).unwrap();
        assert!(s > 0.85, "{s}");
        // Another artist credit and a longer cut still qualify, ranked lower.
        let mut cover = rec("Bohemian Rhapsody", "Queen & Some Band", 420.0, false);
        cover.id = Some(2);
        let mut other = rec("Radio Ga Ga", "Queen", 354.0, true);
        other.id = Some(3);
        let mut same_id = typo.clone();
        same_id.track_name = Some("Bohemian Rhapsody (Live)".into());
        let mut no_id = typo.clone();
        no_id.id = None;
        let m = rank_matches(vec![cover, other, typo, same_id, no_id], &q, 5);
        let ids: Vec<_> = m.iter().map(|m| m.lrclib_id).collect();
        assert_eq!(ids, vec![1, 2]);
        assert_eq!(m[0].preview, vec!["words"]);
        assert_eq!(m[0].duration_ms, Some(355_000));
        assert!(m[0].synced && !m[1].synced);

        let plan = match_plan(&q);
        assert_eq!(
            plan,
            vec![
                Step::Search {
                    title: "Bohemain Rhapsody".into(),
                    artist: String::new()
                },
                Step::Free("Bohemain Rhapsody Queen".into()),
                Step::Free("Queen".into()),
                Step::Free("Bohemain Rhapsody".into()),
            ]
        );
    }

    #[test]
    fn cache_views() {
        let t = 10 * MISS_TTL;
        let row = |lyrics: Option<&str>, source: &str, age: i64| Cached {
            lyrics: lyrics.map(String::from),
            source: source.into(),
            fetched_at: t - age,
        };
        let none = Local::None;
        let emb = Local::Embedded("plain".into());
        let side = Local::Sidecar("plain".into());
        let v = |l: &Local, c: Cached| cache_view(l, Some(&c), t);
        assert!(matches!(cache_view(&none, None, t), CacheView::Stale));
        // Misses expire after a week.
        assert!(matches!(
            v(&none, row(None, "lrclib", 60)),
            CacheView::FreshMiss
        ));
        assert!(matches!(
            v(&none, row(None, "lrclib", MISS_TTL)),
            CacheView::Stale
        ));
        assert!(matches!(
            v(&none, row(Some("x"), "lrclib", MISS_TTL * 9)),
            CacheView::Hit(_)
        ));
        assert!(
            matches!(v(&none, row(Some("x"), "sidecar", 0)), CacheView::Hit(l) if l.source == "sidecar")
        );
        // Unsynced local lyrics: only synced LRCLIB lyrics are used.
        let synced = "[00:01.00]x";
        assert!(matches!(v(&emb, row(Some(synced), "lrclib", 0)), CacheView::Hit(l) if l.synced));
        assert!(matches!(
            v(&emb, row(Some("x"), "lrclib", 0)),
            CacheView::FreshMiss
        ));
        assert!(matches!(
            v(&emb, row(Some("x"), "lrclib", MISS_TTL)),
            CacheView::Stale
        ));
        assert!(matches!(
            v(&side, row(Some(synced), "lrclib", 0)),
            CacheView::Hit(_)
        ));
        assert!(matches!(
            v(&side, row(Some("plain"), "sidecar", 0)),
            CacheView::Stale
        ));
        assert!(matches!(
            v(&side, row(Some("plain"), SIDECAR_CHECKED, 0)),
            CacheView::FreshMiss
        ));
        assert!(matches!(
            v(&side, row(Some("plain"), SIDECAR_CHECKED, MISS_TTL)),
            CacheView::Stale
        ));
        // The sidecar file changed since: look again.
        assert!(matches!(
            v(&side, row(Some("old"), SIDECAR_CHECKED, 0)),
            CacheView::Stale
        ));
        assert!(matches!(v(&side, row(None, "lrclib", 0)), CacheView::Stale));
        // Matched by hand: kept for good, over unsynced local lyrics too.
        for l in [&none, &emb, &side] {
            assert!(
                matches!(v(l, row(Some("x"), MATCHED, MISS_TTL * 9)), CacheView::Hit(h) if h.source == MATCHED)
            );
        }
    }

    /// A fake LRCLIB: `/get` and `/search` answer from `answers`, requests are logged.
    struct Fake {
        url: String,
        log: Arc<Mutex<Vec<String>>>,
        answers: Arc<Mutex<(Option<serde_json::Value>, serde_json::Value)>>,
    }

    use std::sync::{Arc, Mutex};

    async fn fake() -> Fake {
        use axum::extract::{RawQuery, State};
        use axum::routing::get;
        type S = (
            Arc<Mutex<Vec<String>>>,
            Arc<Mutex<(Option<serde_json::Value>, serde_json::Value)>>,
        );
        let log = Arc::new(Mutex::new(Vec::new()));
        let answers = Arc::new(Mutex::new((None, serde_json::json!([]))));
        let app = axum::Router::new()
            .route(
                "/get",
                get(
                    |State((log, a)): State<S>, RawQuery(q): RawQuery| async move {
                        log.lock()
                            .unwrap()
                            .push(format!("get?{}", q.unwrap_or_default()));
                        match a.lock().unwrap().0.clone() {
                            Some(v) => Ok(axum::Json(v)),
                            None => Err(axum::http::StatusCode::NOT_FOUND),
                        }
                    },
                ),
            )
            .route(
                "/get/{id}",
                get(
                    |State((log, a)): State<S>,
                     axum::extract::Path(id): axum::extract::Path<i64>| async move {
                        log.lock().unwrap().push(format!("get/{id}"));
                        match a.lock().unwrap().0.clone() {
                            Some(v) => Ok(axum::Json(v)),
                            None => Err(axum::http::StatusCode::NOT_FOUND),
                        }
                    },
                ),
            )
            .route(
                "/search",
                get(
                    |State((log, a)): State<S>, RawQuery(q): RawQuery| async move {
                        log.lock()
                            .unwrap()
                            .push(format!("search?{}", q.unwrap_or_default()));
                        axum::Json(a.lock().unwrap().1.clone())
                    },
                ),
            )
            .with_state((log.clone(), answers.clone()));
        let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", l.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(l, app).await.unwrap() });
        Fake { url, log, answers }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn lookup_cache_expiry_and_refresh() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = crate::config::Config::for_test(dir.path());
        std::fs::create_dir_all(&cfg.data_dir).unwrap();
        let db = crate::db::open(&cfg.data_dir.join("t.db")).await.unwrap();
        let st = AppState::new(db, cfg);
        let f = fake().await;
        sqlx::query("INSERT INTO artists(id, name, created_at) VALUES (1, 'Billie Eilish', 0)")
            .execute(&st.db)
            .await
            .unwrap();
        sqlx::query("INSERT INTO albums(id, artist_id, title, added_at) VALUES (1, 1, 'Album', 0)")
            .execute(&st.db)
            .await
            .unwrap();
        let side = dir.path().join("2.mp3");
        for (id, path) in [
            (1, "/nowhere/1.mp3".to_string()),
            (2, side.display().to_string()),
        ] {
            sqlx::query("INSERT INTO tracks(id, path, mtime, size, title, artist_id, album_id, duration_ms, added_at, updated_at) \
                         VALUES (?, ?, 0, 0, 'Bad Guy (Remastered)', 1, 1, 194000, 0, 0)")
                .bind(id).bind(path).execute(&st.db).await.unwrap();
        }
        let requests = || f.log.lock().unwrap().len();
        let age = |id: Id, secs: i64| {
            let db = st.db.clone();
            async move {
                sqlx::query(
                    "UPDATE lyrics_cache SET fetched_at = fetched_at - ? WHERE track_id = ?",
                )
                .bind(secs)
                .bind(id)
                .execute(&db)
                .await
                .unwrap();
            }
        };
        let row = |id: Id| {
            let db = st.db.clone();
            async move {
                sqlx::query_as::<_, (Option<String>, String)>(
                    "SELECT lyrics, source FROM lyrics_cache WHERE track_id = ?",
                )
                .bind(id)
                .fetch_one(&db)
                .await
                .unwrap()
            }
        };
        let synced = serde_json::json!({
            "trackName": "bad guy", "artistName": "Billie Eilish", "albumName": "X",
            "duration": 194.0, "instrumental": false,
            "plainLyrics": "white shirt", "syncedLyrics": "[00:01.00]white shirt"
        });
        LRCLIB_BASE
            .scope(f.url.clone(), async {
                // Nothing anywhere: the whole sequence runs once, the miss is cached.
                assert!(matches!(get_lyrics(&st, 1).await, Err(AppError::NotFound)));
                let n = requests();
                assert_eq!(n, 4, "{:?}", f.log.lock().unwrap());
                assert!(f.log.lock().unwrap()[0].contains("track_name=Bad+Guy+%28Remastered%29"));
                assert!(f.log.lock().unwrap()[1].contains("track_name=Bad+Guy&"));
                assert_eq!(row(1).await, (None, "lrclib".into()));
                assert!(get_lyrics(&st, 1).await.is_err());
                assert_eq!(requests(), n);
                // ...for a week.
                age(1, MISS_TTL - 100).await;
                assert!(get_lyrics(&st, 1).await.is_err());
                assert_eq!(requests(), n);
                age(1, 200).await;
                assert!(get_lyrics(&st, 1).await.is_err());
                assert_eq!(requests(), 2 * n);

                // Refresh: ignored right after a lookup, then asks again.
                f.answers.lock().unwrap().1 = serde_json::json!([synced]);
                assert!(refresh_lyrics(&st, 1).await.is_err());
                assert_eq!(requests(), 2 * n);
                age(1, REFRESH_COOLDOWN).await;
                let l = refresh_lyrics(&st, 1).await.unwrap();
                assert!(l.synced);
                assert_eq!(l.source, "lrclib");
                assert_eq!(
                    get_lyrics(&st, 1).await.unwrap().lines[0].text,
                    "white shirt"
                );

                // Unsynced sidecar: upgraded to LRCLIB's synced lyrics.
                std::fs::write(side.with_extension("lrc"), "white shirt").unwrap();
                let before = requests();
                let l = get_lyrics(&st, 2).await.unwrap();
                assert!(l.synced && l.source == "lrclib");
                assert!(requests() > before);
                assert_eq!(row(2).await.1, "lrclib");
                // Without synced lyrics online, the sidecar's are kept (and searchable).
                f.answers.lock().unwrap().1 = serde_json::json!([]);
                age(2, REFRESH_COOLDOWN).await;
                let l = refresh_lyrics(&st, 2).await.unwrap();
                assert!(!l.synced && l.source == "sidecar");
                assert_eq!(
                    row(2).await,
                    (Some("white shirt".into()), SIDECAR_CHECKED.into())
                );
                let before = requests();
                assert_eq!(get_lyrics(&st, 2).await.unwrap().source, "sidecar");
                assert_eq!(requests(), before);
                // A synced sidecar wins without a lookup.
                std::fs::write(side.with_extension("lrc"), "[00:02.00]own").unwrap();
                let l = refresh_lyrics(&st, 2).await.unwrap();
                assert_eq!((l.synced, l.source.as_str()), (true, "sidecar"));
                assert_eq!(requests(), before);
                assert_eq!(
                    row(2).await,
                    (Some("[00:02.00]own".into()), "sidecar".into())
                );

                // An instrumental answer from /get ends the lookup with nothing.
                f.answers.lock().unwrap().0 = Some(serde_json::json!({"instrumental": true}));
                age(1, REFRESH_COOLDOWN).await;
                let before = requests();
                assert!(refresh_lyrics(&st, 1).await.is_err());
                assert_eq!(requests(), before + 1);
                assert_eq!(row(1).await, (None, "lrclib".into()));

                // Close matches: offered, confirmed, kept for good, forgotten on request.
                let mut close = synced.clone();
                close["id"] = serde_json::json!(77);
                close["trackName"] = serde_json::json!("Bad Guyy");
                f.answers.lock().unwrap().1 = serde_json::json!([close]);
                let m = find_matches(&st, 1).await.unwrap();
                assert_eq!(m.len(), 1);
                assert_eq!((m[0].lrclib_id, m[0].synced), (77, true));
                assert_eq!(m[0].preview, vec!["white shirt"]);
                f.answers.lock().unwrap().0 = Some(close);
                let l = attach_match(&st, 1, 77).await.unwrap();
                assert_eq!((l.synced, l.source.as_str()), (true, MATCHED));
                assert!(f.log.lock().unwrap().last().unwrap() == "get/77");
                age(1, MISS_TTL * 9).await;
                let before = requests();
                assert_eq!(get_lyrics(&st, 1).await.unwrap().source, MATCHED);
                assert_eq!(refresh_lyrics(&st, 1).await.unwrap().source, MATCHED);
                assert_eq!(requests(), before);
                detach_match(&st, 1).await.unwrap();
                assert_eq!(row(1).await.0, None);
                f.answers.lock().unwrap().0 = None;
                f.answers.lock().unwrap().1 = serde_json::json!([]);
                assert!(get_lyrics(&st, 1).await.is_err());
                assert!(requests() > before);
                // Online lookup off: no matches.
                crate::db::set_setting(&st.db, "lyrics_online", "false")
                    .await
                    .unwrap();
                assert!(matches!(
                    find_matches(&st, 1).await,
                    Err(AppError::Forbidden)
                ));
            })
            .await;
    }
}
