//! One WebSocket connection: authentication, Hello, rate limiting, Connect messages and
//! forwarding of the joined group session's events.
use super::connect::text;
use super::ratelimit::Bucket;
use super::{group::Cmd, normalize_code, Event, GroupError, Hub, MemberIdent};
use crate::auth::{self, AuthUser};
use crate::state::AppState;
use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::{Query, State};
use axum::http::{header, HeaderMap};
use axum::response::{IntoResponse, Response};
use futures_util::{SinkExt, StreamExt};
use jsonwebtoken::{Algorithm, DecodingKey, EncodingKey, Header, Validation};
use mesic_core::*;
use serde::{Deserialize, Serialize};
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};
use tokio::sync::{broadcast, mpsc};

const PING_EVERY: Duration = Duration::from_secs(15);
/// A connection that sent nothing (not even a pong) for this long is closed.
const IDLE_TIMEOUT: Duration = Duration::from_secs(45);
const MAX_MESSAGE_BYTES: usize = 64 * 1024;
/// Rate-limited messages tolerated before the connection is closed.
const MAX_VIOLATIONS: u32 = 50;
/// The violation count starts over after this long without one.
const VIOLATION_RESET: Duration = Duration::from_secs(60);
/// The caller's login is re-checked at least this often (and at once after any revocation).
const AUTH_RECHECK: Duration = Duration::from_secs(60);

/// Guest token claims: signed with a key derived from the JWT secret, scoped to one session.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub(crate) struct GuestClaims {
    pub typ: String,
    pub code: String,
    pub mid: String,
    pub name: String,
    /// Hash of the client (IP + user agent) the pass was issued to: kicks ban it for the session.
    #[serde(default)]
    pub org: String,
    pub iat: i64,
    pub exp: i64,
}

fn guest_key(state: &AppState) -> Vec<u8> {
    let mut k = state.config.jwt_secret.clone();
    k.extend_from_slice(b"|group-guest");
    k
}

pub(crate) fn issue_guest_token(
    state: &AppState,
    code: &str,
    mid: &str,
    name: &str,
    origin: &str,
    exp: i64,
) -> String {
    let claims = GuestClaims {
        typ: "guest".into(),
        code: code.into(),
        mid: mid.into(),
        name: name.into(),
        org: origin.into(),
        iat: crate::db::now(),
        exp,
    };
    jsonwebtoken::encode(
        &Header::new(Algorithm::HS256),
        &claims,
        &EncodingKey::from_secret(&guest_key(state)),
    )
    .expect("guest token encodes")
}

pub(crate) fn decode_guest_token(state: &AppState, token: &str) -> Option<GuestClaims> {
    let mut v = Validation::new(Algorithm::HS256);
    v.leeway = 5;
    jsonwebtoken::decode::<GuestClaims>(token, &DecodingKey::from_secret(&guest_key(state)), &v)
        .ok()
        .map(|d| d.claims)
        .filter(|c| c.typ == "guest")
}

/// An authenticated caller: an account (access JWT) or a session guest (guest token).
#[derive(Debug, Clone)]
pub(crate) enum Caller {
    User(AuthUser),
    Guest(GuestClaims),
}

impl Caller {
    pub fn ident(&self) -> MemberIdent {
        match self {
            Caller::User(u) => MemberIdent::user(u.id, &u.username),
            Caller::Guest(g) => MemberIdent {
                member_id: g.mid.clone(),
                name: g.name.clone(),
                user_id: None,
                guest: true,
                origin: Some(g.org.clone()).filter(|o| !o.is_empty()),
            },
        }
    }
}

pub(crate) async fn authenticate(state: &AppState, token: &str) -> Result<Caller, GroupError> {
    let unauthorized = || GroupError::new("unauthorized", "Unauthorized");
    if let Ok(claims) = auth::decode_access_token(state, token) {
        return auth::user_from_claims(state, claims)
            .await
            .map(Caller::User)
            .map_err(|_| unauthorized());
    }
    decode_guest_token(state, token)
        .map(Caller::Guest)
        .ok_or_else(unauthorized)
}

pub(crate) fn bearer(headers: &HeaderMap) -> Option<&str> {
    headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.strip_prefix("Bearer "))
        .map(str::trim)
}

#[derive(Deserialize)]
pub(super) struct WsQuery {
    token: Option<String>,
}

/// `GET /api/v1/ws?token=<access JWT | guest token>`.
pub(super) async fn ws_handler(
    State(state): State<AppState>,
    Query(q): Query<WsQuery>,
    headers: HeaderMap,
    ws: WebSocketUpgrade,
) -> Response {
    state.hub.ensure_loaded().await;
    let Some(token) = q.token.as_deref().or_else(|| bearer(&headers)) else {
        return GroupError::new("unauthorized", "Unauthorized").into_response();
    };
    let caller = match authenticate(&state, token).await {
        Ok(c) => c,
        Err(e) => return e.into_response(),
    };
    ws.max_message_size(MAX_MESSAGE_BYTES)
        .on_upgrade(move |socket| run(state, caller, socket))
}

struct GroupSub {
    code: String,
    member_id: String,
    rx: broadcast::Receiver<Event>,
}

struct Conn {
    state: AppState,
    caller: Caller,
    out: mpsc::Sender<Message>,
    conn_id: u64,
    /// Set after Hello.
    device: Option<String>,
    group: Option<GroupSub>,
    bucket: Bucket,
    violations: u32,
    last_violation: Instant,
    /// `state.auth_epoch` at the last login check, and when that check ran.
    auth_epoch: u64,
    auth_checked: Instant,
}

async fn recv_group(g: &mut Option<GroupSub>) -> Result<Event, broadcast::error::RecvError> {
    match g {
        Some(g) => g.rx.recv().await,
        None => std::future::pending().await,
    }
}

async fn run(state: AppState, caller: Caller, socket: WebSocket) {
    let (mut sink, mut stream) = socket.split();
    let (out, mut out_rx) = mpsc::channel::<Message>(256);
    let writer = tokio::spawn(async move {
        while let Some(m) = out_rx.recv().await {
            let close = matches!(m, Message::Close(_));
            if sink.send(m).await.is_err() || close {
                break;
            }
        }
    });
    let conn_id = state.hub.0.next_conn.fetch_add(1, Ordering::Relaxed);
    let auth_epoch = state.auth_epoch.load(Ordering::Relaxed);
    let mut c = Conn {
        state,
        caller,
        out,
        conn_id,
        device: None,
        group: None,
        bucket: Bucket::new(30.0, 15.0),
        violations: 0,
        last_violation: Instant::now(),
        auth_epoch,
        auth_checked: Instant::now(),
    };
    let mut ping = tokio::time::interval(PING_EVERY);
    ping.tick().await;
    let mut last_rx = Instant::now();
    loop {
        tokio::select! {
            m = stream.next() => match m {
                Some(Ok(Message::Text(t))) => {
                    last_rx = Instant::now();
                    if !c.on_text(t.as_str()).await {
                        break;
                    }
                }
                Some(Ok(Message::Binary(_))) => {
                    last_rx = Instant::now();
                    c.send(&GroupError::bad("Binary frames are not supported").to_msg()).await;
                }
                Some(Ok(Message::Close(_))) | Some(Err(_)) | None => break,
                Some(Ok(_)) => last_rx = Instant::now(),
            },
            ev = recv_group(&mut c.group) => c.on_event(ev).await,
            _ = ping.tick() => {
                if last_rx.elapsed() > IDLE_TIMEOUT || !c.auth_ok().await {
                    break;
                }
                let _ = c.out.send(Message::Ping(Vec::new().into())).await;
            }
        }
    }
    c.cleanup().await;
    drop(c);
    let _ = tokio::time::timeout(Duration::from_secs(1), writer).await;
}

impl Conn {
    fn hub(&self) -> &Hub {
        &self.state.hub
    }

    async fn send(&self, msg: &ServerMsg) {
        let _ = self.out.send(text(msg)).await;
    }

    async fn send_err(&self, e: GroupError) {
        self.send(&e.to_msg()).await;
    }

    /// Re-checks the caller's login when a revocation happened since the last check or the
    /// last check is older than [`AUTH_RECHECK`]. On failure sends `unauthorized` and a Close.
    async fn auth_ok(&mut self) -> bool {
        let epoch = self.state.auth_epoch.load(Ordering::Relaxed);
        if epoch == self.auth_epoch && self.auth_checked.elapsed() < AUTH_RECHECK {
            return true;
        }
        let ok = match &self.caller {
            Caller::User(u) => auth::still_valid(&self.state, u).await,
            Caller::Guest(g) => g.exp >= crate::db::now(),
        };
        self.auth_epoch = epoch;
        self.auth_checked = Instant::now();
        if !ok {
            self.send_err(GroupError::new("unauthorized", "Unauthorized"))
                .await;
            let _ = self.out.send(Message::Close(None)).await;
        }
        ok
    }

    /// Handles one text frame; false closes the connection.
    async fn on_text(&mut self, t: &str) -> bool {
        if !self.auth_ok().await {
            return false;
        }
        if !self.bucket.take() {
            if self.last_violation.elapsed() >= VIOLATION_RESET {
                self.violations = 0;
            }
            self.last_violation = Instant::now();
            self.violations += 1;
            if self.violations > MAX_VIOLATIONS {
                return false;
            }
            self.send_err(GroupError::new("rate_limited", "Slow down"))
                .await;
            return true;
        }
        let msg: ClientMsg = match serde_json::from_str(t) {
            Ok(m) => m,
            Err(e) => {
                let mut m = e.to_string();
                m.truncate(200);
                self.send_err(GroupError::bad(format!("Invalid message: {m}")))
                    .await;
                return true;
            }
        };
        match msg {
            ClientMsg::TimeSync { t0 } => {
                let t1 = self.hub().now_ms();
                self.send(&ServerMsg::TimeSync { t0, t1 }).await;
            }
            ClientMsg::Hello {
                version,
                device_name,
                platform,
            } => return self.hello(version, &device_name, &platform).await,
            _ if self.device.is_none() => {
                self.send_err(GroupError::new("hello_required", "Send Hello first"))
                    .await
            }
            ClientMsg::UpdatePlayback { state } => {
                let r = self
                    .account()
                    .and_then(|(uid, dev)| self.hub().update_playback(uid, &dev, state));
                if let Err(e) = r {
                    self.send_err(e).await;
                }
            }
            ClientMsg::Command {
                target_device,
                command,
            } => {
                let r = self
                    .account()
                    .and_then(|(uid, dev)| self.hub().command(uid, &dev, &target_device, command));
                if let Err(e) = r {
                    self.send_err(e).await;
                }
            }
            ClientMsg::Transfer { target_device } => {
                let r = self
                    .account()
                    .and_then(|(uid, dev)| self.hub().transfer(uid, &dev, &target_device));
                if let Err(e) = r {
                    self.send_err(e).await;
                }
            }
            ClientMsg::GroupJoin { code } => {
                if let Err(e) = self.group_join(&code).await {
                    self.send_err(e).await;
                }
            }
            ClientMsg::GroupLeave => {
                let Some(g) = self.group.take() else {
                    self.send_err(GroupError::new("not_in_group", "Not in a group session"))
                        .await;
                    return true;
                };
                if let Err(e) = self.hub().leave(&g.code, &g.member_id).await {
                    self.send_err(e).await;
                }
            }
            msg => {
                let Some(g) = &self.group else {
                    self.send_err(GroupError::new("not_in_group", "Not in a group session"))
                        .await;
                    return true;
                };
                let (code, member_id) = (g.code.clone(), g.member_id.clone());
                let r = self
                    .hub()
                    .call(&code, |reply| Cmd::Action {
                        member_id,
                        msg,
                        reply,
                    })
                    .await
                    .and_then(|r| r);
                if let Err(e) = r {
                    self.send_err(e).await;
                }
            }
        }
        true
    }

    /// (user id, device id) for Connect messages; guests have no devices.
    fn account(&self) -> Result<(Id, String), GroupError> {
        match (&self.caller, &self.device) {
            (Caller::User(u), Some(d)) => Ok((u.id, d.clone())),
            _ => Err(GroupError::forbidden("Guests can't use Connect")),
        }
    }

    async fn hello(&mut self, version: u32, name: &str, platform: &str) -> bool {
        if version != WS_PROTOCOL_VERSION {
            self.send_err(GroupError::new(
                "unsupported_version",
                format!("Protocol version {WS_PROTOCOL_VERSION} required"),
            ))
            .await;
            let _ = self.out.send(Message::Close(None)).await;
            return false;
        }
        if self.device.is_some() {
            self.send_err(GroupError::bad("Hello already sent")).await;
            return true;
        }
        let name: String = name
            .trim()
            .chars()
            .filter(|c| !c.is_control())
            .take(100)
            .collect();
        let platform: String = platform
            .trim()
            .chars()
            .filter(|c| !c.is_control())
            .take(32)
            .collect();
        let now = self.hub().now_ms();
        match self.caller.clone() {
            Caller::User(u) => {
                let device_id = u
                    .device_id
                    .clone()
                    .unwrap_or_else(|| format!("tmp-{}", auth::random_token(9)));
                self.device = Some(device_id.clone());
                self.send(&ServerMsg::Welcome {
                    version: WS_PROTOCOL_VERSION,
                    device_id: device_id.clone(),
                    server_time_ms: now,
                })
                .await;
                let name = if name.is_empty() {
                    "Unknown device".into()
                } else {
                    name
                };
                let playback = self
                    .hub()
                    .device_hello(
                        u.id,
                        &device_id,
                        &name,
                        &platform,
                        self.conn_id,
                        self.out.clone(),
                    )
                    .await;
                if let Some(state) = playback {
                    self.send(&ServerMsg::Playback { state }).await;
                }
            }
            Caller::Guest(g) => {
                self.device = Some(g.mid.clone());
                self.send(&ServerMsg::Welcome {
                    version: WS_PROTOCOL_VERSION,
                    device_id: g.mid.clone(),
                    server_time_ms: now,
                })
                .await;
            }
        }
        true
    }

    async fn group_join(&mut self, code: &str) -> Result<(), GroupError> {
        let code = normalize_code(code);
        if let Caller::Guest(g) = &self.caller {
            if g.code != code {
                return Err(GroupError::forbidden(
                    "This guest pass is for another session",
                ));
            }
        }
        if let Some(g) = self.group.take() {
            if let Some(h) = self.hub().session(&g.code) {
                // Awaited: a dropped Detach would leave the member "connected" forever.
                let _ =
                    h.tx.send(Cmd::Detach {
                        member_id: g.member_id,
                    })
                    .await;
            }
        }
        let who = self.caller.ident();
        let member_id = who.member_id.clone();
        self.hub().join(&code, who).await?;
        // Subscribe before attaching so no event is missed.
        let h = self
            .hub()
            .session(&code)
            .ok_or_else(GroupError::not_found)?;
        let rx = h.events.subscribe();
        let mid = member_id.clone();
        let state = self
            .hub()
            .call(&code, |reply| Cmd::Attach {
                member_id: mid,
                reply,
            })
            .await??;
        self.group = Some(GroupSub {
            code,
            member_id: member_id.clone(),
            rx,
        });
        self.send(&ServerMsg::GroupJoined { member_id }).await;
        self.send(&ServerMsg::Group { state }).await;
        Ok(())
    }

    async fn on_event(&mut self, ev: Result<Event, broadcast::error::RecvError>) {
        match ev {
            Ok(e) => {
                let Some(g) = &self.group else { return };
                if e.to.as_ref().is_some_and(|to| *to != g.member_id) {
                    return;
                }
                let _ = self
                    .out
                    .send(Message::Text(e.json.to_string().into()))
                    .await;
                if e.closes {
                    self.group = None;
                }
            }
            Err(broadcast::error::RecvError::Lagged(_)) => {
                // Too slow to keep up: resend the full state.
                let st = self
                    .group
                    .as_ref()
                    .and_then(|g| self.hub().session(&g.code))
                    .map(|h| h.state.borrow().clone());
                if let Some(state) = st {
                    self.send(&ServerMsg::Group { state }).await;
                }
            }
            Err(broadcast::error::RecvError::Closed) => self.group = None,
        }
    }

    async fn cleanup(&mut self) {
        if let Some(g) = self.group.take() {
            if let Some(h) = self.hub().session(&g.code) {
                let _ =
                    h.tx.send(Cmd::Detach {
                        member_id: g.member_id,
                    })
                    .await;
            }
        }
        if let (Caller::User(u), Some(d)) = (&self.caller, &self.device) {
            self.hub().device_bye(u.id, d, self.conn_id);
        }
    }
}
