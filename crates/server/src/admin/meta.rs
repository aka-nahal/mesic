//! Online metadata lookup (MusicBrainz + Cover Art Archive, with iTunes and Deezer as extra
//! sources) for tracks and albums: candidates, a per-field diff, and applying the chosen fields
//! (into the file when writable, else as database overrides). Disabled with the
//! `metadata_online` setting (routes answer 403).
use super::library::{store_tags, TagForm};
use super::{fmt_dur, render, Admin, Ctx, FlashQ, OrFail, PageResult};
use crate::db::setting_bool;
use crate::metadata::{self, Candidate, Query as MbQuery, Source, StoreId};
use crate::scanner;
use crate::state::AppState;
use askama::Template;
use axum::extract::{Path, Query, RawForm, RawQuery, State};
use axum::http::{header, StatusCode};
use axum::response::{IntoResponse, Response};
use mesic_core::Id;
use serde::Deserialize;
use std::path::Path as FsPath;

/// Setting key; default on.
pub(crate) const KEY_ONLINE: &str = "metadata_online";
/// Most tracks looked up in one bulk request (one MusicBrainz request per second each).
pub(crate) const MAX_BULK: usize = 10;
/// Fields that can be applied.
const FIELDS: [(&str, &str); 7] = [
    ("title", "Title"),
    ("artist", "Artist"),
    ("album", "Album"),
    ("track_no", "Track"),
    ("year", "Year"),
    ("genre", "Genre"),
    ("cover", "Cover"),
];

pub(crate) async fn online(st: &AppState) -> bool {
    setting_bool(&st.db, KEY_ONLINE, true).await
}

async fn guard(st: &AppState) -> Result<(), Response> {
    if online(st).await {
        Ok(())
    } else {
        Err((
            StatusCode::FORBIDDEN,
            "Online metadata lookup is turned off in the settings.",
        )
            .into_response())
    }
}

// ---------- track data ----------

#[derive(Clone)]
pub(crate) struct TrackInfo {
    pub id: Id,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub album_id: Id,
    pub track_no: Option<u32>,
    pub disc_no: Option<u32>,
    pub year: Option<u32>,
    pub genre: Option<String>,
    pub duration_ms: i64,
    pub path: String,
    pub cover: Option<String>,
}

type InfoRow = (
    Id,
    String,
    String,
    String,
    Id,
    Option<u32>,
    Option<u32>,
    Option<u32>,
    Option<String>,
    i64,
    String,
    Option<String>,
);

const INFO_SQL: &str = "SELECT t.id, t.title, ar.name, al.title, al.id, t.track_no, t.disc_no, t.year, t.genre, t.duration_ms, t.path, \
    COALESCE(t.cover_id, al.cover_id) FROM tracks t JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id";

fn info(r: InfoRow) -> TrackInfo {
    TrackInfo {
        id: r.0,
        title: r.1,
        artist: r.2,
        album: r.3,
        album_id: r.4,
        track_no: r.5,
        disc_no: r.6,
        year: r.7,
        genre: r.8.filter(|g| !g.trim().is_empty()),
        duration_ms: r.9,
        path: r.10,
        cover: r.11,
    }
}

pub(crate) async fn track_info(st: &AppState, id: Id) -> anyhow::Result<Option<TrackInfo>> {
    let r: Option<InfoRow> = sqlx::query_as(&format!("{INFO_SQL} WHERE t.id = ?"))
        .bind(id)
        .fetch_optional(&st.db)
        .await?;
    Ok(r.map(info))
}

/// Path relative to its library root (for the file name parser).
fn rel_path(st: &AppState, path: &str) -> String {
    let p = FsPath::new(path);
    st.config
        .scan_roots()
        .iter()
        .find_map(|r| p.strip_prefix(r).ok())
        .unwrap_or(p)
        .to_string_lossy()
        .into_owned()
}

fn known(s: &str, placeholder: &str) -> Option<String> {
    let s = s.trim();
    (!s.is_empty() && !s.eq_ignore_ascii_case(placeholder)).then(|| s.to_string())
}

/// Query from the tags; missing parts (placeholder artist/album, title that is just the file
/// name) come from the path.
pub(crate) fn build_query(st: &AppState, t: &TrackInfo) -> MbQuery {
    let g = metadata::parse_path(&rel_path(st, &t.path));
    let stem = FsPath::new(&t.path)
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    let title_from_name = t.title.trim().is_empty() || t.title == stem;
    let artist = known(&t.artist, "Unknown Artist");
    MbQuery {
        title: if title_from_name || artist.is_none() && g.artist.is_some() {
            g.title.clone().unwrap_or_else(|| t.title.clone())
        } else {
            t.title.clone()
        },
        artist: artist.or(g.artist),
        album: known(&t.album, "Unknown Album").or(g.album),
        duration_ms: Some(t.duration_ms).filter(|d| *d > 0),
    }
}

fn opt_num(n: Option<u32>) -> String {
    n.map(|v| v.to_string()).unwrap_or_default()
}

/// Tags after applying `fields` of candidate `c` to track `t`.
fn merged(t: &TrackInfo, c: &Candidate, fields: &[&str]) -> TagForm {
    let has = |k: &str| fields.contains(&k);
    TagForm {
        title: if has("title") {
            c.title.clone()
        } else {
            t.title.clone()
        },
        artist: if has("artist") {
            c.artist.clone()
        } else {
            t.artist.clone()
        },
        album: match (&c.album, has("album")) {
            (Some(a), true) => a.clone(),
            _ => t.album.clone(),
        },
        track_no: opt_num(if has("track_no") {
            c.track_no.or(t.track_no)
        } else {
            t.track_no
        }),
        year: opt_num(if has("year") {
            c.year.or(t.year)
        } else {
            t.year
        }),
        genre: if has("genre") {
            c.genre.clone().or_else(|| t.genre.clone())
        } else {
            t.genre.clone()
        }
        .unwrap_or_default(),
    }
}

/// Cover for a cover key (see [`metadata::is_cover_key`]), cached in DATA_DIR/meta-covers
/// (misses remembered for a day).
pub(crate) async fn cover_bytes(st: &AppState, mbid: &str) -> anyhow::Result<Option<Vec<u8>>> {
    anyhow::ensure!(metadata::is_cover_key(mbid), "invalid cover id");
    let dir = st.config.data_dir.join("meta-covers");
    let file = dir.join(mbid);
    let none = dir.join(format!("{mbid}.none"));
    if let Ok(b) = tokio::fs::read(&file).await {
        return Ok(Some(b));
    }
    let fresh_miss = tokio::fs::metadata(&none)
        .await
        .ok()
        .and_then(|m| m.modified().ok())
        .and_then(|t| t.elapsed().ok())
        .is_some_and(|age| age.as_secs() < 86_400);
    if fresh_miss {
        return Ok(None);
    }
    let got = st.meta.front_cover(&st.http, mbid).await?;
    tokio::fs::create_dir_all(&dir).await?;
    match &got {
        Some(b) => {
            let tmp = dir.join(format!("{mbid}.tmp-{}", crate::auth::random_token(6)));
            tokio::fs::write(&tmp, b).await?;
            tokio::fs::rename(&tmp, &file).await?;
        }
        None => tokio::fs::write(&none, b"").await?,
    }
    Ok(got)
}

async fn has_cover(st: &AppState, key: &str) -> bool {
    match cover_bytes(st, key).await {
        Ok(b) => b.is_some(),
        Err(e) => {
            tracing::warn!("cover art {key}: {e:#}");
            false
        }
    }
}

/// Cover key for a candidate: its own cover (Cover Art Archive for MusicBrainz), else the
/// official artwork of the same album on iTunes, then Deezer.
pub(crate) async fn best_cover(st: &AppState, c: &Candidate) -> Option<String> {
    if let Some(k) = c.cover_key() {
        if has_cover(st, &k).await {
            return Some(k);
        }
    }
    for src in [Source::ITunes, Source::Deezer] {
        if src == c.source {
            continue;
        }
        match st.meta.store_cover(&st.http, c, src).await {
            Ok(Some(k)) if has_cover(st, &k).await => return Some(k),
            Ok(_) => {}
            Err(e) => tracing::warn!("{} cover search: {e:#}", src.label()),
        }
    }
    None
}

/// A candidate by its ids (as posted back by the forms): a recording on a MusicBrainz release,
/// or an iTunes/Deezer track.
pub(crate) async fn candidate_by_id(
    st: &AppState,
    rec: &str,
    rel: &str,
) -> anyhow::Result<Option<Candidate>> {
    if metadata::is_mbid(rec) && metadata::is_mbid(rel) {
        Ok(st.meta.release(&st.http, rel).await?.candidate_for(rec))
    } else if matches!(
        StoreId::parse(rec),
        Some(StoreId::ITunes(_) | StoreId::Deezer(_))
    ) {
        st.meta.store_track(&st.http, rec).await
    } else {
        anyhow::bail!("choose a candidate first")
    }
}

/// Exact data for a chosen search candidate: genres, track number and album artist from a
/// MusicBrainz release lookup; track number and date from Deezer's track lookup. (iTunes
/// search results are already complete.)
async fn exact(st: &AppState, c: &Candidate) -> Candidate {
    let found = match (c.source, &c.release_id) {
        (Source::MusicBrainz, Some(r)) => candidate_by_id(st, &c.recording_id, r).await,
        (Source::Deezer, _) => candidate_by_id(st, &c.recording_id, "").await,
        _ => Ok(None),
    };
    match found {
        Ok(Some(x)) => x,
        Ok(None) => c.clone(),
        Err(e) => {
            tracing::warn!("{} lookup {}: {e:#}", c.source.label(), c.recording_id);
            c.clone()
        }
    }
}

/// Applies the chosen fields (and cover) of `c` to the track; returns the user message.
pub(crate) async fn apply_candidate(
    st: &AppState,
    t: &TrackInfo,
    c: &Candidate,
    fields: &[&str],
) -> anyhow::Result<String> {
    let tags = merged(t, c, fields)
        .validate()
        .map_err(|m| anyhow::anyhow!("{m}"))?;
    let mut note = "";
    let cover = if fields.contains(&"cover") {
        let b = match best_cover(st, c).await {
            Some(k) => cover_bytes(st, &k).await.unwrap_or_else(|e| {
                tracing::warn!("cover art for {k}: {e:#}");
                None
            }),
            None => None,
        };
        if b.is_none() {
            note = " No cover art was found for this release.";
        }
        b
    } else {
        None
    };
    let msg = store_tags(st, t.id, &tags, cover)
        .await?
        .ok_or_else(|| anyhow::anyhow!("track not found"))?;
    Ok(format!("{msg}{note}"))
}

fn form_fields(body: &[u8]) -> Vec<(String, String)> {
    form_urlencoded::parse(body).into_owned().collect()
}

fn get<'a>(f: &'a [(String, String)], k: &str) -> &'a str {
    f.iter()
        .find(|(n, _)| n == k)
        .map(|(_, v)| v.as_str())
        .unwrap_or("")
}

fn all<'a>(f: &'a [(String, String)], k: &str) -> Vec<&'a str> {
    f.iter()
        .filter(|(n, _)| n == k)
        .map(|(_, v)| v.as_str())
        .collect()
}

/// Applied field names from a form (only known ones).
fn chosen(f: &[(String, String)]) -> Vec<&'static str> {
    let picked = all(f, "field");
    FIELDS
        .iter()
        .map(|(k, _)| *k)
        .filter(|k| picked.contains(k))
        .collect()
}

// ---------- views ----------

pub(crate) struct CandRow {
    pub title: String,
    pub artist: String,
    pub album: String,
    pub year: String,
    pub no: String,
    pub genre: String,
    pub length: String,
    pub score: String,
    pub source: &'static str,
    pub cover: String,
    pub href: String,
    pub on: bool,
    /// The candidate's length is within 3 s of the file's.
    pub len_ok: bool,
    /// ok | warn | bad, for the score meter.
    pub level: &'static str,
}

/// Meter colour for a match score (0-100).
fn level(score: f64) -> &'static str {
    if score >= metadata::GOOD_RANK {
        "ok"
    } else if score >= 50.0 {
        "warn"
    } else {
        "bad"
    }
}

pub(crate) struct FieldRow {
    pub key: &'static str,
    pub label: &'static str,
    pub current: String,
    pub new: String,
    pub changed: bool,
}

fn field_rows(t: &TrackInfo, c: &Candidate) -> Vec<FieldRow> {
    let all: Vec<&str> = FIELDS.iter().map(|f| f.0).collect();
    let after = merged(t, c, &all);
    let before = [
        t.title.clone(),
        t.artist.clone(),
        t.album.clone(),
        opt_num(t.track_no),
        opt_num(t.year),
        t.genre.clone().unwrap_or_default(),
    ];
    let new = [
        after.title,
        after.artist,
        after.album,
        after.track_no,
        after.year,
        after.genre,
    ];
    FIELDS[..6]
        .iter()
        .zip(before.into_iter().zip(new))
        .map(|((key, label), (current, new))| FieldRow {
            key,
            label,
            changed: current != new,
            current,
            new,
        })
        .collect()
}

#[derive(Template)]
#[template(path = "admin/lookup.html")]
struct LookupPage {
    c: Ctx,
    t: TrackInfo,
    duration: String,
    q_title: String,
    q_artist: String,
    q_album: String,
    error: Option<String>,
    cands: Vec<CandRow>,
    picked: Option<Candidate>,
    rows: Vec<FieldRow>,
    new_cover: Option<String>,
}

#[derive(Deserialize, Default)]
pub(crate) struct LookupQ {
    #[serde(default)]
    title: String,
    #[serde(default)]
    artist: String,
    #[serde(default)]
    album: String,
    #[serde(default)]
    rec: String,
    #[serde(default)]
    rel: String,
}

fn non_empty(s: &str) -> Option<String> {
    Some(s.trim().to_string()).filter(|s| !s.is_empty())
}

/// `GET /admin/meta/track/{id}`: candidates for one track and a diff for the chosen one.
pub(crate) async fn track(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    Query(q): Query<LookupQ>,
) -> PageResult {
    guard(&st).await?;
    let t = track_info(&st, id)
        .await
        .or_fail()?
        .ok_or_else(|| StatusCode::NOT_FOUND.into_response())?;
    let mut mq = build_query(&st, &t);
    if let Some(title) = non_empty(&q.title) {
        mq.title = title;
        mq.artist = non_empty(&q.artist);
        mq.album = non_empty(&q.album);
    }
    let mut error = None;
    let cands = if mq.title.trim().is_empty() {
        error = Some("Nothing to search for: the track has no title.".to_string());
        Vec::new()
    } else {
        let (c, errors) = st.meta.search_all(&st.http, &mq).await;
        if !errors.is_empty() {
            error = Some(errors.join(" "));
        }
        c
    };
    if error.is_none() && cands.is_empty() {
        error = Some("No matches found. Try editing the search above.".into());
    }
    // Chosen candidate: from the query, else the best one.
    let pick = cands
        .iter()
        .find(|c| c.recording_id == q.rec && c.release_id.as_deref().unwrap_or("") == q.rel)
        .or(cands.first())
        .cloned();
    let picked = match &pick {
        Some(c) => Some(exact(&st, c).await),
        None => None,
    };
    let new_cover = match &picked {
        Some(c) => best_cover(&st, c).await,
        None => None,
    };
    let base = format!(
        "/admin/meta/track/{id}?title={}&artist={}&album={}",
        super::enc(&mq.title),
        super::enc(mq.artist.as_deref().unwrap_or("")),
        super::enc(mq.album.as_deref().unwrap_or(""))
    );
    let cand_rows = cands
        .iter()
        .map(|c| CandRow {
            title: c.title.clone(),
            artist: c.artist.clone(),
            album: c.album.clone().unwrap_or_default(),
            year: opt_num(c.year),
            no: opt_num(c.track_no),
            genre: c.genre.clone().unwrap_or_default(),
            length: c.length_ms.map(fmt_dur).unwrap_or_default(),
            score: format!("{:.0}", c.rank.clamp(0.0, 100.0)),
            source: c.source.label(),
            cover: c.cover_key().unwrap_or_default(),
            href: format!(
                "{base}&rec={}&rel={}",
                c.recording_id,
                c.release_id.as_deref().unwrap_or("")
            ),
            on: pick
                .as_ref()
                .is_some_and(|p| p.recording_id == c.recording_id && p.release_id == c.release_id),
            level: level(c.rank),
            len_ok: c
                .length_ms
                .is_some_and(|l| t.duration_ms > 0 && (l - t.duration_ms).abs() <= 3000),
        })
        .collect();
    let rows = picked
        .as_ref()
        .map(|c| field_rows(&t, c))
        .unwrap_or_default();
    Ok(render(&LookupPage {
        c: Ctx::new(&st, &a, "library", &FlashQ::default()),
        duration: fmt_dur(t.duration_ms),
        q_title: mq.title,
        q_artist: mq.artist.unwrap_or_default(),
        q_album: mq.album.unwrap_or_default(),
        error,
        cands: cand_rows,
        new_cover,
        picked,
        rows,
        t,
    }))
}

/// `POST /admin/meta/track/{id}/apply`: rec, rel, field (repeated).
pub(crate) async fn apply_track(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    RawForm(body): RawForm,
) -> PageResult {
    guard(&st).await?;
    let f = form_fields(&body);
    let back = format!("/admin/library/track/{id}");
    let fields = chosen(&f);
    if fields.is_empty() {
        return Ok(super::flash(&st, &back, "!No fields were selected."));
    }
    let t = track_info(&st, id)
        .await
        .or_fail()?
        .ok_or_else(|| StatusCode::NOT_FOUND.into_response())?;
    let (rec, rel) = (get(&f, "rec"), get(&f, "rel"));
    if !metadata::is_mbid(rec) && StoreId::parse(rec).is_none() {
        return Ok(super::flash(&st, &back, "!Choose a candidate first."));
    }
    let cand = match candidate_by_id(&st, rec, rel).await {
        Ok(c) => c,
        Err(e) => return Ok(super::flash(&st, &back, &format!("!Lookup failed: {e}"))),
    };
    let Some(cand) = cand else {
        return Ok(super::flash(
            &st,
            &back,
            "!The recording is not on that release.",
        ));
    };
    let msg = match apply_candidate(&st, &t, &cand, &fields).await {
        Ok(m) => m,
        Err(e) => return Ok(super::flash(&st, &back, &format!("!{e}"))),
    };
    tracing::info!(
        "metadata of track {id} applied from {} by {}",
        cand.source.label(),
        a.0.username
    );
    scanner::trigger_scan(&st).await;
    Ok(super::flash(&st, &back, &msg))
}

// ---------- album ----------

pub(crate) struct MatchRow {
    pub track_id: Id,
    pub no: String,
    pub title: String,
    pub duration: String,
    pub rec: String,
    pub new_no: String,
    pub new_title: String,
    pub new_length: String,
    /// The title stays the same (ignoring case).
    pub same: bool,
}

pub(crate) struct RelRow {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub year: String,
    pub tracks: i64,
    pub country: String,
    pub score: i64,
    pub href: String,
    pub on: bool,
    pub level: &'static str,
}

#[derive(Template)]
#[template(path = "admin/lookup_album.html")]
struct AlbumLookupPage {
    c: Ctx,
    album_id: Id,
    album: String,
    artist: String,
    q_album: String,
    q_artist: String,
    error: Option<String>,
    releases: Vec<RelRow>,
    picked: Option<metadata::Release>,
    rows: Vec<MatchRow>,
    fields: Vec<(&'static str, &'static str)>,
    /// Tracks of the local album, and how many the chosen release matches.
    local: usize,
    matched: usize,
    cover: Option<String>,
}

async fn album_tracks(st: &AppState, album_id: Id) -> anyhow::Result<Vec<TrackInfo>> {
    let rows: Vec<InfoRow> = sqlx::query_as(&format!(
        "{INFO_SQL} WHERE t.album_id = ? ORDER BY t.disc_no, t.track_no, t.title"
    ))
    .bind(album_id)
    .fetch_all(&st.db)
    .await?;
    Ok(rows.into_iter().map(info).collect())
}

/// `GET /admin/meta/album/{id}`: release candidates and a track matching table.
pub(crate) async fn album(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    Query(q): Query<LookupQ>,
) -> PageResult {
    guard(&st).await?;
    let tracks = album_tracks(&st, id).await.or_fail()?;
    let Some(first) = tracks.first().cloned() else {
        return Err(StatusCode::NOT_FOUND.into_response());
    };
    let album_artist: String = sqlx::query_scalar(
        "SELECT ar.name FROM albums al JOIN artists ar ON ar.id = al.artist_id WHERE al.id = ?",
    )
    .bind(id)
    .fetch_one(&st.db)
    .await
    .or_fail()?;
    let g = metadata::parse_path(&rel_path(&st, &first.path));
    let q_album = non_empty(&q.album)
        .or_else(|| known(&first.album, "Unknown Album"))
        .or(g.album);
    let q_artist = if non_empty(&q.album).is_some() {
        non_empty(&q.artist)
    } else {
        known(&album_artist, "Unknown Artist")
            .filter(|a| !a.eq_ignore_ascii_case("Various Artists"))
            .or(g.artist)
    };
    let mut error = None;
    let hits = match &q_album {
        None => {
            error = Some("The album has no name to search for: enter one below.".to_string());
            Vec::new()
        }
        Some(al) => match st
            .meta
            .search_releases(&st.http, al, q_artist.as_deref(), tracks.len())
            .await
        {
            Ok(h) => h,
            Err(e) => {
                error = Some(format!("MusicBrainz lookup failed: {e}"));
                Vec::new()
            }
        },
    };
    if error.is_none() && hits.is_empty() {
        error = Some("No releases found. Try editing the search above.".into());
    }
    let pick = hits
        .iter()
        .find(|h| h.id == q.rel)
        .or(hits.first())
        .cloned();
    let picked = match &pick {
        Some(h) => match st.meta.release(&st.http, &h.id).await {
            Ok(r) => Some(r),
            Err(e) => {
                error = Some(format!("MusicBrainz lookup failed: {e}"));
                None
            }
        },
        None => None,
    };
    let base = format!(
        "/admin/meta/album/{id}?album={}&artist={}",
        super::enc(q_album.as_deref().unwrap_or("")),
        super::enc(q_artist.as_deref().unwrap_or(""))
    );
    let mut rows = Vec::new();
    if let Some(r) = &picked {
        let local: Vec<_> = tracks
            .iter()
            .map(|t| (t.disc_no, t.track_no, t.title.clone(), t.duration_ms))
            .collect();
        for (t, m) in tracks.iter().zip(r.match_tracks(&local)) {
            let rt = m.map(|j| &r.tracks[j]);
            rows.push(MatchRow {
                track_id: t.id,
                no: opt_num(t.track_no),
                title: t.title.clone(),
                duration: fmt_dur(t.duration_ms),
                rec: rt.map(|x| x.recording_id.clone()).unwrap_or_default(),
                new_no: rt
                    .map(|x| {
                        if r.tracks.iter().any(|y| y.disc > 1) {
                            format!("{}-{}", x.disc, x.no)
                        } else {
                            x.no.to_string()
                        }
                    })
                    .unwrap_or_default(),
                same: rt.is_some_and(|x| x.title.to_lowercase() == t.title.to_lowercase()),
                new_title: rt.map(|x| x.title.clone()).unwrap_or_default(),
                new_length: rt
                    .and_then(|x| x.length_ms)
                    .map(fmt_dur)
                    .unwrap_or_default(),
            });
        }
    }
    Ok(render(&AlbumLookupPage {
        c: Ctx::new(&st, &a, "library", &FlashQ::default()),
        album_id: id,
        album: first.album.clone(),
        artist: album_artist,
        q_album: q_album.unwrap_or_default(),
        q_artist: q_artist.unwrap_or_default(),
        error,
        releases: hits
            .iter()
            .map(|h| RelRow {
                id: h.id.clone(),
                title: h.title.clone(),
                artist: h.artist.clone(),
                year: opt_num(h.year),
                tracks: h.track_count,
                country: h.country.clone(),
                score: h.score,
                href: format!("{base}&rel={}", h.id),
                level: level(h.score as f64),
                on: pick.as_ref().is_some_and(|p| p.id == h.id),
            })
            .collect(),
        picked,
        local: tracks.len(),
        matched: rows.iter().filter(|r| !r.rec.is_empty()).count(),
        cover: first.cover.clone(),
        rows,
        fields: FIELDS.to_vec(),
    }))
}

/// `POST /admin/meta/album/{id}/apply`: rel, pair ("track id:recording id", repeated), field.
pub(crate) async fn apply_album(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    RawForm(body): RawForm,
) -> PageResult {
    guard(&st).await?;
    let f = form_fields(&body);
    let back = format!("/admin/library/album/{id}");
    let fields = chosen(&f);
    let rel = get(&f, "rel");
    if fields.is_empty() || !metadata::is_mbid(rel) {
        return Ok(super::flash(
            &st,
            &back,
            "!Choose a release and at least one field.",
        ));
    }
    let release = match st.meta.release(&st.http, rel).await {
        Ok(r) => r,
        Err(e) => {
            return Ok(super::flash(
                &st,
                &back,
                &format!("!MusicBrainz lookup failed: {e}"),
            ))
        }
    };
    let (mut ok, mut failed, mut first) = (0, 0, None);
    for pair in all(&f, "pair") {
        let Some((tid, rec)) = pair.split_once(':') else {
            continue;
        };
        let Ok(tid) = tid.parse::<Id>() else { continue };
        let (Some(t), Some(c)) = (
            track_info(&st, tid).await.or_fail()?,
            release.candidate_for(rec),
        ) else {
            failed += 1;
            continue;
        };
        match apply_candidate(&st, &t, &c, &fields).await {
            Ok(_) => {
                ok += 1;
                first.get_or_insert(tid);
            }
            Err(e) => {
                tracing::warn!("apply metadata to track {tid}: {e:#}");
                failed += 1;
            }
        }
    }
    tracing::info!(
        "album {id}: metadata applied to {ok} tracks from MusicBrainz by {}",
        a.0.username
    );
    scanner::trigger_scan(&st).await;
    // The album may have been renamed (a new album row): follow the first track.
    let dest = match first {
        Some(tid) => track_info(&st, tid)
            .await
            .or_fail()?
            .map(|t| format!("/admin/library/album/{}", t.album_id))
            .unwrap_or(back),
        None => back,
    };
    let msg = if failed > 0 {
        format!("!Updated {ok} tracks; {failed} could not be updated (see the logs).")
    } else {
        format!("Updated {ok} tracks from MusicBrainz.")
    };
    Ok(super::flash(&st, &dest, &msg))
}

// ---------- bulk (selected tracks) ----------

pub(crate) struct BulkRow {
    pub track_id: Id,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub pick: String,
    pub good: bool,
    pub new_title: String,
    pub new_artist: String,
    pub new_album: String,
    pub new_year: String,
    pub score: String,
    pub source: &'static str,
    pub level: &'static str,
    pub cover: Option<String>,
}

#[derive(Template)]
#[template(path = "admin/lookup_tracks.html")]
struct BulkPage {
    c: Ctx,
    rows: Vec<BulkRow>,
    skipped: usize,
    fields: Vec<(&'static str, &'static str)>,
}

/// `GET /admin/meta/tracks?id=..&id=..`: best candidate for each selected track.
pub(crate) async fn tracks(
    State(st): State<AppState>,
    a: Admin,
    RawQuery(raw): RawQuery,
) -> PageResult {
    guard(&st).await?;
    let f = form_fields(raw.unwrap_or_default().as_bytes());
    let mut ids: Vec<Id> = all(&f, "id")
        .iter()
        .filter_map(|v| v.parse().ok())
        .collect();
    ids.dedup();
    let skipped = ids.len().saturating_sub(MAX_BULK);
    ids.truncate(MAX_BULK);
    let mut rows = Vec::new();
    for id in ids {
        let Some(t) = track_info(&st, id).await.or_fail()? else {
            continue;
        };
        let q = build_query(&st, &t);
        let mut found = st
            .meta
            .search_recordings(&st.http, &q)
            .await
            .unwrap_or_else(|e| {
                tracing::warn!("musicbrainz search: {e:#}");
                Vec::new()
            });
        // The stores (slower rate limits) only when MusicBrainz has no good match.
        if found.first().is_none_or(|c| c.rank < metadata::GOOD_RANK) {
            found.extend(st.meta.search_stores(&st.http, &q).await.0);
            found = metadata::merge(found);
        }
        let best = found.into_iter().next();
        rows.push(BulkRow {
            level: best.as_ref().map_or("bad", |c| level(c.rank)),
            cover: t.cover.clone(),
            track_id: t.id,
            title: t.title,
            artist: t.artist,
            album: t.album,
            good: best.as_ref().is_some_and(|c| c.rank >= metadata::GOOD_RANK),
            source: best.as_ref().map(|c| c.source.label()).unwrap_or_default(),
            pick: best
                .as_ref()
                .map(|c| {
                    format!(
                        "{}:{}:{}",
                        id,
                        c.recording_id,
                        c.release_id.as_deref().unwrap_or("")
                    )
                })
                .unwrap_or_default(),
            new_title: best.as_ref().map(|c| c.title.clone()).unwrap_or_default(),
            new_artist: best.as_ref().map(|c| c.artist.clone()).unwrap_or_default(),
            new_album: best
                .as_ref()
                .and_then(|c| c.album.clone())
                .unwrap_or_default(),
            new_year: best.as_ref().map(|c| opt_num(c.year)).unwrap_or_default(),
            score: best
                .as_ref()
                .map(|c| format!("{:.0}", c.rank.clamp(0.0, 100.0)))
                .unwrap_or_default(),
        });
    }
    Ok(render(&BulkPage {
        c: Ctx::new(&st, &a, "library", &FlashQ::default()),
        rows,
        skipped,
        fields: FIELDS.to_vec(),
    }))
}

/// `POST /admin/meta/tracks/apply`: pick ("track:recording:release", repeated), field.
pub(crate) async fn apply_tracks(
    State(st): State<AppState>,
    a: Admin,
    RawForm(body): RawForm,
) -> PageResult {
    guard(&st).await?;
    let f = form_fields(&body);
    let back = "/admin/library?missing=1";
    let fields = chosen(&f);
    if fields.is_empty() {
        return Ok(super::flash(&st, back, "!No fields were selected."));
    }
    let (mut ok, mut failed) = (0, 0);
    for pick in all(&f, "pick").into_iter().take(MAX_BULK) {
        let mut it = pick.splitn(3, ':');
        let (Some(tid), Some(rec), Some(rel)) = (it.next(), it.next(), it.next()) else {
            continue;
        };
        let Ok(tid) = tid.parse::<Id>() else { continue };
        let res = async {
            let t = track_info(&st, tid)
                .await?
                .ok_or_else(|| anyhow::anyhow!("track not found"))?;
            let c = candidate_by_id(&st, rec, rel)
                .await?
                .ok_or_else(|| anyhow::anyhow!("recording not on release"))?;
            apply_candidate(&st, &t, &c, &fields).await
        }
        .await;
        match res {
            Ok(_) => ok += 1,
            Err(e) => {
                tracing::warn!("apply metadata to track {tid}: {e:#}");
                failed += 1;
            }
        }
    }
    tracing::info!(
        "metadata applied to {ok} tracks from online lookups by {}",
        a.0.username
    );
    scanner::trigger_scan(&st).await;
    let msg = if failed > 0 {
        format!("!Updated {ok} tracks; {failed} could not be updated (see the logs).")
    } else {
        format!("Updated {ok} tracks.")
    };
    Ok(super::flash(&st, back, &msg))
}

// ---------- cover proxy ----------

const PLACEHOLDER: &str = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 40 40\">\
<rect width=\"40\" height=\"40\" fill=\"#1c2027\"/><circle cx=\"20\" cy=\"20\" r=\"9\" fill=\"none\" \
stroke=\"#3a404b\" stroke-width=\"2\"/><circle cx=\"20\" cy=\"20\" r=\"2\" fill=\"#3a404b\"/></svg>";

#[derive(Deserialize)]
pub(crate) struct CoverQ {
    #[serde(default, alias = "mbid")]
    key: String,
}

/// `GET /admin/meta/cover?key=<cover key>`: a release's front cover (Cover Art Archive) or
/// iTunes/Deezer artwork, fetched server-side (the admin CSP only allows same-origin images)
/// and cached in DATA_DIR/meta-covers. `mbid=` is accepted too.
pub(crate) async fn cover(
    State(st): State<AppState>,
    _a: Admin,
    Query(q): Query<CoverQ>,
) -> Response {
    if let Err(r) = guard(&st).await {
        return r;
    }
    if !metadata::is_cover_key(&q.key) {
        return (StatusCode::BAD_REQUEST, "invalid id").into_response();
    }
    match cover_bytes(&st, &q.key).await {
        Ok(Some(b)) => {
            let ct = match image::guess_format(&b) {
                Ok(image::ImageFormat::Png) => "image/png",
                Ok(image::ImageFormat::Gif) => "image/gif",
                Ok(image::ImageFormat::WebP) => "image/webp",
                _ => "image/jpeg",
            };
            (
                [
                    (header::CONTENT_TYPE, ct),
                    (header::CACHE_CONTROL, "private, max-age=86400"),
                ],
                b,
            )
                .into_response()
        }
        // No cover art: a neutral placeholder (a broken image would look like an error).
        Ok(None) => (
            [
                (header::CONTENT_TYPE, "image/svg+xml"),
                (header::CACHE_CONTROL, "private, max-age=3600"),
            ],
            PLACEHOLDER,
        )
            .into_response(),
        Err(e) => {
            tracing::warn!("cover art {}: {e:#}", q.key);
            StatusCode::BAD_GATEWAY.into_response()
        }
    }
}
