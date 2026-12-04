//! Recommendations: song/artist/album radio, autoplay, Daily Mix 1-6, Discover Weekly,
//! smart shuffle and the home feed's "Made for you", plus the bliss audio-analysis job.
//!
//! Similar songs = nearest bliss vectors, blended with same artist/genre/year/album bonuses,
//! co-listen counts (tracks any user played within 30 min of a seed), likes, the user's plays
//! and skips (skip in the first 30 s is negative; tracks early-skipped more often than played
//! through are never recommended to that user). Tracks without vectors fall back to the
//! metadata + co-listen part, so everything works before analysis finishes.
//!
//! Admin panel API (job control): [`status`], [`pause`], [`resume`], [`set_workers`], [`wake`];
//! radio mix weights: [`weights`], [`set_weights`]; autoplay default: [`autoplay_default`],
//! [`set_autoplay_default`].
mod analysis;
pub mod engine;
#[cfg(test)]
mod tests;

pub use analysis::{
    analyze_cli, analyze_file, is_transient, pause, resume, retry_failed, set_workers, status,
    wake, MAX_WORKERS,
};

use crate::api::{track_row, TRACK_SELECT};
use crate::auth::AuthUser;
use crate::db::{now, set_setting, setting};
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use axum::extract::{Path, Query, State};
use axum::Json;
use engine::{Caps, Index, Mode, PlayStat, Profile, Rng, Signals};
use futures_util::TryStreamExt;
use mesic_core::{HomeItem, Id, Mix, ShuffleItem, Track};
use serde::{Deserialize, Serialize};
use sqlx::Row;
use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use utoipa::{IntoParams, ToSchema};
use utoipa_axum::{router::OpenApiRouter, routes};

/// Job control and the shared similarity index (a field of `AppState`).
pub struct Control {
    paused: AtomicBool,
    workers: AtomicUsize,
    in_flight: AtomicUsize,
    analyzed: AtomicU64,
    total: AtomicU64,
    failed: AtomicU64,
    wake: tokio::sync::Notify,
    started: AtomicBool,
    /// Analyse inside this process instead of in a `mesic-server analyze-audio` child (tests).
    pub(crate) in_process: AtomicBool,
    /// Index + last use. Kept between requests (radio bursts would otherwise reload it from
    /// SQLite every call) but rebuilt when the library/analysis changes and dropped after
    /// 10 idle minutes, so idle RSS doesn't carry ~15 MB per 100k tracks.
    index: Mutex<Option<(Arc<Index>, Instant)>>,
}

impl Default for Control {
    fn default() -> Self {
        Control {
            paused: AtomicBool::new(false),
            workers: AtomicUsize::new(analysis::env_workers()),
            in_flight: AtomicUsize::new(0),
            analyzed: AtomicU64::new(0),
            total: AtomicU64::new(0),
            failed: AtomicU64::new(0),
            wake: tokio::sync::Notify::new(),
            started: AtomicBool::new(false),
            in_process: AtomicBool::new(false),
            index: Mutex::new(None),
        }
    }
}

impl Control {
    fn drop_index(&self) {
        self.index.lock().unwrap().take();
    }
    fn drop_index_if_idle(&self, idle: Duration) -> bool {
        let mut g = self.index.lock().unwrap();
        if g.as_ref().is_some_and(|(_, used)| used.elapsed() > idle) {
            *g = None;
            return true;
        }
        false
    }
}

/// Starts the analysis job and the nightly mix refresh. Call once at startup.
pub fn spawn(st: &AppState) {
    if st.analysis.started.swap(true, Ordering::SeqCst) {
        return;
    }
    tokio::spawn(analysis::run(st.clone()));
    tokio::spawn(mix_scheduler(st.clone()));
}

// ---------- weights ----------

/// Blend weights (admin "radio mix weights"; JSON in setting `recommend_weights`).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct Weights {
    /// Sound similarity (bliss vector distance), 0..1 per track.
    pub sound: f32,
    pub artist: f32,
    pub genre: f32,
    /// Year within 10 years, linear.
    pub year: f32,
    pub album: f32,
    pub colisten: f32,
    pub like: f32,
    /// Familiarity bonus in radio (penalty per play in Discover).
    pub plays: f32,
    /// Penalty scaled by the share of skipped plays.
    pub skip: f32,
    /// Sound score assumed for tracks not analysed yet.
    pub unanalyzed: f32,
    /// Random noise added in radio/autoplay so repeated radios differ.
    pub jitter: f32,
}

impl Default for Weights {
    fn default() -> Self {
        Weights {
            sound: 1.0,
            artist: 0.3,
            genre: 0.45,
            year: 0.15,
            album: 0.05,
            colisten: 0.3,
            like: 0.15,
            plays: 0.05,
            skip: 0.6,
            unanalyzed: 0.2,
            jitter: 0.05,
        }
    }
}

const KEY_WEIGHTS: &str = "recommend_weights";

pub async fn weights(st: &AppState) -> Weights {
    setting(&st.db, KEY_WEIGHTS)
        .await
        .and_then(|v| serde_json::from_str(&v).ok())
        .unwrap_or_default()
}

pub async fn set_weights(st: &AppState, w: &Weights) -> anyhow::Result<()> {
    set_setting(&st.db, KEY_WEIGHTS, &serde_json::to_string(w)?).await?;
    Ok(())
}

const KEY_AUTOPLAY: &str = "autoplay_default";

/// Whether apps start with autoplay (continue with similar songs when the queue ends) on.
pub async fn autoplay_default(st: &AppState) -> bool {
    crate::db::setting_bool(&st.db, KEY_AUTOPLAY, true).await
}

pub async fn set_autoplay_default(st: &AppState, on: bool) -> sqlx::Result<()> {
    set_setting(&st.db, KEY_AUTOPLAY, if on { "true" } else { "false" }).await
}

// ---------- data loading ----------

/// The shared index, rebuilt when tracks or analysis rows changed.
async fn index(st: &AppState) -> AppResult<Arc<Index>> {
    let fp: (i64, i64, i64) = sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM tracks), (SELECT COALESCE(MAX(updated_at), 0) FROM tracks), \
         (SELECT COUNT(*) FROM analysis)",
    )
    .fetch_one(&st.db)
    .await?;
    {
        let mut g = st.analysis.index.lock().unwrap();
        if let Some((ix, used)) = g.as_mut() {
            // While the job runs the analysis count moves every few seconds; reuse for a minute.
            let fresh = ix.fingerprint == fp
                || (ix.fingerprint.0 == fp.0
                    && ix.fingerprint.1 == fp.1
                    && ix.built.elapsed() < Duration::from_secs(60));
            if fresh {
                *used = Instant::now();
                return Ok(ix.clone());
            }
        }
    }
    let mut ix = Index::new(fp);
    let mut rows = sqlx::query(
        "SELECT t.id, t.artist_id, t.album_id, t.genre, t.year, a.vector FROM tracks t \
         LEFT JOIN analysis a ON a.track_id = t.id ORDER BY t.id",
    )
    .fetch(&st.db);
    while let Some(r) = rows.try_next().await? {
        ix.push(
            r.get(0),
            r.get(1),
            r.get(2),
            r.get::<Option<String>, _>(3).as_deref(),
            r.get(4),
            r.get::<Option<Vec<u8>>, _>(5).as_deref(),
        );
    }
    drop(rows);
    ix.finish();
    let ix = Arc::new(ix);
    *st.analysis.index.lock().unwrap() = Some((ix.clone(), Instant::now()));
    Ok(ix)
}

/// The user's plays and likes, plus co-listen counts for `seeds`.
async fn signals(st: &AppState, user: Id, seeds: &[Id]) -> AppResult<Signals> {
    let mut sig = Signals::default();
    let rows: Vec<(Id, i64, i64, i64)> = sqlx::query_as(
        "SELECT track_id, SUM(skipped = 0), SUM(skipped = 1 AND listened_ms < 30000), \
         SUM(skipped = 1 AND listened_ms >= 30000) FROM plays WHERE user_id = ? GROUP BY track_id",
    )
    .bind(user)
    .fetch_all(&st.db)
    .await?;
    for (id, full, early, late) in rows {
        sig.plays.insert(
            id,
            PlayStat {
                full: full as u32,
                early_skips: early as u32,
                late_skips: late as u32,
            },
        );
    }
    sig.likes = sqlx::query_scalar::<_, Id>("SELECT track_id FROM likes WHERE user_id = ?")
        .bind(user)
        .fetch_all(&st.db)
        .await?
        .into_iter()
        .collect();
    if !seeds.is_empty() {
        let seeds: Vec<Id> = seeds.iter().take(50).copied().collect();
        // Any user's recent full plays of the seeds, then what the same user played within 30 min.
        let rows: Vec<(Id, i64)> = sqlx::query_as(
            "SELECT p2.track_id, COUNT(*) FROM \
               (SELECT user_id, track_id, played_at FROM plays WHERE skipped = 0 \
                AND track_id IN (SELECT value FROM json_each(?1)) ORDER BY played_at DESC LIMIT 500) p1 \
             JOIN plays p2 ON p2.user_id = p1.user_id AND p2.played_at BETWEEN p1.played_at - 1800 AND p1.played_at + 1800 \
               AND p2.track_id <> p1.track_id AND p2.skipped = 0 \
             GROUP BY p2.track_id ORDER BY 2 DESC LIMIT 500",
        )
        .bind(serde_json::to_string(&seeds)?)
        .fetch_all(&st.db)
        .await?;
        sig.colisten = rows.into_iter().map(|(id, c)| (id, c as u32)).collect();
    }
    Ok(sig)
}

/// Full `Track`s for `ids`, in that order (unknown ids dropped).
pub async fn load_tracks(st: &AppState, user: Id, ids: &[Id]) -> AppResult<Vec<Track>> {
    if ids.is_empty() {
        return Ok(vec![]);
    }
    let rows = sqlx::query(&format!(
        "{TRACK_SELECT} WHERE t.id IN (SELECT value FROM json_each(?2))"
    ))
    .bind(user)
    .bind(serde_json::to_string(ids)?)
    .fetch_all(&st.db)
    .await?;
    let mut by_id: HashMap<Id, Track> = rows
        .iter()
        .map(|r| {
            let t = track_row(r);
            (t.id, t)
        })
        .collect();
    Ok(ids.iter().filter_map(|id| by_id.remove(id)).collect())
}

async fn blocking<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> AppResult<T> {
    Ok(tokio::task::spawn_blocking(f).await?)
}

// ---------- radio / autoplay ----------

#[derive(Debug, Clone, Copy)]
pub enum Seed {
    Track(Id),
    Artist(Id),
    Album(Id),
}

/// Radio track ids: never the seed track (or the seed album's tracks), never `exclude`,
/// never tracks this user early-skipped; no repeats.
pub async fn radio_ids(
    st: &AppState,
    user: Id,
    seed: Seed,
    limit: usize,
    exclude: &[Id],
) -> AppResult<Vec<Id>> {
    let ix = index(st).await?;
    let w = weights(st).await;
    let mut excl: HashSet<Id> = exclude.iter().copied().collect();
    let positions: Vec<usize> = match seed {
        Seed::Track(id) => ix.idx(id).into_iter().collect(),
        Seed::Artist(a) => (0..ix.len()).filter(|&i| ix.artist[i] == a).collect(),
        Seed::Album(a) => (0..ix.len()).filter(|&i| ix.album[i] == a).collect(),
    };
    if positions.is_empty() {
        return Err(AppError::NotFound);
    }
    let seed_ids: Vec<Id> = positions.iter().map(|&i| ix.ids[i]).collect();
    let sig = signals(st, user, &seed_ids).await?;
    let mut caps = Caps {
        per_artist: (limit / 4).max(3),
        per_album: (limit / 6).max(3),
        artist_override: None,
    };
    match seed {
        Seed::Artist(a) => caps.artist_override = Some((a, (limit / 3).max(3))),
        _ => excl.extend(seed_ids.iter().copied()),
    }
    blocking(move || {
        let profile = Profile {
            seeds: positions
                .iter()
                .map(|&i| {
                    let full = sig.plays.get(&ix.ids[i]).map_or(0, |p| p.full);
                    (i, 1.0 + (1.0 + full as f32).ln())
                })
                .collect(),
        };
        let scored = engine::score(&ix, &profile, &sig, &w, Mode::Radio, &excl);
        let picked = engine::pick(&ix, scored, limit, &caps, w.jitter, &mut Rng::from_time());
        picked.into_iter().map(|i| ix.ids[i]).collect()
    })
    .await
}

/// Tracks to continue with after `recent` (most recent last), excluding them and anything
/// this user played in the last 3 hours.
pub async fn autoplay_ids(
    st: &AppState,
    user: Id,
    recent: &[Id],
    limit: usize,
    exclude: &[Id],
) -> AppResult<Vec<Id>> {
    let ix = index(st).await?;
    let w = weights(st).await;
    let recent: Vec<Id> = recent.iter().rev().take(10).rev().copied().collect();
    let mut seeds: Vec<(usize, f32)> = recent
        .iter()
        .rev()
        .enumerate()
        .filter_map(|(age, id)| ix.idx(*id).map(|i| (i, 0.6f32.powi(age as i32))))
        .collect();
    let mut excl: HashSet<Id> = exclude.iter().chain(&recent).copied().collect();
    excl.extend(
        sqlx::query_scalar::<_, Id>(
            "SELECT DISTINCT track_id FROM plays WHERE user_id = ? AND played_at > ?",
        )
        .bind(user)
        .bind(now() - 3 * 3600)
        .fetch_all(&st.db)
        .await?,
    );
    if seeds.is_empty() {
        // Nothing usable given: continue from the user's recent listening.
        let last: Vec<Id> = sqlx::query_scalar(
            "SELECT track_id FROM plays WHERE user_id = ? AND skipped = 0 ORDER BY played_at DESC LIMIT 10",
        )
        .bind(user)
        .fetch_all(&st.db)
        .await?;
        seeds = last
            .iter()
            .enumerate()
            .filter_map(|(age, id)| ix.idx(*id).map(|i| (i, 0.6f32.powi(age as i32))))
            .collect();
    }
    if seeds.is_empty() {
        return Ok(vec![]);
    }
    let seed_ids: Vec<Id> = seeds.iter().map(|s| ix.ids[s.0]).collect();
    let sig = signals(st, user, &seed_ids).await?;
    blocking(move || {
        let scored = engine::score(&ix, &Profile { seeds }, &sig, &w, Mode::Radio, &excl);
        let caps = Caps {
            per_artist: (limit / 4).max(3),
            per_album: (limit / 6).max(3),
            artist_override: None,
        };
        engine::pick(&ix, scored, limit, &caps, w.jitter, &mut Rng::from_time())
            .into_iter()
            .map(|i| ix.ids[i])
            .collect()
    })
    .await
}

/// Group autoplay: a radio seeded by the members' most played (and liked) tracks, scored
/// with their combined plays/likes/skips. Never returns `exclude`; empty when the members have
/// no listening history (callers fall back to other picks).
pub async fn group_radio_ids(
    st: &AppState,
    members: &[Id],
    exclude: &[Id],
    limit: usize,
) -> AppResult<Vec<Id>> {
    if members.is_empty() || limit == 0 {
        return Ok(vec![]);
    }
    let members_json = serde_json::to_string(members)?;
    let top: Vec<(Id, i64)> = sqlx::query_as(
        "SELECT track_id, SUM(n) FROM ( \
           SELECT track_id, COUNT(*) AS n FROM plays WHERE skipped = 0 \
             AND user_id IN (SELECT value FROM json_each(?1)) GROUP BY track_id \
           UNION ALL SELECT track_id, 1 FROM likes WHERE user_id IN (SELECT value FROM json_each(?1))) \
         GROUP BY track_id ORDER BY 2 DESC LIMIT 50",
    )
    .bind(&members_json)
    .fetch_all(&st.db)
    .await?;
    if top.is_empty() {
        return Ok(vec![]);
    }
    let ix = index(st).await?;
    let w = weights(st).await;
    let seeds: Vec<(usize, f32)> = top
        .iter()
        .filter_map(|(id, n)| ix.idx(*id).map(|i| (i, 1.0 + (1.0 + *n as f32).ln())))
        .collect();
    if seeds.is_empty() {
        return Ok(vec![]);
    }
    let seed_ids: Vec<Id> = seeds.iter().map(|s| ix.ids[s.0]).collect();
    // Combined taste: everyone's plays and likes; co-listens of the seeds (user-independent).
    // A track any one member early-skips more than they finish is banned for the whole group
    // (summing first would let another member's plays outvote that member's skips).
    let mut sig = signals(st, members[0], &seed_ids).await?;
    let mut excl: HashSet<Id> = exclude.iter().copied().collect();
    excl.extend(sig.plays.iter().filter(|p| p.1.banned()).map(|p| *p.0));
    for &m in &members[1..] {
        let other = signals(st, m, &[]).await?;
        excl.extend(other.plays.iter().filter(|p| p.1.banned()).map(|p| *p.0));
        for (id, p) in other.plays {
            let e = sig.plays.entry(id).or_default();
            e.full += p.full;
            e.early_skips += p.early_skips;
            e.late_skips += p.late_skips;
        }
        sig.likes.extend(other.likes);
    }
    // Pick from a slightly larger pool so consecutive single picks vary.
    let pool = limit.max(8);
    blocking(move || {
        let scored = engine::score(&ix, &Profile { seeds }, &sig, &w, Mode::Radio, &excl);
        let caps = Caps {
            per_artist: (pool / 4).max(2),
            per_album: (pool / 6).max(2),
            artist_override: None,
        };
        let mut rng = Rng::from_time();
        let mut ids: Vec<Id> = engine::pick(&ix, scored, pool, &caps, w.jitter, &mut rng)
            .into_iter()
            .map(|i| ix.ids[i])
            .collect();
        rng.shuffle(&mut ids);
        ids.truncate(limit);
        ids
    })
    .await
}

fn id_list(s: &Option<String>) -> Vec<Id> {
    s.as_deref()
        .unwrap_or("")
        .split(',')
        .filter_map(|v| v.trim().parse().ok())
        .collect()
}

#[derive(Deserialize, IntoParams)]
struct RadioQuery {
    seed_track: Option<Id>,
    seed_artist: Option<Id>,
    seed_album: Option<Id>,
    /// Default 50, max 200.
    limit: Option<usize>,
    /// Comma-separated track ids already queued (for "endless" paging).
    exclude: Option<String>,
}

/// GET /api/v1/radio?seed_track=|seed_artist=|seed_album=&limit=50&exclude=1,2,3
#[utoipa::path(get, path = "/api/v1/radio", tag = "recommend", params(RadioQuery),
    responses((status = 200, body = Vec<Track>), (status = 400), (status = 404)))]
async fn radio(
    State(st): State<AppState>,
    u: AuthUser,
    Query(q): Query<RadioQuery>,
) -> AppResult<Json<Vec<Track>>> {
    let seed = match (q.seed_track, q.seed_artist, q.seed_album) {
        (Some(t), None, None) => Seed::Track(t),
        (None, Some(a), None) => Seed::Artist(a),
        (None, None, Some(a)) => Seed::Album(a),
        _ => {
            return Err(AppError::BadRequest(
                "give exactly one of seed_track, seed_artist, seed_album".into(),
            ))
        }
    };
    let limit = q.limit.unwrap_or(50).clamp(1, 200);
    let ids = radio_ids(&st, u.id, seed, limit, &id_list(&q.exclude)).await?;
    Ok(Json(load_tracks(&st, u.id, &ids).await?))
}

#[derive(Deserialize, IntoParams)]
struct AutoplayQuery {
    /// Comma-separated ids of the last played/queued tracks, most recent last.
    after: Option<String>,
    /// Default 20, max 100.
    limit: Option<usize>,
    exclude: Option<String>,
}

/// GET /api/v1/autoplay?after=1,2,3&limit=20
#[utoipa::path(get, path = "/api/v1/autoplay", tag = "recommend", params(AutoplayQuery),
    responses((status = 200, body = Vec<Track>)))]
async fn autoplay(
    State(st): State<AppState>,
    u: AuthUser,
    Query(q): Query<AutoplayQuery>,
) -> AppResult<Json<Vec<Track>>> {
    let limit = q.limit.unwrap_or(20).clamp(1, 100);
    let ids = autoplay_ids(&st, u.id, &id_list(&q.after), limit, &id_list(&q.exclude)).await?;
    Ok(Json(load_tracks(&st, u.id, &ids).await?))
}

// ---------- smart shuffle ----------

/// Playlist tracks shuffled, with one recommended track after every 3 (about 1 in 4 overall).
pub async fn smart_shuffle_ids(
    st: &AppState,
    user: Id,
    playlist: Id,
) -> AppResult<Vec<(Id, bool)>> {
    let access: Option<(Id, bool, bool)> = sqlx::query_as(
        "SELECT owner_id, public, EXISTS(SELECT 1 FROM playlist_collaborators c WHERE c.playlist_id = p.id AND c.user_id = ?2) \
         FROM playlists p WHERE p.id = ?1",
    )
    .bind(playlist)
    .bind(user)
    .fetch_optional(&st.db)
    .await?;
    match access {
        Some((owner, public, collab)) if owner == user || public || collab => {}
        _ => return Err(AppError::NotFound),
    }
    let mut tracks: Vec<Id> = sqlx::query_scalar(
        "SELECT track_id FROM playlist_tracks WHERE playlist_id = ? ORDER BY position",
    )
    .bind(playlist)
    .fetch_all(&st.db)
    .await?;
    let mut rng = Rng::from_time();
    rng.shuffle(&mut tracks);
    let n_rec = (tracks.len() / 4).clamp(usize::from(!tracks.is_empty()), 25);
    let recs = if n_rec > 0 {
        let ix = index(st).await?;
        let w = weights(st).await;
        let sig = signals(st, user, &tracks).await?;
        let excl: HashSet<Id> = tracks.iter().copied().collect();
        let seeds: Vec<(usize, f32)> = tracks
            .iter()
            .take(100)
            .filter_map(|id| ix.idx(*id).map(|i| (i, 1.0)))
            .collect();
        blocking(move || {
            if seeds.is_empty() {
                return vec![];
            }
            let scored = engine::score(&ix, &Profile { seeds }, &sig, &w, Mode::Radio, &excl);
            let caps = Caps {
                per_artist: 2,
                per_album: 2,
                artist_override: None,
            };
            engine::pick(&ix, scored, n_rec, &caps, w.jitter, &mut rng)
                .into_iter()
                .map(|i| ix.ids[i])
                .collect::<Vec<_>>()
        })
        .await?
    } else {
        vec![]
    };
    let mut out = Vec::with_capacity(tracks.len() + recs.len());
    let mut recs = recs.into_iter();
    for (k, id) in tracks.into_iter().enumerate() {
        out.push((id, false));
        if k % 3 == 2 {
            if let Some(r) = recs.next() {
                out.push((r, true));
            }
        }
    }
    out.extend(recs.map(|r| (r, true)));
    Ok(out)
}

/// POST /api/v1/playlists/{id}/smart-shuffle
#[utoipa::path(post, path = "/api/v1/playlists/{id}/smart-shuffle", tag = "recommend", params(("id" = i64, Path)),
    responses((status = 200, body = Vec<ShuffleItem>), (status = 404)))]
async fn smart_shuffle(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<Json<Vec<ShuffleItem>>> {
    let order = smart_shuffle_ids(&st, u.id, id).await?;
    let mut uniq: Vec<Id> = order.iter().map(|o| o.0).collect();
    uniq.sort_unstable();
    uniq.dedup();
    let by_id: HashMap<Id, Track> = load_tracks(&st, u.id, &uniq)
        .await?
        .into_iter()
        .map(|t| (t.id, t))
        .collect();
    Ok(Json(
        order
            .into_iter()
            .filter_map(|(id, recommended)| {
                by_id.get(&id).map(|t| ShuffleItem {
                    track: t.clone(),
                    recommended,
                })
            })
            .collect(),
    ))
}

// ---------- mixes ----------

const DAILY: &str = "daily";
const WEEKLY: &str = "discover_weekly";
pub const DAILY_MIX_TRACKS: usize = 30;
pub const DISCOVER_TRACKS: usize = 30;

fn day_start(t: i64) -> i64 {
    t - t.rem_euclid(86400)
}

/// Monday 00:00 UTC of the week containing `t` (1970-01-01 was a Thursday).
fn week_start(t: i64) -> i64 {
    let days = t.div_euclid(86400);
    (days - (days + 3).rem_euclid(7)) * 86400
}

struct Generated {
    title: String,
    description: String,
    ids: Vec<Id>,
}

/// The user's taste seeds: (track, weight) from non-skipped plays in the last `days` and likes.
async fn taste(st: &AppState, user: Id, days: i64, limit: i64) -> AppResult<Vec<(Id, f32)>> {
    let mut seeds: Vec<(Id, f32)> = sqlx::query_as::<_, (Id, i64)>(
        "SELECT track_id, COUNT(*) AS c FROM plays WHERE user_id = ? AND skipped = 0 AND played_at > ? \
         GROUP BY track_id ORDER BY c DESC, MAX(played_at) DESC LIMIT ?",
    )
    .bind(user)
    .bind(now() - days * 86400)
    .bind(limit)
    .fetch_all(&st.db)
    .await?
    .into_iter()
    .map(|(id, c)| (id, 1.0 + (c as f32).ln()))
    .collect();
    let have: HashSet<Id> = seeds.iter().map(|s| s.0).collect();
    let likes: Vec<Id> = sqlx::query_scalar(
        "SELECT track_id FROM likes WHERE user_id = ? ORDER BY created_at DESC LIMIT 50",
    )
    .bind(user)
    .fetch_all(&st.db)
    .await?;
    seeds.extend(
        likes
            .into_iter()
            .filter(|id| !have.contains(id))
            .map(|id| (id, 1.0)),
    );
    Ok(seeds)
}

/// Clusters the user's most-played tracks by sound (k-means, k <= 6; by genre when too few
/// are analysed) and fills each cluster with similar songs the user hasn't played.
async fn generate_daily(st: &AppState, user: Id) -> AppResult<Vec<Generated>> {
    let top = taste(st, user, 90, 120).await?;
    if top.len() < 3 {
        return Ok(vec![]);
    }
    let ix = index(st).await?;
    let w = weights(st).await;
    let seed_ids: Vec<Id> = top.iter().map(|s| s.0).collect();
    let sig = signals(st, user, &seed_ids).await?;
    let names: HashMap<Id, String> = sqlx::query_as::<_, (Id, String)>(
        "SELECT ar.id, ar.name FROM artists ar WHERE ar.id IN (SELECT t.artist_id FROM tracks t WHERE t.id IN (SELECT value FROM json_each(?)))",
    )
    .bind(serde_json::to_string(&seed_ids)?)
    .fetch_all(&st.db)
    .await?
    .into_iter()
    .collect();
    let day = day_start(now());
    blocking(move || {
        let top: Vec<(usize, f32)> = top
            .iter()
            .filter_map(|(id, wt)| ix.idx(*id).map(|i| (i, *wt)))
            .collect();
        // Cluster.
        let with_vec: Vec<(usize, f32)> = top
            .iter()
            .copied()
            .filter(|s| ix.vector(s.0).is_some())
            .collect();
        let mut clusters: Vec<Vec<(usize, f32)>> = if with_vec.len() >= 12 {
            let k = (with_vec.len() / 4).clamp(1, 6);
            let pts: Vec<&[f32]> = with_vec.iter().filter_map(|s| ix.vector(s.0)).collect();
            let assign = engine::kmeans(&pts, k, 15, user as u64 ^ day as u64);
            let mut cl = vec![vec![]; k];
            for (s, c) in with_vec.iter().zip(assign) {
                cl[c].push(*s);
            }
            cl
        } else {
            let mut by_genre: HashMap<Option<u32>, Vec<(usize, f32)>> = HashMap::new();
            for s in &top {
                by_genre.entry(ix.genre(s.0)).or_default().push(*s);
            }
            by_genre.into_values().collect()
        };
        clusters.retain(|c| c.len() >= 2);
        clusters.sort_by(|a, b| {
            let wa: f32 = a.iter().map(|s| s.1).sum();
            let wb: f32 = b.iter().map(|s| s.1).sum();
            wb.total_cmp(&wa)
        });
        clusters.truncate(6);
        // Score every cluster first; a track "belongs" to the cluster it fits best and is only
        // used as filler by the others, so early mixes don't eat the later mixes' best songs.
        let seed_set: HashSet<Id> = top.iter().map(|s| ix.ids[s.0]).collect();
        let all_scores: Vec<Vec<(usize, f32)>> = clusters
            .iter()
            .map(|members| {
                engine::score(
                    &ix,
                    &Profile {
                        seeds: members.clone(),
                    },
                    &sig,
                    &w,
                    Mode::Discover { max_plays: 0 },
                    &seed_set,
                )
            })
            .collect();
        let mut owner: HashMap<usize, (usize, f32)> = HashMap::new();
        for (c, scored) in all_scores.iter().enumerate() {
            for &(i, s) in scored {
                let e = owner.entry(i).or_insert((c, s));
                if s > e.1 {
                    *e = (c, s);
                }
            }
        }
        let mut rng = Rng::new(user as u64 ^ day as u64);
        let caps = Caps {
            per_artist: 4,
            per_album: 3,
            artist_override: None,
        };
        let quota = |members: &Vec<(usize, f32)>| {
            DAILY_MIX_TRACKS - members.len().min(DAILY_MIX_TRACKS / 3)
        };
        // Phase 1: each mix takes the songs it owns; phase 2: shortfalls are filled from what is left.
        let mut used: HashSet<usize> = HashSet::new();
        let mut fresh_all: Vec<Vec<usize>> = vec![];
        for (c, scored) in all_scores.iter().enumerate() {
            let own: Vec<(usize, f32)> = scored
                .iter()
                .copied()
                .filter(|(i, _)| owner.get(i).is_some_and(|o| o.0 == c))
                .collect();
            let picked = engine::pick(&ix, own, quota(&clusters[c]), &caps, 0.03, &mut rng);
            used.extend(picked.iter().copied());
            fresh_all.push(picked);
        }
        for (c, scored) in all_scores.iter().enumerate() {
            let short = quota(&clusters[c]).saturating_sub(fresh_all[c].len());
            if short > 0 {
                let rest: Vec<(usize, f32)> = scored
                    .iter()
                    .copied()
                    .filter(|(i, _)| !used.contains(i))
                    .collect();
                let more = engine::pick(&ix, rest, short, &caps, 0.03, &mut rng);
                used.extend(more.iter().copied());
                fresh_all[c].extend(more);
            }
        }
        let mut out = vec![];
        for (members, fresh) in clusters.into_iter().zip(fresh_all) {
            let mut fam = members.clone();
            fam.sort_by(|a, b| b.1.total_cmp(&a.1));
            let familiar: Vec<usize> = fam.iter().take(DAILY_MIX_TRACKS / 3).map(|s| s.0).collect();
            // Interleave: one familiar song, then two new ones.
            let mut ids = vec![];
            let (mut f, mut n) = (familiar.iter(), fresh.iter());
            loop {
                let a = f.next();
                let b = n.next();
                let c = n.next();
                if a.is_none() && b.is_none() {
                    break;
                }
                ids.extend([a, b, c].into_iter().flatten().map(|&i| ix.ids[i]));
            }
            let mut artists: Vec<(Id, f32)> = vec![];
            for s in &members {
                match artists.iter_mut().find(|a| a.0 == ix.artist[s.0]) {
                    Some(a) => a.1 += s.1,
                    None => artists.push((ix.artist[s.0], s.1)),
                }
            }
            artists.sort_by(|a, b| b.1.total_cmp(&a.1));
            let top_names: Vec<&str> = artists
                .iter()
                .filter_map(|a| names.get(&a.0).map(String::as_str))
                .take(3)
                .collect();
            let description = match top_names.as_slice() {
                [] => "Songs you love and new ones like them".to_string(),
                [a] => format!("{a} and more"),
                _ => format!("{} and more", top_names.join(", ")),
            };
            out.push(Generated {
                title: format!("Daily Mix {}", out.len() + 1),
                description,
                ids,
            });
        }
        out
    })
    .await
}

/// 30 songs the user never or rarely (<= 2 times) played, closest to their taste.
async fn generate_discover(st: &AppState, user: Id) -> AppResult<Vec<Generated>> {
    let taste = taste(st, user, 180, 60).await?;
    if taste.is_empty() {
        return Ok(vec![]);
    }
    let ix = index(st).await?;
    let w = weights(st).await;
    let seed_ids: Vec<Id> = taste.iter().map(|s| s.0).collect();
    let sig = signals(st, user, &seed_ids).await?;
    let week = week_start(now());
    blocking(move || {
        let seeds: Vec<(usize, f32)> = taste
            .iter()
            .filter_map(|(id, wt)| ix.idx(*id).map(|i| (i, *wt)))
            .collect();
        let excl: HashSet<Id> = seed_ids.iter().copied().collect();
        let scored = engine::score(
            &ix,
            &Profile { seeds },
            &sig,
            &w,
            Mode::Discover { max_plays: 2 },
            &excl,
        );
        let caps = Caps {
            per_artist: 3,
            per_album: 2,
            artist_override: None,
        };
        let mut rng = Rng::new(user as u64 ^ week as u64);
        let ids: Vec<Id> = engine::pick(&ix, scored, DISCOVER_TRACKS, &caps, 0.05, &mut rng)
            .into_iter()
            .map(|i| ix.ids[i])
            .collect();
        if ids.is_empty() {
            return vec![];
        }
        vec![Generated {
            title: "Discover Weekly".into(),
            description: "New-to-you songs picked from your taste. Fresh every Monday.".into(),
            ids,
        }]
    })
    .await
}

/// Stored mixes of `kind`, regenerated first when older than `since` (or missing).
async fn stored_mixes(st: &AppState, user: Id, kind: &str) -> AppResult<Vec<Mix>> {
    let since = if kind == DAILY {
        day_start(now())
    } else {
        week_start(now())
    };
    let load = || {
        sqlx::query_as::<_, (i64, String, String, String, i64)>(
            "SELECT idx, title, description, track_ids, created_at FROM mixes WHERE user_id = ? AND kind = ? ORDER BY idx",
        )
        .bind(user)
        .bind(kind)
        .fetch_all(&st.db)
    };
    let mut rows = load().await?;
    if rows.is_empty() || rows.iter().any(|r| r.4 < since) {
        let generated = if kind == DAILY {
            generate_daily(st, user).await?
        } else {
            generate_discover(st, user).await?
        };
        let t = now();
        let mut tx = st.db.begin().await?;
        sqlx::query("DELETE FROM mixes WHERE user_id = ? AND kind = ?")
            .bind(user)
            .bind(kind)
            .execute(&mut *tx)
            .await?;
        for (i, g) in generated.iter().enumerate() {
            sqlx::query("INSERT INTO mixes(user_id, kind, idx, title, description, track_ids, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)")
                .bind(user).bind(kind).bind(i as i64).bind(&g.title).bind(&g.description)
                .bind(serde_json::to_string(&g.ids)?).bind(t).execute(&mut *tx).await?;
        }
        tx.commit().await?;
        rows = load().await?;
    }
    let mut out = vec![];
    for (idx, title, description, ids, created) in rows {
        let ids: Vec<Id> = serde_json::from_str(&ids).unwrap_or_default();
        let tracks = load_tracks(st, user, &ids).await?;
        if tracks.is_empty() {
            continue;
        }
        let mut cover_ids: Vec<String> = vec![];
        for c in tracks.iter().filter_map(|t| t.cover_id.as_ref()) {
            if cover_ids.len() < 4 && !cover_ids.contains(c) {
                cover_ids.push(c.clone());
            }
        }
        out.push(Mix {
            id: if kind == DAILY {
                format!("daily-{}", idx + 1)
            } else {
                "discover-weekly".into()
            },
            title,
            description,
            tracks,
            cover_ids,
            generated_at: created,
        });
    }
    Ok(out)
}

/// Daily Mix 1-6 (generated on first request of the day).
pub async fn daily_mixes(st: &AppState, user: Id) -> AppResult<Vec<Mix>> {
    stored_mixes(st, user, DAILY).await
}

/// This week's Discover Weekly (generated on first request of the week), if the user has a taste yet.
pub async fn discover_weekly(st: &AppState, user: Id) -> AppResult<Option<Mix>> {
    Ok(stored_mixes(st, user, WEEKLY).await?.into_iter().next())
}

/// Home feed "Made for you": the daily mixes, then Discover Weekly.
pub async fn made_for_you(st: &AppState, user: Id) -> Vec<HomeItem> {
    let mut out: Vec<HomeItem> = match daily_mixes(st, user).await {
        Ok(m) => m.into_iter().map(HomeItem::Mix).collect(),
        Err(e) => {
            tracing::warn!("daily mixes for user {user}: {e:?}");
            vec![]
        }
    };
    match discover_weekly(st, user).await {
        Ok(Some(m)) => out.push(HomeItem::Mix(m)),
        Ok(None) => {}
        Err(e) => tracing::warn!("discover weekly for user {user}: {e:?}"),
    }
    out
}

/// Regenerates stale mixes of recently active users every hour, so they are ready each
/// morning (daily) and each Monday (Discover Weekly).
async fn mix_scheduler(st: AppState) {
    tokio::time::sleep(Duration::from_secs(300)).await;
    let mut tick = tokio::time::interval(Duration::from_secs(3600));
    loop {
        tick.tick().await;
        let users: Vec<Id> =
            sqlx::query_scalar("SELECT DISTINCT user_id FROM plays WHERE played_at > ?")
                .bind(now() - 30 * 86400)
                .fetch_all(&st.db)
                .await
                .unwrap_or_default();
        for u in users {
            if let Err(e) = daily_mixes(&st, u).await {
                tracing::warn!("daily mixes for user {u}: {e:?}");
            }
            if let Err(e) = discover_weekly(&st, u).await {
                tracing::warn!("discover weekly for user {u}: {e:?}");
            }
        }
    }
}

#[utoipa::path(get, path = "/api/v1/mixes", tag = "recommend", responses((status = 200, body = Vec<Mix>)))]
async fn get_mixes(State(st): State<AppState>, u: AuthUser) -> AppResult<Json<Vec<Mix>>> {
    Ok(Json(daily_mixes(&st, u.id).await?))
}

#[utoipa::path(get, path = "/api/v1/mixes/discover-weekly", tag = "recommend",
    responses((status = 200, body = Mix), (status = 404)))]
async fn get_discover_weekly(State(st): State<AppState>, u: AuthUser) -> AppResult<Json<Mix>> {
    discover_weekly(&st, u.id)
        .await?
        .map(Json)
        .ok_or(AppError::NotFound)
}

/// GET /api/v1/mixes/{id} ("daily-1".."daily-6" or "discover-weekly").
#[utoipa::path(get, path = "/api/v1/mixes/{id}", tag = "recommend", params(("id" = String, Path)),
    responses((status = 200, body = Mix), (status = 404)))]
async fn get_mix(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<String>,
) -> AppResult<Json<Mix>> {
    let mixes = if id == "discover-weekly" {
        discover_weekly(&st, u.id).await?.into_iter().collect()
    } else {
        daily_mixes(&st, u.id).await?
    };
    mixes
        .into_iter()
        .find(|m| m.id == id)
        .map(Json)
        .ok_or(AppError::NotFound)
}

/// Server-wide recommendation defaults for apps.
#[derive(Serialize, ToSchema)]
struct RecommendSettings {
    /// Autoplay on by default (the app may let the user override it).
    autoplay_default: bool,
}

/// GET /api/v1/recommend/settings
#[utoipa::path(get, path = "/api/v1/recommend/settings", tag = "recommend",
    responses((status = 200, body = RecommendSettings)))]
async fn get_settings(State(st): State<AppState>, _u: AuthUser) -> Json<RecommendSettings> {
    Json(RecommendSettings {
        autoplay_default: autoplay_default(&st).await,
    })
}

/// Routes (all require a user token; merged into the OpenAPI router by `api::router`):
/// - `GET  /api/v1/radio?seed_track=|seed_artist=|seed_album=&limit=50&exclude=1,2` → `Track[]`
/// - `GET  /api/v1/autoplay?after=1,2,3&limit=20&exclude=` → `Track[]`
/// - `GET  /api/v1/mixes` → `Mix[]` (Daily Mix 1-6)
/// - `GET  /api/v1/mixes/discover-weekly` → `Mix` (404 until the user has listened to something)
/// - `GET  /api/v1/mixes/{id}` → `Mix`
/// - `POST /api/v1/playlists/{id}/smart-shuffle` → `ShuffleItem[]` (`recommended: true` = mixed in)
/// - `GET  /api/v1/recommend/settings` → `{autoplay_default}`
pub fn api_routes() -> OpenApiRouter<AppState> {
    OpenApiRouter::new()
        .routes(routes!(radio))
        .routes(routes!(autoplay))
        .routes(routes!(get_mixes))
        .routes(routes!(get_discover_weekly))
        .routes(routes!(get_mix))
        .routes(routes!(smart_shuffle))
        .routes(routes!(get_settings))
}
