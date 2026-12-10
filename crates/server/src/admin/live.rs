//! Group sessions (list + end) and the audio analysis job / recommendation settings.
use super::{flash, fmt_time, render, Admin, Ctx, FlashQ, OrFail, PageResult};
use crate::db::now;
use crate::recommend::{self, Weights};
use crate::state::AppState;
use crate::ws;
use askama::Template;
use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::Form;
use mesic_core::{GroupMode, Id, PlayState};
use std::collections::HashMap;

// ---------- group sessions ----------

pub(crate) struct GroupMember {
    pub name: String,
    pub initial: String,
    pub hue: u32,
    pub host: bool,
}

pub(crate) struct GroupRow {
    pub code: String,
    pub host: String,
    pub members: Vec<GroupMember>,
    pub count: usize,
    /// Seats taken, 0-100.
    pub fill: usize,
    pub mode: &'static str,
    pub jam: bool,
    pub state: &'static str,
    pub now_playing: String,
    pub track: String,
    pub artist: String,
    pub age: String,
    pub ends: String,
    pub ends_in: String,
    /// Share of the maximum session length used, 0-100.
    pub elapsed: i64,
    pub locked: bool,
}

#[derive(Template)]
#[template(path = "admin/groups.html")]
struct GroupsPage {
    c: Ctx,
    rows: Vec<GroupRow>,
    max_members: usize,
    guest_join: bool,
    max_minutes: i64,
    listeners: usize,
    playing: usize,
}

/// 4000 s -> "1 h 6 min"
fn fmt_span(secs: i64) -> String {
    let m = secs.max(0) / 60;
    if m >= 60 {
        format!("{} h {} min", m / 60, m % 60)
    } else {
        format!("{m} min")
    }
}

pub(crate) async fn groups(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> PageResult {
    st.hub.ensure_loaded().await;
    let sessions = ws::list_sessions(&st.hub);
    let ids: Vec<Id> = sessions.iter().filter_map(|s| s.now_playing).collect();
    let titles: HashMap<Id, (String, String)> = if ids.is_empty() {
        HashMap::new()
    } else {
        sqlx::query_as::<_, (Id, String, String)>(
            "SELECT t.id, t.title, ar.name FROM tracks t JOIN artists ar ON ar.id = t.artist_id \
             WHERE t.id IN (SELECT value FROM json_each(?))",
        )
        .bind(serde_json::to_string(&ids).or_fail()?)
        .fetch_all(&st.db)
        .await
        .or_fail()?
        .into_iter()
        .map(|(id, t, a)| (id, (t, a)))
        .collect()
    };
    let t = now();
    let max_members = ws::max_members(&st.db).await;
    let rows: Vec<GroupRow> = sessions
        .into_iter()
        .map(|s| {
            let host = s.host.clone().unwrap_or_default();
            let mut host_seen = false;
            let members = s
                .members
                .iter()
                .map(|m| {
                    let is_host = !host_seen && !host.is_empty() && *m == host;
                    host_seen |= is_host;
                    GroupMember {
                        initial: super::users::initial(m),
                        hue: super::users::hue(m),
                        name: m.clone(),
                        host: is_host,
                    }
                })
                .collect();
            let (track, artist) = match s.now_playing {
                Some(id) => titles
                    .get(&id)
                    .cloned()
                    .unwrap_or_else(|| (format!("track {id}"), String::new())),
                None => (String::new(), String::new()),
            };
            let span = (s.ends_at - s.created_at).max(1);
            GroupRow {
                host: s.host.unwrap_or_else(|| "—".into()),
                members,
                count: s.member_count,
                fill: (s.member_count * 100 / max_members.max(1)).min(100),
                mode: match s.mode {
                    GroupMode::Jam => "Jam",
                    GroupMode::ListenTogether => "Listen together",
                },
                jam: matches!(s.mode, GroupMode::Jam),
                state: match s.state {
                    PlayState::Playing => "playing",
                    PlayState::Paused => "paused",
                    PlayState::Stopped => "stopped",
                },
                now_playing: if track.is_empty() {
                    "—".into()
                } else if artist.is_empty() {
                    track.clone()
                } else {
                    format!("{track} — {artist}")
                },
                track,
                artist,
                age: fmt_span(t - s.created_at),
                ends: fmt_time(Some(s.ends_at)),
                ends_in: fmt_span(s.ends_at - t),
                elapsed: ((t - s.created_at) * 100 / span).clamp(0, 100),
                locked: s.locked,
                code: s.code,
            }
        })
        .collect();
    Ok(render(&GroupsPage {
        c: Ctx::new(&st, &a, "groups", &f),
        listeners: rows.iter().map(|r| r.count).sum(),
        playing: rows.iter().filter(|r| r.state == "playing").count(),
        rows,
        max_members,
        guest_join: crate::db::setting_bool(&st.db, "guest_join_enabled", false).await,
        // Same default as the session hub (ws::group) when the setting is unset.
        max_minutes: super::system::int_setting(&st, "group_max_session_minutes", 480).await,
    }))
}

pub(crate) async fn end_group(
    State(st): State<AppState>,
    a: Admin,
    Path(code): Path<String>,
) -> Response {
    match ws::end_session(&st.hub, &code).await {
        Some(_) => {
            tracing::info!("group session {code} ended by {}", a.0.username);
            flash(&st, "/admin/groups", &format!("Session {code} ended."))
        }
        None => flash(
            &st,
            "/admin/groups",
            "!That session is not running any more.",
        ),
    }
}

// ---------- analysis / recommendations ----------

/// Radio mix weights shown in the form: (field, label, help).
const WEIGHT_FIELDS: &[(&str, &str, &str)] = &[
    (
        "sound",
        "Sound",
        "Similarity of the audio analysis vectors.",
    ),
    (
        "artist",
        "Same artist",
        "Bonus for the seed tracks' artists.",
    ),
    ("genre", "Same genre", "Bonus for the seed tracks' genres."),
    (
        "year",
        "Close year",
        "Bonus for release years within 10 years.",
    ),
    ("album", "Same album", "Bonus for the seed tracks' albums."),
    (
        "colisten",
        "Co-listens",
        "Tracks people play close in time to the seeds.",
    ),
    ("like", "Liked", "Bonus for the listener's liked songs."),
    (
        "plays",
        "Plays",
        "Familiarity bonus in radio, penalty in Discover Weekly.",
    ),
    (
        "skip",
        "Skips",
        "Penalty for songs the listener tends to skip.",
    ),
    (
        "unanalyzed",
        "Not analysed yet",
        "Sound score assumed before analysis.",
    ),
    ("jitter", "Randomness", "Noise so repeated radios differ."),
];
const MAX_WEIGHT: f32 = 5.0;

pub(crate) struct WeightRow {
    pub key: &'static str,
    pub label: &'static str,
    pub help: &'static str,
    pub value: String,
    pub default: String,
    /// Share of the maximum weight, 0-100 (bar next to the input).
    pub pct: i64,
    pub changed: bool,
}

/// A track the analyser could not read.
pub(crate) struct FailedRow {
    pub id: Id,
    pub title: String,
    pub artist: String,
    pub error: String,
    pub when: String,
    /// Likely to go away on its own (retried automatically).
    pub transient: bool,
}

#[derive(Template)]
#[template(path = "admin/analysis.html")]
struct AnalysisPage {
    c: Ctx,
    an: super::overview::AnalysisView,
    max_workers: u32,
    autoplay_default: bool,
    weights: Vec<WeightRow>,
    failed: Vec<FailedRow>,
}

fn weight_map(w: &Weights) -> serde_json::Map<String, serde_json::Value> {
    match serde_json::to_value(w) {
        Ok(serde_json::Value::Object(m)) => m,
        _ => Default::default(),
    }
}

/// 0.44999998 -> "0.45"
fn fmt_weight(v: f64) -> String {
    let s = format!("{v:.3}");
    s.trim_end_matches('0').trim_end_matches('.').to_string()
}

pub(crate) async fn analysis(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> PageResult {
    let w = weight_map(&recommend::weights(&st).await);
    let d = weight_map(&Weights::default());
    let num = |m: &serde_json::Map<String, serde_json::Value>, k: &str| {
        m.get(k).and_then(serde_json::Value::as_f64)
    };
    let weights = WEIGHT_FIELDS
        .iter()
        .map(|(key, label, help)| {
            let v = num(&w, key);
            let def = num(&d, key);
            WeightRow {
                key,
                label,
                help,
                value: v.map(fmt_weight).unwrap_or_default(),
                default: def.map(fmt_weight).unwrap_or_default(),
                pct: v.map_or(0, |v| {
                    (v * 100.0 / f64::from(MAX_WEIGHT))
                        .round()
                        .clamp(0.0, 100.0) as i64
                }),
                changed: v.map(fmt_weight) != def.map(fmt_weight),
            }
        })
        .collect();
    let rows: Vec<(Id, String, String, Option<String>, i64, bool)> = sqlx::query_as(
        "SELECT t.id, t.title, ar.name, a.error, a.analyzed_at, a.transient FROM analysis a \
         JOIN tracks t ON t.id = a.track_id JOIN artists ar ON ar.id = t.artist_id \
         WHERE a.vector IS NULL ORDER BY a.analyzed_at DESC, t.id LIMIT 50",
    )
    .fetch_all(&st.db)
    .await
    .or_fail()?;
    let t = now();
    let failed = rows
        .into_iter()
        .map(|(id, title, artist, error, at, transient)| FailedRow {
            id,
            title,
            artist,
            error: error.unwrap_or_else(|| "unknown error".into()),
            when: super::overview::fmt_ago(Some(at), t),
            transient,
        })
        .collect();
    Ok(render(&AnalysisPage {
        c: Ctx::new(&st, &a, "analysis", &f),
        an: super::overview::AnalysisView::load(&st),
        max_workers: recommend::MAX_WORKERS,
        autoplay_default: recommend::autoplay_default(&st).await,
        weights,
        failed,
    }))
}

/// POST /admin/analysis/{pause|resume|wake|retry|workers|recommend|reset-weights}
pub(crate) async fn analysis_action(
    State(st): State<AppState>,
    a: Admin,
    Path(action): Path<String>,
    Form(f): Form<HashMap<String, String>>,
) -> PageResult {
    let back = |m: &str| flash(&st, "/admin/analysis", m);
    tracing::info!("analysis: {action} by {}", a.0.username);
    Ok(match action.as_str() {
        "pause" => {
            recommend::pause(&st).await.or_fail()?;
            back("Audio analysis paused.")
        }
        "resume" => {
            recommend::resume(&st).await.or_fail()?;
            back("Audio analysis resumed.")
        }
        "wake" => {
            recommend::wake(&st);
            back("Looking for new tracks to analyse.")
        }
        "retry" => {
            let n = recommend::retry_failed(&st).await.or_fail()?;
            back(&format!("Retrying {n} failed tracks."))
        }
        "workers" => {
            let n = f
                .get("workers")
                .and_then(|v| v.trim().parse::<u32>().ok())
                .filter(|n| (1..=recommend::MAX_WORKERS).contains(n));
            match n {
                Some(n) => {
                    let n = recommend::set_workers(&st, n).await.or_fail()?;
                    back(&format!("Analysis workers set to {n}."))
                }
                None => back(&format!(
                    "!Workers must be 1 to {}.",
                    recommend::MAX_WORKERS
                )),
            }
        }
        "recommend" => {
            let mut w = weight_map(&recommend::weights(&st).await);
            for (key, label, _) in WEIGHT_FIELDS {
                let v = f
                    .get(*key)
                    .and_then(|v| v.trim().parse::<f32>().ok())
                    .filter(|v| v.is_finite() && (0.0..=MAX_WEIGHT).contains(v));
                let Some(v) = v else {
                    return Ok(back(&format!(
                        "!{label}: enter a number from 0 to {MAX_WEIGHT}."
                    )));
                };
                w.insert((*key).into(), serde_json::json!(v));
            }
            let weights: Weights =
                serde_json::from_value(serde_json::Value::Object(w)).or_fail()?;
            recommend::set_weights(&st, &weights).await.or_fail()?;
            let on = f.get("autoplay_default").is_some_and(|v| !v.is_empty());
            recommend::set_autoplay_default(&st, on).await.or_fail()?;
            back("Recommendation settings saved.")
        }
        "reset-weights" => {
            recommend::set_weights(&st, &Weights::default())
                .await
                .or_fail()?;
            back("Radio mix weights reset to the defaults.")
        }
        _ => StatusCode::NOT_FOUND.into_response(),
    })
}
