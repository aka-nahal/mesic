//! WebSocket `/api/v1/ws` (Connect + group play) and the group REST API.
//!
//! Protocol: JSON text frames of `mesic_core::{ClientMsg, ServerMsg}` (tagged by `type`).
//! - Connect with `?token=<access JWT>` (or `Authorization: Bearer`), or a guest token from
//!   `POST /api/v1/group/{code}/guest`. The first message must be `Hello` with
//!   `version == WS_PROTOCOL_VERSION`; the server answers `Welcome`, then (accounts) the stored
//!   `Playback` and the user's `Devices`. `TimeSync` is answered at any time.
//! - Connect: `UpdatePlayback` reports this device's playback (the server stamps `device_id`),
//!   `Command` is forwarded to another connected device of the same user, `Transfer` pauses the
//!   old device and sends `Playback` (position advanced to now) to all devices; the device whose
//!   id equals `state.device_id` plays.
//! - Group: `GroupJoin { code }` joins (accounts; idempotent) and subscribes the connection; the
//!   server sends `GroupJoined { member_id }` and `Group { state }`, then every change. Every action
//!   is checked against the sender's rights in the session actor; refusals come back as
//!   `Error { code, message }` (`session_full`, `session_locked`, `forbidden`, `rate_limited`, ...).
//!   Starts are announced as `GroupScheduled` ~500 ms ahead in server time.
//!
//! One in-process [`Hub`]: a device registry per user and one actor task per group session
//! (mpsc commands in, broadcast events out, state persisted to SQLite and restored on start).
mod conn;
mod connect;
mod group;
mod join_page;
mod ratelimit;
mod rest;
#[cfg(test)]
mod sync_sim;
#[cfg(test)]
mod tests;

pub use group::autoplay_candidates;

use crate::state::AppState;
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use mesic_core::{GroupMode, GroupRecap, GroupState, Id, PlayState, ServerMsg, GROUP_MAX_MEMBERS};
use serde::Serialize;
use sqlx::SqlitePool;
use std::collections::HashMap;
use std::sync::atomic::AtomicU64;
use std::sync::{Arc, Mutex, RwLock};
use std::time::{Duration, Instant};
use tokio::sync::{broadcast, mpsc, oneshot, watch};

/// The WebSocket endpoint and the public `/join/{code}` invite page (not JSON routes).
pub fn router() -> Router<AppState> {
    Router::new()
        .route("/api/v1/ws", get(conn::ws_handler))
        .route("/join/{code}", get(join_page::join_page))
}

/// Group play REST API and the Connect device list (merged into the OpenAPI router).
pub fn api_routes() -> utoipa_axum::router::OpenApiRouter<AppState> {
    rest::routes()
}

/// Server clock in unix ms. Monotonic from hub start; `speed` > 1 only in simulations.
#[derive(Debug, Clone, Copy)]
pub struct Clock {
    epoch_ms: i64,
    start: Instant,
    speed: f64,
}

impl Clock {
    pub fn real() -> Self {
        Clock::scaled(1.0)
    }
    /// A clock running `speed` times faster than real time (for simulations).
    pub fn scaled(speed: f64) -> Self {
        let epoch_ms = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as i64;
        Clock {
            epoch_ms,
            start: Instant::now(),
            speed,
        }
    }
    pub fn now_ms(&self) -> i64 {
        self.epoch_ms + (self.start.elapsed().as_secs_f64() * 1000.0 * self.speed) as i64
    }
    /// Real instant at which this clock reads `ms`.
    pub fn instant_at(&self, ms: i64) -> tokio::time::Instant {
        let d = (ms - self.epoch_ms).max(0) as f64 / self.speed / 1000.0;
        tokio::time::Instant::from_std(self.start + Duration::from_secs_f64(d))
    }
    /// Real duration of `ms` clock milliseconds.
    pub fn real_duration(&self, ms: i64) -> Duration {
        Duration::from_secs_f64(ms.max(0) as f64 / self.speed / 1000.0)
    }
}

/// Typed refusal sent as `ServerMsg::Error` over the socket or as JSON `{error, code}` over REST.
#[derive(Debug, Clone, PartialEq)]
pub struct GroupError {
    pub code: &'static str,
    pub message: String,
}

impl GroupError {
    pub fn new(code: &'static str, message: impl Into<String>) -> Self {
        GroupError {
            code,
            message: message.into(),
        }
    }
    pub fn full() -> Self {
        Self::new("session_full", "Session is full")
    }
    pub fn forbidden(message: impl Into<String>) -> Self {
        Self::new("forbidden", message)
    }
    pub fn not_found() -> Self {
        Self::new("not_found", "Session not found")
    }
    pub fn bad(message: impl Into<String>) -> Self {
        Self::new("bad_message", message)
    }
    pub fn internal() -> Self {
        Self::new("internal", "Internal error")
    }
    pub fn to_msg(&self) -> ServerMsg {
        ServerMsg::Error {
            code: self.code.into(),
            message: self.message.clone(),
        }
    }
}

impl From<sqlx::Error> for GroupError {
    fn from(e: sqlx::Error) -> Self {
        tracing::error!("group db error: {e}");
        GroupError::internal()
    }
}

impl IntoResponse for GroupError {
    fn into_response(self) -> Response {
        let status = match self.code {
            "session_full" | "session_locked" => StatusCode::CONFLICT,
            "forbidden" | "banned" | "guest_join_disabled" => StatusCode::FORBIDDEN,
            "not_found" | "not_member" => StatusCode::NOT_FOUND,
            "rate_limited" => StatusCode::TOO_MANY_REQUESTS,
            "unauthorized" => StatusCode::UNAUTHORIZED,
            "internal" => StatusCode::INTERNAL_SERVER_ERROR,
            _ => StatusCode::BAD_REQUEST,
        };
        let body = serde_json::json!({ "error": self.message, "code": self.code });
        (status, axum::Json(body)).into_response()
    }
}

/// Who a group member is.
#[derive(Debug, Clone)]
pub(crate) struct MemberIdent {
    pub member_id: String,
    pub name: String,
    pub user_id: Option<Id>,
    pub guest: bool,
    /// Guests: hash of the client the guest pass was issued to (see `GuestClaims::org`).
    pub origin: Option<String>,
}

impl MemberIdent {
    pub fn user(id: Id, username: &str) -> Self {
        MemberIdent {
            member_id: user_member_id(id),
            name: username.to_string(),
            user_id: Some(id),
            guest: false,
            origin: None,
        }
    }
}

pub(crate) fn user_member_id(id: Id) -> String {
    format!("u{id}")
}

/// A message published by a session actor. `to` limits it to one member's connections;
/// `closes` tells receiving connections to drop their subscription afterwards.
#[derive(Debug, Clone)]
pub(crate) struct Event {
    pub to: Option<String>,
    pub json: Arc<str>,
    pub closes: bool,
}

#[derive(Clone)]
pub(crate) struct SessionHandle {
    pub tx: mpsc::Sender<group::Cmd>,
    pub events: broadcast::Sender<Event>,
    pub state: watch::Receiver<GroupState>,
    pub created_at_ms: i64,
    pub ends_at_ms: i64,
}

/// Live group session as shown in the admin panel.
#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct SessionSummary {
    pub code: String,
    pub mode: GroupMode,
    pub host: Option<String>,
    pub members: Vec<String>,
    pub member_count: usize,
    pub locked: bool,
    pub state: PlayState,
    pub now_playing: Option<Id>,
    /// Unix seconds.
    pub created_at: i64,
    /// Unix seconds (max session length).
    pub ends_at: i64,
}

/// Connect device registry + group session actors. Cheap to clone.
#[derive(Clone)]
pub struct Hub(Arc<HubInner>);

pub(crate) struct HubInner {
    db: SqlitePool,
    clock: RwLock<Clock>,
    sessions: Mutex<HashMap<String, SessionHandle>>,
    users: Mutex<HashMap<Id, connect::UserDevices>>,
    loaded: tokio::sync::OnceCell<()>,
    next_conn: AtomicU64,
}

impl Hub {
    pub fn new(db: SqlitePool) -> Self {
        Hub(Arc::new(HubInner {
            db,
            clock: RwLock::new(Clock::real()),
            sessions: Mutex::new(HashMap::new()),
            users: Mutex::new(HashMap::new()),
            loaded: tokio::sync::OnceCell::new(),
            next_conn: AtomicU64::new(1),
        }))
    }

    /// Replaces the clock (simulations only; call before any session exists).
    pub fn set_clock(&self, clock: Clock) {
        *self.0.clock.write().unwrap() = clock;
    }

    pub fn clock(&self) -> Clock {
        *self.0.clock.read().unwrap()
    }

    /// Server time in unix ms (the clock `TimeSync` reports).
    pub fn now_ms(&self) -> i64 {
        self.clock().now_ms()
    }

    pub(crate) fn db(&self) -> &SqlitePool {
        &self.0.db
    }

    /// Restores open sessions from SQLite once (called by every entry point).
    pub async fn ensure_loaded(&self) {
        self.0
            .loaded
            .get_or_init(|| async {
                if let Err(e) = group::restore(self).await {
                    tracing::error!("restoring group sessions: {e}");
                }
            })
            .await;
    }

    pub(crate) fn session(&self, code: &str) -> Option<SessionHandle> {
        self.0.sessions.lock().unwrap().get(code).cloned()
    }

    /// Sends a command to a session actor and waits for its reply.
    pub(crate) async fn call<T>(
        &self,
        code: &str,
        make: impl FnOnce(oneshot::Sender<T>) -> group::Cmd,
    ) -> Result<T, GroupError> {
        let h = self.session(code).ok_or_else(GroupError::not_found)?;
        let (tx, rx) = oneshot::channel();
        h.tx.send(make(tx))
            .await
            .map_err(|_| GroupError::not_found())?;
        rx.await.map_err(|_| GroupError::not_found())
    }

    /// Writes every live session to SQLite now.
    pub async fn flush_all(&self) {
        let codes: Vec<String> = self.0.sessions.lock().unwrap().keys().cloned().collect();
        for code in codes {
            let _ = self.call(&code, |reply| group::Cmd::Flush { reply }).await;
        }
    }
}

/// Live sessions for the admin panel.
pub fn list_sessions(hub: &Hub) -> Vec<SessionSummary> {
    let sessions = hub.0.sessions.lock().unwrap();
    let mut out: Vec<SessionSummary> = sessions
        .iter()
        .map(|(code, h)| {
            let st = h.state.borrow();
            SessionSummary {
                code: code.clone(),
                mode: st.mode,
                host: st
                    .members
                    .iter()
                    .find(|m| m.is_host)
                    .map(|m| m.name.clone()),
                members: st.members.iter().map(|m| m.name.clone()).collect(),
                member_count: st.members.len(),
                locked: st.locked,
                state: st.state,
                now_playing: st.now_playing.as_ref().map(|i| i.track_id),
                created_at: h.created_at_ms / 1000,
                ends_at: h.ends_at_ms / 1000,
            }
        })
        .collect();
    out.sort_by_key(|s| s.created_at);
    out
}

/// Ends a live session (admin). `None` when no such session is running.
pub async fn end_session(hub: &Hub, code: &str) -> Option<GroupRecap> {
    hub.ensure_loaded().await;
    let code = normalize_code(code);
    hub.call(&code, |reply| group::Cmd::End {
        reason: "ended_by_admin".into(),
        by: None,
        reply,
    })
    .await
    .ok()?
    .ok()
}

/// Session codes are case-insensitive.
pub(crate) fn normalize_code(code: &str) -> String {
    code.trim().to_ascii_uppercase()
}

/// Members allowed per session: the `group_max_members` setting, never above the hard limit.
pub(crate) async fn max_members(db: &SqlitePool) -> usize {
    crate::db::setting(db, "group_max_members")
        .await
        .and_then(|v| v.parse::<usize>().ok())
        .unwrap_or(GROUP_MAX_MEMBERS)
        .clamp(1, GROUP_MAX_MEMBERS)
}
