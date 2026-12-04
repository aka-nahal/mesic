//! Group play REST API (`/api/v1/group`) and the Connect device list (`GET /api/v1/devices`).
//! Everything live (queue, playback, chat) goes over the WebSocket.
use super::conn::{authenticate, bearer, issue_guest_token, Caller};
use super::{group::recap, normalize_code, GroupError, MemberIdent};
use crate::auth::{self, AuthUser, ClientIp};
use crate::db::{now, setting_bool};
use crate::state::AppState;
use axum::extract::{FromRequestParts, Path, State};
use axum::http::request::Parts;
use axum::routing::{get, post};
use axum::{Json, Router};
use mesic_core::*;
use serde::{Deserialize, Serialize};

pub(super) fn routes() -> Router<AppState> {
    Router::new()
        .route("/api/v1/devices", get(list_devices))
        .route("/api/v1/group", post(create))
        .route("/api/v1/group/{code}", get(lookup))
        .route("/api/v1/group/{code}/join", post(join))
        .route("/api/v1/group/{code}/guest", post(guest_join))
        .route("/api/v1/group/{code}/leave", post(leave))
        .route("/api/v1/group/{code}/end", post(end))
        .route("/api/v1/group/{code}/recap", get(get_recap))
        .route("/api/v1/group/{code}/save-playlist", post(save_playlist))
}

impl FromRequestParts<AppState> for Caller {
    type Rejection = GroupError;
    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, GroupError> {
        let token = bearer(&parts.headers)
            .ok_or_else(|| GroupError::new("unauthorized", "Unauthorized"))?;
        authenticate(state, token).await
    }
}

/// `GET /api/v1/devices`: the caller's connected devices (Connect device picker).
async fn list_devices(State(st): State<AppState>, user: AuthUser) -> Json<Vec<DeviceInfo>> {
    Json(st.hub.devices(user.id))
}

#[derive(Deserialize)]
struct CreateBody {
    mode: GroupMode,
    #[serde(default)]
    track_ids: Vec<Id>,
    #[serde(default)]
    preset: Option<PermissionPreset>,
    /// Overrides `preset`.
    #[serde(default)]
    permissions: Option<GroupPermissions>,
}

#[derive(Serialize)]
struct Joined {
    code: String,
    share_url: String,
    member_id: String,
    state: GroupState,
}

fn share_url(st: &AppState, code: &str) -> String {
    format!("{}/join/{code}", st.config.public_url)
}

/// `POST /api/v1/group` → `{code, share_url, member_id, state}`; the caller hosts.
async fn create(
    State(st): State<AppState>,
    user: AuthUser,
    Json(b): Json<CreateBody>,
) -> Result<Json<Joined>, GroupError> {
    if b.track_ids.len() > 200 {
        return Err(GroupError::bad("At most 200 tracks"));
    }
    let perms = b
        .permissions
        .unwrap_or_else(|| GroupPermissions::preset(b.preset.unwrap_or_default()));
    if perms.max_queued_per_member > 100 {
        return Err(GroupError::bad("max_queued_per_member must be at most 100"));
    }
    let host = MemberIdent::user(user.id, &user.username);
    let member_id = host.member_id.clone();
    let state = st
        .hub
        .create_session(host, b.mode, perms, &b.track_ids)
        .await?;
    Ok(Json(Joined {
        share_url: share_url(&st, &state.code),
        code: state.code.clone(),
        member_id,
        state,
    }))
}

#[derive(Serialize)]
struct Lookup {
    code: String,
    mode: GroupMode,
    host: Option<String>,
    member_count: usize,
    max_members: usize,
    locked: bool,
    full: bool,
    guest_join_enabled: bool,
}

/// `GET /api/v1/group/{code}`: invite code lookup (no login needed, rate-limited per IP).
async fn lookup(
    State(st): State<AppState>,
    ClientIp(ip): ClientIp,
    Path(code): Path<String>,
) -> Result<Json<Lookup>, GroupError> {
    if !auth::rate_ok(&st, &format!("group-lookup:{ip}"), 60) {
        return Err(GroupError::new("rate_limited", "Too many requests"));
    }
    st.hub.ensure_loaded().await;
    let code = normalize_code(&code);
    let h = st.hub.session(&code).ok_or_else(GroupError::not_found)?;
    let s = h.state.borrow().clone();
    let max = super::max_members(&st.db).await;
    Ok(Json(Lookup {
        code,
        mode: s.mode,
        host: s.members.iter().find(|m| m.is_host).map(|m| m.name.clone()),
        member_count: s.members.len(),
        max_members: max,
        locked: s.locked,
        full: s.members.len() >= max,
        guest_join_enabled: setting_bool(&st.db, "guest_join_enabled", false).await,
    }))
}

/// `POST /api/v1/group/{code}/join` (account) → `{code, share_url, member_id, state}`.
async fn join(
    State(st): State<AppState>,
    user: AuthUser,
    Path(code): Path<String>,
) -> Result<Json<Joined>, GroupError> {
    st.hub.ensure_loaded().await;
    let code = normalize_code(&code);
    let who = MemberIdent::user(user.id, &user.username);
    let member_id = who.member_id.clone();
    let state = st.hub.join(&code, who).await?;
    Ok(Json(Joined {
        share_url: share_url(&st, &code),
        code,
        member_id,
        state,
    }))
}

#[derive(Deserialize)]
struct GuestBody {
    name: String,
}

#[derive(Serialize)]
struct GuestJoined {
    token: String,
    expires_at: i64,
    member_id: String,
    state: GroupState,
}

/// `POST /api/v1/group/{code}/guest {name}` → a guest token scoped to this session
/// (only when the admin setting `guest_join_enabled` is on).
async fn guest_join(
    State(st): State<AppState>,
    ClientIp(ip): ClientIp,
    Path(code): Path<String>,
    Json(b): Json<GuestBody>,
) -> Result<Json<GuestJoined>, GroupError> {
    if !setting_bool(&st.db, "guest_join_enabled", false).await {
        return Err(GroupError::new(
            "guest_join_disabled",
            "Guest join is disabled on this server",
        ));
    }
    if !auth::rate_ok(&st, &format!("group-guest:{ip}"), 10) {
        return Err(GroupError::new("rate_limited", "Too many requests"));
    }
    let name: String = b.name.trim().chars().filter(|c| !c.is_control()).collect();
    if name.is_empty() || name.chars().count() > 32 {
        return Err(GroupError::bad("Name must be 1-32 characters"));
    }
    st.hub.ensure_loaded().await;
    let code = normalize_code(&code);
    let h = st.hub.session(&code).ok_or_else(GroupError::not_found)?;
    let member_id = format!("g{}", auth::random_token(6));
    let who = MemberIdent {
        member_id: member_id.clone(),
        name: format!("{name} (guest)"),
        user_id: None,
        guest: true,
    };
    let state = st.hub.join(&code, who.clone()).await?;
    let expires_at = h.ends_at_ms / 1000;
    Ok(Json(GuestJoined {
        token: issue_guest_token(&st, &code, &member_id, &who.name, expires_at),
        expires_at,
        member_id,
        state,
    }))
}

fn check_scope(caller: &Caller, code: &str) -> Result<(), GroupError> {
    match caller {
        Caller::Guest(g) if g.code != code => Err(GroupError::forbidden(
            "This guest pass is for another session",
        )),
        _ => Ok(()),
    }
}

/// `POST /api/v1/group/{code}/leave` (account or guest token).
async fn leave(
    State(st): State<AppState>,
    caller: Caller,
    Path(code): Path<String>,
) -> Result<Json<serde_json::Value>, GroupError> {
    st.hub.ensure_loaded().await;
    let code = normalize_code(&code);
    check_scope(&caller, &code)?;
    st.hub.leave(&code, &caller.ident().member_id).await?;
    Ok(Json(serde_json::json!({ "ok": true })))
}

/// `POST /api/v1/group/{code}/end` (host only) → recap.
async fn end(
    State(st): State<AppState>,
    user: AuthUser,
    Path(code): Path<String>,
) -> Result<Json<GroupRecap>, GroupError> {
    st.hub.ensure_loaded().await;
    let code = normalize_code(&code);
    let by = Some(super::user_member_id(user.id));
    let recap = st
        .hub
        .call(&code, |reply| super::group::Cmd::End {
            reason: "ended_by_host".into(),
            by,
            reply,
        })
        .await??;
    Ok(Json(recap))
}

/// Recap for anyone who was a member (live or ended session).
async fn member_recap(
    st: &AppState,
    caller: &Caller,
    code: &str,
) -> Result<GroupRecap, GroupError> {
    check_scope(caller, code)?;
    st.hub.ensure_loaded().await;
    let (s, x, ended) = st.hub.snapshot(code).await?;
    if !x.ever_members.contains(&caller.ident().member_id) {
        return Err(GroupError::forbidden("You weren't in this session"));
    }
    Ok(recap(&s, &x, ended.unwrap_or_else(now)))
}

/// `GET /api/v1/group/{code}/recap`.
async fn get_recap(
    State(st): State<AppState>,
    caller: Caller,
    Path(code): Path<String>,
) -> Result<Json<GroupRecap>, GroupError> {
    Ok(Json(
        member_recap(&st, &caller, &normalize_code(&code)).await?,
    ))
}

#[derive(Deserialize, Default)]
struct SaveBody {
    #[serde(default)]
    name: Option<String>,
}

/// `POST /api/v1/group/{code}/save-playlist {name?}` → `{playlist_id, track_count}`:
/// the tracks played in the session, as a playlist of the caller.
async fn save_playlist(
    State(st): State<AppState>,
    user: AuthUser,
    Path(code): Path<String>,
    body: Option<Json<SaveBody>>,
) -> Result<Json<serde_json::Value>, GroupError> {
    let code = normalize_code(&code);
    let caller = Caller::User(user.clone());
    let r = member_recap(&st, &caller, &code).await?;
    if r.tracks_played.is_empty() {
        return Err(GroupError::bad("Nothing was played in this session"));
    }
    let name = body
        .and_then(|b| b.0.name)
        .map(|n| n.trim().chars().take(200).collect::<String>())
        .filter(|n| !n.is_empty())
        .unwrap_or_else(|| format!("Group session {code}"));
    let t = now();
    let mut tx = st.db.begin().await?;
    let id = sqlx::query(
        "INSERT INTO playlists(owner_id, name, created_at, updated_at) VALUES (?, ?, ?, ?)",
    )
    .bind(user.id)
    .bind(&name)
    .bind(t)
    .bind(t)
    .execute(&mut *tx)
    .await?
    .last_insert_rowid();
    let mut n = 0i64;
    for track in &r.tracks_played {
        let ins = sqlx::query(
            "INSERT INTO playlist_tracks(playlist_id, position, track_id, added_by, added_at) \
             SELECT ?, ?, id, ?, ? FROM tracks WHERE id = ?",
        )
        .bind(id)
        .bind(n)
        .bind(user.id)
        .bind(t)
        .bind(track)
        .execute(&mut *tx)
        .await?;
        n += ins.rows_affected() as i64;
    }
    tx.commit().await?;
    Ok(Json(
        serde_json::json!({ "playlist_id": id, "track_count": n }),
    ))
}
