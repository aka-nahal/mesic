//! Listening history, Wrapped summaries and opt-in friend activity.
use crate::api::{track_row, TRACK_SELECT};
use crate::auth::AuthUser;
use crate::db::now;
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use axum::extract::{Query, State};
use axum::Json;
use mesic_core::*;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use utoipa::{IntoParams, ToSchema};

/// Friend activity window.
pub const ACTIVITY_WINDOW: i64 = 15 * 60;

/// Loads tracks by id (viewer = `uid` for the liked flag), keyed by id.
async fn tracks_by_id(st: &AppState, uid: Id, ids: &[Id]) -> AppResult<HashMap<Id, Track>> {
    if ids.is_empty() {
        return Ok(HashMap::new());
    }
    let json = serde_json::to_string(ids)?;
    let rows = sqlx::query(&format!(
        "{TRACK_SELECT} WHERE t.id IN (SELECT value FROM json_each(?2))"
    ))
    .bind(uid)
    .bind(json)
    .fetch_all(&st.db)
    .await?;
    Ok(rows.iter().map(track_row).map(|t| (t.id, t)).collect())
}

// ---------- history ----------

/// (play id, track id, played_at, listened_ms, skipped, device id, device name)
type HistoryRow = (Id, Id, i64, i64, bool, Option<String>, Option<String>);

#[derive(Deserialize, IntoParams)]
pub struct HistoryQuery {
    /// Only plays strictly before this unix time (paging: pass the last entry's `played_at`).
    before: Option<i64>,
    /// Default 50, max 200.
    limit: Option<i64>,
}

#[utoipa::path(get, path = "/api/v1/me/history", tag = "stats", params(HistoryQuery), responses((status = 200, body = Vec<HistoryEntry>)))]
pub async fn history(
    State(st): State<AppState>,
    u: AuthUser,
    Query(q): Query<HistoryQuery>,
) -> AppResult<Json<Vec<HistoryEntry>>> {
    let limit = q.limit.unwrap_or(50).clamp(1, 200);
    let before = q.before.unwrap_or(i64::MAX);
    let rows: Vec<HistoryRow> = sqlx::query_as(
        "SELECT p.id, p.track_id, p.played_at, p.listened_ms, p.skipped, p.device_id, d.name FROM plays p \
         LEFT JOIN devices d ON d.id = p.device_id WHERE p.user_id = ? AND p.played_at < ? \
         ORDER BY p.played_at DESC, p.id DESC LIMIT ?",
    )
    .bind(u.id).bind(before).bind(limit).fetch_all(&st.db).await?;
    let ids: Vec<Id> = rows.iter().map(|r| r.1).collect();
    let tracks = tracks_by_id(&st, u.id, &ids).await?;
    Ok(Json(
        rows.into_iter()
            .filter_map(
                |(id, tid, played_at, listened_ms, skipped, device_id, device_name)| {
                    Some(HistoryEntry {
                        id,
                        played_at,
                        listened_ms,
                        skipped,
                        device_id,
                        device_name,
                        track: tracks.get(&tid)?.clone(),
                    })
                },
            )
            .collect(),
    ))
}

// ---------- wrapped ----------

/// Days since 1970-01-01 for a proleptic Gregorian date.
pub fn days_from_civil(y: i64, m: u32, d: u32) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let mp = (m as i64 + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d as i64 - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// UTC (year, month) of a unix time.
pub fn year_month(ts: i64) -> (i64, u32) {
    let z = ts.div_euclid(86_400) + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let m = (if mp < 10 { mp + 3 } else { mp - 9 }) as u32;
    let y = yoe + era * 400 + if m <= 2 { 1 } else { 0 };
    (y, m)
}

/// [from, to) unix bounds of a year or a month (UTC).
pub fn period(year: i64, month: Option<u32>) -> (i64, i64) {
    match month {
        Some(m) => {
            let (ny, nm) = if m == 12 {
                (year + 1, 1)
            } else {
                (year, m + 1)
            };
            (
                days_from_civil(year, m, 1) * 86_400,
                days_from_civil(ny, nm, 1) * 86_400,
            )
        }
        None => (
            days_from_civil(year, 1, 1) * 86_400,
            days_from_civil(year + 1, 1, 1) * 86_400,
        ),
    }
}

#[derive(Deserialize, IntoParams)]
pub struct WrappedQuery {
    /// Default: the current year (UTC).
    year: Option<i32>,
    /// 1-12; omit for the whole year.
    month: Option<u32>,
    /// Entries per top list (default 10, max 50).
    limit: Option<i64>,
}

/// Wrapped numbers for one user and period.
pub async fn wrapped_for(
    st: &AppState,
    uid: Id,
    year: i32,
    month: Option<u32>,
    limit: i64,
) -> AppResult<Wrapped> {
    let (from, to) = period(year as i64, month);
    let db = &st.db;
    let (ms, plays, days, distinct_tracks, distinct_artists): (i64, i64, i64, i64, i64) = sqlx::query_as(
        "SELECT COALESCE(SUM(p.listened_ms), 0), COALESCE(SUM(p.skipped = 0), 0), COUNT(DISTINCT p.played_at / 86400), \
         COUNT(DISTINCT CASE WHEN p.skipped = 0 THEN p.track_id END), COUNT(DISTINCT CASE WHEN p.skipped = 0 THEN t.artist_id END) \
         FROM plays p JOIN tracks t ON t.id = p.track_id WHERE p.user_id = ? AND p.played_at >= ? AND p.played_at < ?",
    )
    .bind(uid).bind(from).bind(to).fetch_one(db).await?;
    let artists: Vec<(Id, String, Option<String>, i64, i64)> = sqlx::query_as(
        "SELECT ar.id, ar.name, COALESCE(ar.cover_id, (SELECT cover_id FROM albums al WHERE al.artist_id = ar.id AND al.cover_id IS NOT NULL LIMIT 1)), \
         SUM(p.skipped = 0) AS n, SUM(p.listened_ms) / 60000 AS m FROM plays p JOIN tracks t ON t.id = p.track_id JOIN artists ar ON ar.id = t.artist_id \
         WHERE p.user_id = ? AND p.played_at >= ? AND p.played_at < ? GROUP BY ar.id HAVING n > 0 ORDER BY n DESC, m DESC, ar.name LIMIT ?",
    )
    .bind(uid).bind(from).bind(to).bind(limit).fetch_all(db).await?;
    let top: Vec<(Id, i64, i64)> = sqlx::query_as(
        "SELECT p.track_id, SUM(p.skipped = 0) AS n, SUM(p.listened_ms) / 60000 AS m FROM plays p \
         WHERE p.user_id = ? AND p.played_at >= ? AND p.played_at < ? GROUP BY p.track_id HAVING n > 0 \
         ORDER BY n DESC, m DESC, p.track_id LIMIT ?",
    )
    .bind(uid).bind(from).bind(to).bind(limit).fetch_all(db).await?;
    let genres: Vec<(String, i64, i64)> = sqlx::query_as(
        "SELECT MIN(t.genre), SUM(p.skipped = 0) AS n, SUM(p.listened_ms) / 60000 AS m FROM plays p JOIN tracks t ON t.id = p.track_id \
         WHERE p.user_id = ? AND p.played_at >= ? AND p.played_at < ? AND t.genre IS NOT NULL AND trim(t.genre) <> '' \
         GROUP BY t.genre COLLATE NOCASE HAVING n > 0 ORDER BY n DESC, m DESC LIMIT ?",
    )
    .bind(uid).bind(from).bind(to).bind(limit).fetch_all(db).await?;
    let ids: Vec<Id> = top.iter().map(|t| t.0).collect();
    let tracks = tracks_by_id(st, uid, &ids).await?;
    Ok(Wrapped {
        year,
        month,
        from,
        to,
        minutes_listened: ms / 60_000,
        total_plays: plays,
        days_active: days,
        distinct_tracks,
        distinct_artists,
        top_artists: artists
            .into_iter()
            .map(|(id, name, cover_id, plays, minutes)| WrappedArtist {
                id,
                name,
                cover_id,
                plays,
                minutes,
            })
            .collect(),
        top_tracks: top
            .into_iter()
            .filter_map(|(id, plays, minutes)| {
                Some(WrappedTrack {
                    track: tracks.get(&id)?.clone(),
                    plays,
                    minutes,
                })
            })
            .collect(),
        top_genres: genres
            .into_iter()
            .map(|(genre, plays, minutes)| WrappedGenre {
                genre,
                plays,
                minutes,
            })
            .collect(),
    })
}

#[utoipa::path(get, path = "/api/v1/me/wrapped", tag = "stats", params(WrappedQuery), responses((status = 200, body = Wrapped), (status = 400)))]
pub async fn wrapped(
    State(st): State<AppState>,
    u: AuthUser,
    Query(q): Query<WrappedQuery>,
) -> AppResult<Json<Wrapped>> {
    let year = q.year.unwrap_or_else(|| year_month(now()).0 as i32);
    if !(1970..=2200).contains(&year) {
        return Err(AppError::BadRequest("year out of range".into()));
    }
    if q.month.is_some_and(|m| !(1..=12).contains(&m)) {
        return Err(AppError::BadRequest("month must be 1-12".into()));
    }
    let limit = q.limit.unwrap_or(10).clamp(1, 50);
    Ok(Json(wrapped_for(&st, u.id, year, q.month, limit).await?))
}

// ---------- privacy / friend activity ----------

pub async fn shares_activity(st: &AppState, uid: Id) -> AppResult<bool> {
    let v: Option<bool> =
        sqlx::query_scalar("SELECT share_activity FROM social_prefs WHERE user_id = ?")
            .bind(uid)
            .fetch_optional(&st.db)
            .await?;
    Ok(v.unwrap_or(false))
}

#[utoipa::path(get, path = "/api/v1/me/privacy", tag = "social", responses((status = 200, body = PrivacySettings)))]
pub async fn get_privacy(
    State(st): State<AppState>,
    u: AuthUser,
) -> AppResult<Json<PrivacySettings>> {
    Ok(Json(PrivacySettings {
        share_activity: shares_activity(&st, u.id).await?,
    }))
}

#[utoipa::path(put, path = "/api/v1/me/privacy", tag = "social", request_body = PrivacySettings, responses((status = 200, body = PrivacySettings)))]
pub async fn put_privacy(
    State(st): State<AppState>,
    u: AuthUser,
    Json(req): Json<PrivacySettings>,
) -> AppResult<Json<PrivacySettings>> {
    sqlx::query("INSERT INTO social_prefs(user_id, share_activity, updated_at) VALUES (?, ?, ?) \
        ON CONFLICT(user_id) DO UPDATE SET share_activity = excluded.share_activity, updated_at = excluded.updated_at")
        .bind(u.id).bind(req.share_activity).bind(now()).execute(&st.db).await?;
    Ok(Json(req))
}

/// A friend's activity and, while they are playing, where they are in the track right now
/// (so "play along" starts at the same spot).
#[derive(Serialize, ToSchema)]
pub struct FriendActivityNow {
    #[serde(flatten)]
    pub activity: FriendActivity,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub position_ms: Option<i64>,
}

/// The playback that counts as "listening now": playing, recent, and on a device that is
/// still connected (a device that quit or dropped while playing stops counting at once).
fn live_playback(p: &PlaybackState, online: &[DeviceInfo], since: i64) -> bool {
    p.state == PlayState::Playing
        && p.server_time_ms / 1000 >= since
        && p.device_id
            .as_deref()
            .is_some_and(|d| online.iter().any(|x| x.id == d))
}

/// What the caller's friends (accepted requests only) who opted in are playing now (or played in
/// the last 15 minutes). The caller must have opted in too (403 otherwise).
#[utoipa::path(get, path = "/api/v1/friends/activity", tag = "social", responses((status = 200, body = Vec<FriendActivityNow>), (status = 403)))]
pub async fn friend_activity(
    State(st): State<AppState>,
    u: AuthUser,
) -> AppResult<Json<Vec<FriendActivityNow>>> {
    if !shares_activity(&st, u.id).await? {
        return Err(AppError::Forbidden);
    }
    let friends: Vec<(Id, String)> = sqlx::query_as(
        "SELECT u.id, u.username FROM friendships f \
         JOIN users u ON u.id = CASE WHEN f.requester_id = ?1 THEN f.addressee_id ELSE f.requester_id END \
         JOIN social_prefs sp ON sp.user_id = u.id \
         WHERE f.status = 'accepted' AND (f.requester_id = ?1 OR f.addressee_id = ?1) \
         AND sp.share_activity = 1 AND u.disabled = 0 ORDER BY u.username",
    )
    .bind(u.id)
    .fetch_all(&st.db)
    .await?;
    let since = now() - ACTIVITY_WINDOW;
    let mut found: Vec<(Id, String, Id, i64, Option<i64>)> = Vec::new();
    for (fid, name) in friends {
        let online = st.hub.devices(fid);
        let live = st.hub.playback(fid).await.and_then(|p| {
            if live_playback(&p, &online, since) {
                let pos = p.position_at(st.hub.now_ms());
                p.track_id.map(|t| (t, p.server_time_ms / 1000, pos))
            } else {
                None
            }
        });
        let last: Option<(Id, i64)> = sqlx::query_as(
            "SELECT track_id, played_at FROM plays WHERE user_id = ? AND played_at >= ? ORDER BY played_at DESC, id DESC LIMIT 1",
        )
        .bind(fid).bind(since).fetch_optional(&st.db).await?;
        if let Some((t, at, pos)) = live {
            found.push((fid, name, t, at, Some(pos)));
        } else if let Some((t, at)) = last {
            found.push((fid, name, t, at, None));
        }
    }
    let ids: Vec<Id> = found.iter().map(|f| f.2).collect();
    let tracks = tracks_by_id(&st, u.id, &ids).await?;
    let mut out: Vec<FriendActivityNow> = found
        .into_iter()
        .filter_map(|(user_id, username, tid, at, position_ms)| {
            let track = tracks.get(&tid)?.clone();
            let d = track.duration_ms;
            let position_ms = position_ms.map(|p| if d > 0 { p.min(d) } else { p });
            Some(FriendActivityNow {
                activity: FriendActivity {
                    user_id,
                    username,
                    track,
                    at,
                    playing_now: position_ms.is_some(),
                },
                position_ms,
            })
        })
        .collect();
    out.sort_by(|a, b| {
        let (a, b) = (&a.activity, &b.activity);
        b.playing_now.cmp(&a.playing_now).then(b.at.cmp(&a.at))
    });
    Ok(Json(out))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn live_needs_a_connected_playing_device() {
        let dev = |id: &str| DeviceInfo {
            id: id.into(),
            name: id.into(),
            platform: "linux".into(),
            active: false,
        };
        let p = PlaybackState {
            track_id: Some(1),
            state: PlayState::Playing,
            position_ms: 0,
            server_time_ms: 1_000_000,
            queue: vec![],
            device_id: Some("a".into()),
            volume: 1.0,
        };
        assert!(live_playback(&p, &[dev("a")], 900));
        // The playing device is gone (quit or dropped): not listening any more.
        assert!(!live_playback(&p, &[], 900));
        assert!(!live_playback(&p, &[dev("b")], 900));
        // Paused, or too old.
        let paused = PlaybackState {
            state: PlayState::Paused,
            ..p.clone()
        };
        assert!(!live_playback(&paused, &[dev("a")], 900));
        assert!(!live_playback(&p, &[dev("a")], 1_001));
    }

    #[test]
    fn calendar_math() {
        assert_eq!(days_from_civil(1970, 1, 1), 0);
        assert_eq!(days_from_civil(2000, 3, 1), 11_017);
        assert_eq!(period(2024, None), (1_704_067_200, 1_735_689_600));
        assert_eq!(period(2024, Some(2)), (1_706_745_600, 1_709_251_200));
        assert_eq!(period(2024, Some(12)).1, 1_735_689_600);
        assert_eq!(year_month(1_709_251_199), (2024, 2));
        assert_eq!(year_month(1_735_689_600), (2025, 1));
        assert_eq!(year_month(0), (1970, 1));
    }
}
