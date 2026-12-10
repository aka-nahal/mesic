//! Group play REST API (`/api/v1/group`) and the Connect device list (`GET /api/v1/devices`).
//! Everything live (queue, playback, chat) goes over the WebSocket.
use super::conn::{authenticate, bearer, issue_guest_token, Caller};
use super::{group::recap, normalize_code, GroupError, MemberIdent};
use crate::auth::{self, AuthUser, ClientIp};
use crate::db::{now, setting_bool};
use crate::state::AppState;
use axum::extract::{FromRequestParts, Path, Query, State};
use axum::http::request::Parts;
use axum::Json;
use mesic_core::*;
use serde::{Deserialize, Serialize};
use utoipa::{IntoParams, ToSchema};
use utoipa_axum::{router::OpenApiRouter, routes};

/// Documented routes (merged into the `/api/v1` OpenAPI router by `api::router`).
pub(super) fn routes() -> OpenApiRouter<AppState> {
    OpenApiRouter::new()
        .routes(routes!(list_devices))
        .routes(routes!(create))
        .routes(routes!(lookup))
        .routes(routes!(join))
        .routes(routes!(guest_join))
        .routes(routes!(leave))
        .routes(routes!(end))
        .routes(routes!(get_recap))
        .routes(routes!(save_playlist))
        .routes(routes!(session_track))
        .routes(routes!(session_stream_url))
        .routes(routes!(session_spectrum))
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
#[utoipa::path(get, path = "/api/v1/devices", tag = "connect", responses((status = 200, body = Vec<DeviceInfo>)))]
async fn list_devices(State(st): State<AppState>, user: AuthUser) -> Json<Vec<DeviceInfo>> {
    Json(st.hub.devices(user.id))
}

#[derive(Deserialize, ToSchema)]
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

#[derive(Serialize, ToSchema)]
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
#[utoipa::path(post, path = "/api/v1/group", tag = "group", request_body = CreateBody,
    responses((status = 200, body = Joined), (status = 400)))]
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

#[derive(Serialize, ToSchema)]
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
#[utoipa::path(get, path = "/api/v1/group/{code}", tag = "group", security(()), params(("code" = String, Path)),
    responses((status = 200, body = Lookup), (status = 404), (status = 429)))]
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
#[utoipa::path(post, path = "/api/v1/group/{code}/join", tag = "group", params(("code" = String, Path)),
    responses((status = 200, body = Joined), (status = 404), (status = 409, description = "session is full or locked")))]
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

#[derive(Deserialize, ToSchema)]
struct GuestBody {
    name: String,
}

#[derive(Serialize, ToSchema)]
struct GuestJoined {
    token: String,
    expires_at: i64,
    member_id: String,
    state: GroupState,
}

/// Hash identifying the client a guest pass goes to (IP + user agent), so a kick also bans
/// the passes that client asks for later.
fn guest_origin(ip: &str, headers: &axum::http::HeaderMap) -> String {
    let ua = headers
        .get(axum::http::header::USER_AGENT)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("");
    auth::sha256_hex(&format!("{ip}\0{ua}"))[..32].to_string()
}

/// `POST /api/v1/group/{code}/guest {name}` → a guest token scoped to this session
/// (only when the admin setting `guest_join_enabled` is on). The pass reserves nothing: the
/// guest becomes a member (and takes a slot) when its WebSocket sends `GroupJoin`.
#[utoipa::path(post, path = "/api/v1/group/{code}/guest", tag = "group", security(()), params(("code" = String, Path)),
    request_body = GuestBody, responses((status = 200, body = GuestJoined), (status = 403), (status = 404)))]
async fn guest_join(
    State(st): State<AppState>,
    ClientIp(ip): ClientIp,
    Path(code): Path<String>,
    headers: axum::http::HeaderMap,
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
    let origin = guest_origin(&ip, &headers);
    let (state, extra) = st
        .hub
        .call(&code, |reply| super::group::Cmd::Snapshot { reply })
        .await?;
    if extra.banned_origins.contains(&origin) {
        return Err(GroupError::new(
            "banned",
            "You were removed from this session",
        ));
    }
    if state.locked {
        return Err(GroupError::new("session_locked", "Session is locked"));
    }
    if state.members.len() >= super::max_members(&st.db).await {
        return Err(GroupError::full());
    }
    let member_id = format!("g{}", auth::random_token(6));
    let display = format!("{name} (guest)");
    let expires_at = h.ends_at_ms / 1000;
    Ok(Json(GuestJoined {
        token: issue_guest_token(&st, &code, &member_id, &display, &origin, expires_at),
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
#[utoipa::path(post, path = "/api/v1/group/{code}/leave", tag = "group", params(("code" = String, Path)),
    responses((status = 200, body = Object), (status = 404)))]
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
#[utoipa::path(post, path = "/api/v1/group/{code}/end", tag = "group", params(("code" = String, Path)),
    responses((status = 200, body = GroupRecap), (status = 403), (status = 404)))]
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
#[utoipa::path(get, path = "/api/v1/group/{code}/recap", tag = "group", params(("code" = String, Path)),
    responses((status = 200, body = GroupRecap), (status = 403), (status = 404)))]
async fn get_recap(
    State(st): State<AppState>,
    caller: Caller,
    Path(code): Path<String>,
) -> Result<Json<GroupRecap>, GroupError> {
    Ok(Json(
        member_recap(&st, &caller, &normalize_code(&code)).await?,
    ))
}

#[derive(Deserialize, Default, ToSchema)]
struct SaveBody {
    #[serde(default)]
    name: Option<String>,
}

/// `POST /api/v1/group/{code}/save-playlist {name?}` → `{playlist_id, track_count}`:
/// the tracks played in the session, as a playlist of the caller.
#[utoipa::path(post, path = "/api/v1/group/{code}/save-playlist", tag = "group", params(("code" = String, Path)),
    request_body(content = Option<SaveBody>), responses((status = 200, body = Object), (status = 400), (status = 403)))]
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

// ---------- session media (guests have no account token) ----------

/// The caller must be a current member of the live session `code`, and `track_id` must be
/// playing now or waiting in its queue.
async fn session_track_access(
    st: &AppState,
    caller: &Caller,
    code: &str,
    track_id: Id,
) -> Result<(), GroupError> {
    check_scope(caller, code)?;
    st.hub.ensure_loaded().await;
    let h = st.hub.session(code).ok_or_else(GroupError::not_found)?;
    let s = h.state.borrow().clone();
    let mid = caller.ident().member_id;
    if !s.members.iter().any(|m| m.id == mid) {
        return Err(GroupError::forbidden("You aren't in this session"));
    }
    if !s
        .now_playing
        .iter()
        .chain(&s.queue)
        .any(|i| i.track_id == track_id)
    {
        return Err(GroupError::forbidden(
            "This track isn't playing or queued in this session",
        ));
    }
    Ok(())
}

/// `GET /api/v1/group/{code}/tracks/{track_id}` (account or guest token): metadata of a
/// track that is playing or queued in the session.
#[utoipa::path(get, path = "/api/v1/group/{code}/tracks/{track_id}", tag = "group",
    params(("code" = String, Path), ("track_id" = i64, Path)),
    responses((status = 200, body = Track), (status = 403), (status = 404)))]
async fn session_track(
    State(st): State<AppState>,
    caller: Caller,
    Path((code, track_id)): Path<(String, Id)>,
) -> Result<Json<Track>, GroupError> {
    let code = normalize_code(&code);
    session_track_access(&st, &caller, &code, track_id).await?;
    let uid = caller.ident().user_id.unwrap_or(0);
    let r = sqlx::query(&format!("{} WHERE t.id = ?2", crate::api::TRACK_SELECT))
        .bind(uid)
        .bind(track_id)
        .fetch_optional(&st.db)
        .await?
        .ok_or_else(GroupError::not_found)?;
    Ok(Json(crate::api::track_row(&r)))
}

#[derive(Deserialize, IntoParams)]
struct TierQuery {
    /// low | normal | high | original (default normal)
    tier: Option<Tier>,
}

/// `GET /api/v1/group/{code}/stream-url/{track_id}?tier=` (account or guest token): a signed
/// stream URL for a track that is playing or queued in the session.
#[utoipa::path(get, path = "/api/v1/group/{code}/stream-url/{track_id}", tag = "group",
    params(("code" = String, Path), ("track_id" = i64, Path), TierQuery),
    responses((status = 200, body = StreamUrl), (status = 403), (status = 404)))]
async fn session_stream_url(
    State(st): State<AppState>,
    caller: Caller,
    Path((code, track_id)): Path<(String, Id)>,
    Query(q): Query<TierQuery>,
) -> Result<Json<StreamUrl>, GroupError> {
    let code = normalize_code(&code);
    session_track_access(&st, &caller, &code, track_id).await?;
    let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM tracks WHERE id = ?)")
        .bind(track_id)
        .fetch_one(&st.db)
        .await?;
    if !exists {
        return Err(GroupError::not_found());
    }
    let tier = q.tier.unwrap_or(Tier::Normal);
    if tier == Tier::Original && !setting_bool(&st.db, "allow_original", false).await {
        return Err(GroupError::forbidden("Original quality is disabled"));
    }
    let url = crate::stream::signed_url_with_info(&st, track_id, tier)
        .await?
        .ok_or_else(GroupError::not_found)?;
    Ok(Json(url))
}

/// `GET /api/v1/group/{code}/spectrum/{track_id}` (account or guest token): the visualizer
/// spectrum (binary "MSPC" v1, see `crate::spectrum`) of a track that is playing or queued in
/// the session.
#[utoipa::path(get, path = "/api/v1/group/{code}/spectrum/{track_id}", tag = "group",
    params(("code" = String, Path), ("track_id" = i64, Path)),
    responses((status = 200, content_type = "application/octet-stream"), (status = 304), (status = 403), (status = 404)))]
async fn session_spectrum(
    State(st): State<AppState>,
    caller: Caller,
    Path((code, track_id)): Path<(String, Id)>,
    headers: axum::http::HeaderMap,
) -> Result<axum::response::Response, GroupError> {
    let code = normalize_code(&code);
    session_track_access(&st, &caller, &code, track_id).await?;
    Ok(crate::spectrum::serve(&st, track_id, &headers).await)
}
