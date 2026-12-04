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

pub(crate) struct GroupRow {
    pub code: String,
    pub host: String,
    pub members: String,
    pub count: usize,
    pub mode: &'static str,
    pub state: &'static str,
    pub now_playing: String,
    pub age: String,
    pub ends: String,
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
    let rows = sessions
        .into_iter()
        .map(|s| GroupRow {
            host: s.host.unwrap_or_else(|| "—".into()),
            members: s.members.join(", "),
            count: s.member_count,
            mode: match s.mode {
                GroupMode::Jam => "Jam",
                GroupMode::ListenTogether => "Listen together",
            },
            state: match s.state {
                PlayState::Playing => "playing",
                PlayState::Paused => "paused",
                PlayState::Stopped => "stopped",
            },
            now_playing: match s.now_playing {
                Some(id) => titles
                    .get(&id)
                    .map(|(t, a)| format!("{t} — {a}"))
                    .unwrap_or_else(|| format!("track {id}")),
                None => "—".into(),
            },
            age: fmt_span(t - s.created_at),
            ends: fmt_time(Some(s.ends_at)),
            locked: s.locked,
            code: s.code,
        })
        .collect();
    Ok(render(&GroupsPage {
        c: Ctx::new(&st, &a, "groups", &f),
        rows,
        max_members: ws::max_members(&st.db).await,
        guest_join: crate::db::setting_bool(&st.db, "guest_join_enabled", false).await,
        max_minutes: super::system::int_setting(&st, "group_max_session_minutes", 240).await,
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
}

#[derive(Template)]
#[template(path = "admin/analysis.html")]
struct AnalysisPage {
    c: Ctx,
    running: bool,
    paused: bool,
    analyzed: u64,
    total: u64,
    failed: u64,
    percent: u64,
    workers: u32,
    max_workers: u32,
    autoplay_default: bool,
    weights: Vec<WeightRow>,
}

fn weight_map(w: &Weights) -> serde_json::Map<String, serde_json::Value> {
    match serde_json::to_value(w) {
        Ok(serde_json::Value::Object(m)) => m,
        _ => Default::default(),
    }
}

pub(crate) async fn analysis(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> Response {
    let s = recommend::status(&st);
    let w = weight_map(&recommend::weights(&st).await);
    let weights = WEIGHT_FIELDS
        .iter()
        .map(|(key, label, help)| WeightRow {
            key,
            label,
            help,
            value: w
                .get(*key)
                .and_then(serde_json::Value::as_f64)
                .map(|v| {
                    let s = format!("{v:.3}");
                    s.trim_end_matches('0').trim_end_matches('.').to_string()
                })
                .unwrap_or_default(),
        })
        .collect();
    render(&AnalysisPage {
        c: Ctx::new(&st, &a, "analysis", &f),
        running: s.running,
        paused: s.paused,
        analyzed: s.analyzed,
        total: s.total,
        failed: s.failed,
        percent: ((s.analyzed + s.failed) * 100)
            .checked_div(s.total)
            .map_or(100, |p| p.min(100)),
        workers: s.workers,
        max_workers: recommend::MAX_WORKERS,
        autoplay_default: recommend::autoplay_default(&st).await,
        weights,
    })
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
