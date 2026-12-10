//! Authentication: argon2 passwords, JWT access + rotated refresh tokens (apps),
//! cookie sessions (admin panel and web player), login rate limiting and axum extractors.
use crate::db::now;
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use argon2::password_hash::rand_core::{OsRng, RngCore};
use argon2::password_hash::{PasswordHash, PasswordHasher, PasswordVerifier, SaltString};
use argon2::Argon2;
use axum::extract::{ConnectInfo, FromRequestParts};
use axum::http::request::Parts;
use axum::http::{header, HeaderMap, HeaderValue};
use axum::response::{IntoResponse, Redirect, Response};
use base64::Engine;
use jsonwebtoken::{Algorithm, DecodingKey, EncodingKey, Header, Validation};
use mesic_core::{Id, LoginRequest, Role, TokenPair, User};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::net::SocketAddr;
use std::sync::OnceLock;
use std::time::{Duration, Instant};

pub const ACCESS_TTL: i64 = 15 * 60;
pub const REFRESH_TTL: i64 = 30 * 24 * 3600;
pub const SESSION_TTL: i64 = 7 * 24 * 3600;
pub const SESSION_COOKIE: &str = "mesic_session";
/// Web player session cookie (a `sessions` row of kind 'player'; never valid for the admin panel).
pub const PLAYER_COOKIE: &str = "mesic_player";
pub const PLAYER_SESSION_TTL: i64 = 30 * 24 * 3600;
const LOGIN_LIMIT_PER_MIN: u32 = 10;

/// Random URL-safe token with `bytes` bytes of entropy.
pub fn random_token(bytes: usize) -> String {
    let mut b = vec![0u8; bytes];
    OsRng.fill_bytes(&mut b);
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(b)
}

/// Hex sha256 (used to store tokens hashed).
pub fn sha256_hex(s: &str) -> String {
    hex::encode(Sha256::digest(s.as_bytes()))
}

/// Argon2id hash of a password (CPU heavy: call from `spawn_blocking` or via `create_user`).
pub fn hash_password(pw: &str) -> anyhow::Result<String> {
    let salt = SaltString::generate(&mut OsRng);
    Ok(Argon2::default()
        .hash_password(pw.as_bytes(), &salt)
        .map_err(|e| anyhow::anyhow!("{e}"))?
        .to_string())
}

fn verify_hash(pw: &str, hash: &str) -> bool {
    PasswordHash::new(hash)
        .map(|h| Argon2::default().verify_password(pw.as_bytes(), &h).is_ok())
        .unwrap_or(false)
}

pub fn parse_role(s: &str) -> Role {
    if s == "admin" {
        Role::Admin
    } else {
        Role::User
    }
}

/// Creates a user (password hashed off the async runtime). Errors if the username exists.
pub async fn create_user(
    state: &AppState,
    username: &str,
    password: &str,
    role: Role,
) -> AppResult<Id> {
    let username = username.trim();
    if username.is_empty() || username.len() > 64 || password.len() < 4 {
        return Err(AppError::BadRequest("invalid username or password".into()));
    }
    let pw = password.to_string();
    let hash = tokio::task::spawn_blocking(move || hash_password(&pw)).await??;
    let role = if role == Role::Admin { "admin" } else { "user" };
    let r = sqlx::query(
        "INSERT INTO users(username, password_hash, role, created_at) VALUES (?, ?, ?, ?)",
    )
    .bind(username)
    .bind(hash)
    .bind(role)
    .bind(now())
    .execute(&state.db)
    .await;
    match r {
        Ok(r) => Ok(r.last_insert_rowid()),
        Err(sqlx::Error::Database(e)) if e.is_unique_violation() => {
            Err(AppError::BadRequest("username taken".into()))
        }
        Err(e) => Err(e.into()),
    }
}

/// Sets a user's password and revokes their refresh tokens and sessions.
pub async fn set_password(state: &AppState, user_id: Id, password: &str) -> AppResult<()> {
    if password.len() < 4 {
        return Err(AppError::BadRequest("password too short".into()));
    }
    let pw = password.to_string();
    let hash = tokio::task::spawn_blocking(move || hash_password(&pw)).await??;
    sqlx::query("UPDATE users SET password_hash = ? WHERE id = ?")
        .bind(hash)
        .bind(user_id)
        .execute(&state.db)
        .await?;
    sqlx::query("DELETE FROM refresh_tokens WHERE user_id = ?")
        .bind(user_id)
        .execute(&state.db)
        .await?;
    sqlx::query("DELETE FROM sessions WHERE user_id = ?")
        .bind(user_id)
        .execute(&state.db)
        .await?;
    // A generated first-admin password is replaced now: stop nagging about it.
    sqlx::query("DELETE FROM settings WHERE key = ? AND value = ?")
        .bind(KEY_GENERATED_PASSWORD)
        .bind(user_id.to_string())
        .execute(&state.db)
        .await?;
    revoke_access_tokens(state, user_id).await?;
    Ok(())
}

/// Invalidates every access JWT of the user issued so far (bumps the token generation) and
/// tells open WebSocket connections to re-check their login.
pub async fn revoke_access_tokens(state: &AppState, user_id: Id) -> AppResult<()> {
    sqlx::query("UPDATE users SET token_gen = token_gen + 1 WHERE id = ?")
        .bind(user_id)
        .execute(&state.db)
        .await?;
    state.auth_changed();
    Ok(())
}

/// Setting holding the id of the first admin while it still has the password generated at
/// startup (no ADMIN_PASSWORD); removed by [`set_password`] for that user.
pub const KEY_GENERATED_PASSWORD: &str = "admin_password_generated";

/// Creates the first admin from ADMIN_USER/ADMIN_PASSWORD when no users exist
/// (generates and logs a password if none is configured). Runs only on an empty users table, so
/// ADMIN_PASSWORD is never re-applied on restart: a password changed in the panel stays.
pub async fn bootstrap_admin(state: &AppState) -> anyhow::Result<()> {
    let count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM users")
        .fetch_one(&state.db)
        .await?;
    if count > 0 {
        return Ok(());
    }
    let user = state
        .config
        .admin_user
        .clone()
        .unwrap_or_else(|| "admin".into());
    let (pw, generated) = match &state.config.admin_password {
        Some(p) => (p.clone(), false),
        None => {
            let p = random_token(12);
            // Console only: kept out of the admin log viewer and its download.
            tracing::warn!(
                target: crate::admin::logs::CONSOLE_ONLY,
                "no ADMIN_PASSWORD set; created admin '{user}' with password: {p}"
            );
            (p, true)
        }
    };
    let id = create_user(state, &user, &pw, Role::Admin)
        .await
        .map_err(|e| anyhow::anyhow!("{e:?}"))?;
    if generated {
        crate::db::set_setting(&state.db, KEY_GENERATED_PASSWORD, &id.to_string()).await?;
    }
    tracing::info!("created admin user '{user}'");
    Ok(())
}

/// Counts an attempt for `key`; false when over `limit` per minute.
pub fn rate_ok(state: &AppState, key: &str, limit: u32) -> bool {
    let mut m = state.login_attempts.lock().unwrap();
    let now = Instant::now();
    if m.len() > 10_000 {
        m.retain(|_, (t, _)| now.duration_since(*t) < Duration::from_secs(60));
    }
    let e = m.entry(key.to_string()).or_insert((now, 0));
    if now.duration_since(e.0) >= Duration::from_secs(60) {
        *e = (now, 0);
    }
    e.1 += 1;
    e.1 <= limit
}

/// Client IP from the connection (not from spoofable headers).
pub fn client_ip(parts_ext: &axum::http::Extensions) -> String {
    parts_ext
        .get::<ConnectInfo<SocketAddr>>()
        .map(|c| c.0.ip().to_string())
        .unwrap_or_else(|| "unknown".into())
}

/// Rate-limited username/password check (10/min per username, 30/min per IP). Used by API and admin logins.
pub async fn check_login(
    state: &AppState,
    ip: &str,
    username: &str,
    password: &str,
) -> AppResult<User> {
    let uname = username.trim().to_lowercase();
    if !rate_ok(state, &format!("u:{uname}"), LOGIN_LIMIT_PER_MIN)
        | !rate_ok(state, &format!("ip:{ip}"), LOGIN_LIMIT_PER_MIN * 3)
    {
        return Err(AppError::TooManyRequests);
    }
    let row: Option<(Id, String, String, String)> = sqlx::query_as(
        "SELECT id, username, password_hash, role FROM users WHERE username = ? AND disabled = 0",
    )
    .bind(username.trim())
    .fetch_optional(&state.db)
    .await?;
    static DUMMY: OnceLock<String> = OnceLock::new();
    let pw = password.to_string();
    let (hash, found) = match &row {
        Some(r) => (r.2.clone(), true),
        // Verify against a dummy hash so unknown users take the same time.
        None => (
            DUMMY
                .get_or_init(|| hash_password("dummy-password").unwrap())
                .clone(),
            false,
        ),
    };
    let ok = tokio::task::spawn_blocking(move || verify_hash(&pw, &hash)).await?;
    match row {
        Some((id, username, _, role)) if ok && found => Ok(User {
            id,
            username,
            role: parse_role(&role),
        }),
        _ => Err(AppError::Unauthorized),
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Claims {
    pub sub: Id,
    pub role: String,
    /// Device id (apps); None for other clients.
    pub did: Option<String>,
    /// The user's token generation at issue time (`users.token_gen`).
    #[serde(default)]
    pub gen: i64,
    pub iat: i64,
    pub exp: i64,
}

/// Signs a 15-minute access JWT for token generation `gen` (`users.token_gen`).
pub fn issue_access_token(
    state: &AppState,
    user: &User,
    device_id: Option<&str>,
    gen: i64,
) -> anyhow::Result<String> {
    let t = now();
    let role = if user.role == Role::Admin {
        "admin"
    } else {
        "user"
    };
    let claims = Claims {
        sub: user.id,
        role: role.into(),
        did: device_id.map(String::from),
        gen,
        iat: t,
        exp: t + ACCESS_TTL,
    };
    Ok(jsonwebtoken::encode(
        &Header::new(Algorithm::HS256),
        &claims,
        &EncodingKey::from_secret(&state.config.jwt_secret),
    )?)
}

/// Verifies an access JWT's signature and expiry.
pub fn decode_access_token(state: &AppState, token: &str) -> AppResult<Claims> {
    let mut v = Validation::new(Algorithm::HS256);
    v.leeway = 5;
    jsonwebtoken::decode::<Claims>(
        token,
        &DecodingKey::from_secret(&state.config.jwt_secret),
        &v,
    )
    .map(|d| d.claims)
    .map_err(|_| AppError::Unauthorized)
}

/// Issues an access + refresh pair; the refresh token joins `family` (a new one when `None`).
async fn issue_pair(
    state: &AppState,
    user: User,
    device_id: Option<String>,
    family: Option<String>,
) -> AppResult<TokenPair> {
    let refresh = random_token(32);
    let family = family.unwrap_or_else(|| random_token(16));
    let gen: i64 = sqlx::query_scalar("SELECT token_gen FROM users WHERE id = ?")
        .bind(user.id)
        .fetch_one(&state.db)
        .await?;
    sqlx::query("INSERT INTO refresh_tokens(token_hash, user_id, device_id, expires_at, created_at, family) VALUES (?, ?, ?, ?, ?, ?)")
        .bind(sha256_hex(&refresh)).bind(user.id).bind(&device_id).bind(now() + REFRESH_TTL).bind(now()).bind(&family)
        .execute(&state.db).await?;
    Ok(TokenPair {
        access_token: issue_access_token(state, &user, device_id.as_deref(), gen)?,
        refresh_token: refresh,
        expires_in: ACCESS_TTL,
        device_id,
        user,
    })
}

/// App login: checks the password, creates/updates the device row (matched by name) and returns tokens.
pub async fn login(state: &AppState, ip: &str, req: &LoginRequest) -> AppResult<TokenPair> {
    let user = check_login(state, ip, &req.username, &req.password).await?;
    let name: String = req
        .device_name
        .as_deref()
        .unwrap_or("Unknown device")
        .trim()
        .chars()
        .take(100)
        .collect();
    let existing: Option<String> =
        sqlx::query_scalar("SELECT id FROM devices WHERE user_id = ? AND name = ? AND revoked = 0")
            .bind(user.id)
            .bind(&name)
            .fetch_optional(&state.db)
            .await?;
    let device_id = match existing {
        Some(id) => {
            sqlx::query("UPDATE devices SET last_seen = ? WHERE id = ?")
                .bind(now())
                .bind(&id)
                .execute(&state.db)
                .await?;
            id
        }
        None => {
            let id = random_token(12);
            sqlx::query("INSERT INTO devices(id, user_id, name, download_key, created_at, last_seen, last_checkin) VALUES (?, ?, ?, ?, ?, ?, ?)")
                .bind(&id).bind(user.id).bind(&name).bind(random_token(32)).bind(now()).bind(now()).bind(now())
                .execute(&state.db).await?;
            id
        }
    };
    sqlx::query("DELETE FROM refresh_tokens WHERE expires_at < ?")
        .bind(now())
        .execute(&state.db)
        .await?;
    sqlx::query("DELETE FROM refresh_used WHERE expires_at < ?")
        .bind(now())
        .execute(&state.db)
        .await?;
    issue_pair(state, user, Some(device_id), None).await
}

/// Exchanges a refresh token for a new pair (the old one is consumed). Presenting an already
/// consumed token again revokes its whole family: one of the two holders is not the owner.
pub async fn refresh(state: &AppState, token: &str) -> AppResult<TokenPair> {
    let hash = sha256_hex(token);
    let row: Option<(Id, String, String, Option<String>, String, i64)> = sqlx::query_as(
        "DELETE FROM refresh_tokens WHERE token_hash = ? AND expires_at > ? RETURNING user_id, \
         (SELECT username FROM users WHERE id = user_id), (SELECT role FROM users WHERE id = user_id), device_id, \
         COALESCE(family, token_hash), expires_at",
    )
    .bind(&hash).bind(now()).fetch_optional(&state.db).await?;
    let Some((uid, username, role, device_id, family, expires_at)) = row else {
        let reused: Option<(String, Id)> =
            sqlx::query_as("SELECT family, user_id FROM refresh_used WHERE token_hash = ?")
                .bind(&hash)
                .fetch_optional(&state.db)
                .await?;
        if let Some((family, uid)) = reused {
            tracing::warn!("reused refresh token of user {uid}: revoking its token family");
            sqlx::query("DELETE FROM refresh_tokens WHERE COALESCE(family, token_hash) = ?")
                .bind(&family)
                .execute(&state.db)
                .await?;
        }
        return Err(AppError::Unauthorized);
    };
    sqlx::query(
        "INSERT OR IGNORE INTO refresh_used(token_hash, family, user_id, expires_at) VALUES (?, ?, ?, ?)",
    )
    .bind(&hash)
    .bind(&family)
    .bind(uid)
    .bind(expires_at)
    .execute(&state.db)
    .await?;
    let ok: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM users WHERE id = ? AND disabled = 0) AND \
         (? IS NULL OR EXISTS(SELECT 1 FROM devices WHERE id = ? AND revoked = 0))",
    )
    .bind(uid)
    .bind(&device_id)
    .bind(&device_id)
    .fetch_one(&state.db)
    .await?;
    if !ok {
        return Err(AppError::Unauthorized);
    }
    if let Some(d) = &device_id {
        sqlx::query("UPDATE devices SET last_seen = ? WHERE id = ?")
            .bind(now())
            .bind(d)
            .execute(&state.db)
            .await?;
    }
    issue_pair(
        state,
        User {
            id: uid,
            username,
            role: parse_role(&role),
        },
        device_id,
        Some(family),
    )
    .await
}

/// Revokes one refresh token of the user and every access token issued so far (other
/// devices get a 401 and silently refresh).
pub async fn logout(state: &AppState, user_id: Id, token: &str) -> AppResult<()> {
    sqlx::query("DELETE FROM refresh_tokens WHERE token_hash = ? AND user_id = ?")
        .bind(sha256_hex(token))
        .bind(user_id)
        .execute(&state.db)
        .await?;
    revoke_access_tokens(state, user_id).await
}

/// Authenticated app user (from `Authorization: Bearer <jwt>`). 401 otherwise.
#[derive(Debug, Clone)]
pub struct AuthUser {
    pub id: Id,
    pub username: String,
    pub role: Role,
    pub device_id: Option<String>,
    /// Token generation the access token was issued for.
    pub token_gen: i64,
    /// Authenticated by the web player cookie (not a Bearer token).
    pub via_cookie: bool,
}

impl AuthUser {
    pub fn user(&self) -> User {
        User {
            id: self.id,
            username: self.username.clone(),
            role: self.role,
        }
    }
}

const LIVE_USER_SQL: &str =
    "SELECT username, role FROM users WHERE id = ? AND disabled = 0 AND token_gen = ? AND \
     (? IS NULL OR EXISTS(SELECT 1 FROM devices WHERE id = ? AND user_id = users.id AND revoked = 0))";

/// Resolves claims to a live user (exists, not disabled, token generation current, device not revoked).
pub async fn user_from_claims(state: &AppState, c: Claims) -> AppResult<AuthUser> {
    let row: Option<(String, String)> = sqlx::query_as(LIVE_USER_SQL)
        .bind(c.sub)
        .bind(c.gen)
        .bind(&c.did)
        .bind(&c.did)
        .fetch_optional(&state.db)
        .await?;
    let (username, role) = row.ok_or(AppError::Unauthorized)?;
    Ok(AuthUser {
        id: c.sub,
        username,
        role: parse_role(&role),
        device_id: c.did,
        token_gen: c.gen,
        via_cookie: false,
    })
}

/// Whether the login behind `u` is still valid with the same role (for long-lived connections).
pub async fn still_valid(state: &AppState, u: &AuthUser) -> bool {
    let row: Result<Option<(String, String)>, _> = sqlx::query_as(LIVE_USER_SQL)
        .bind(u.id)
        .bind(u.token_gen)
        .bind(&u.device_id)
        .bind(&u.device_id)
        .fetch_optional(&state.db)
        .await;
    match row {
        Ok(Some((_, role))) => parse_role(&role) == u.role,
        Ok(None) => false,
        // A database hiccup is not a revocation.
        Err(_) => true,
    }
}

impl FromRequestParts<AppState> for AuthUser {
    type Rejection = AppError;
    /// `Authorization: Bearer <jwt>`, else the web player cookie. A request that carries an
    /// Authorization header is never authenticated by the cookie.
    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, AppError> {
        if !parts.headers.contains_key(header::AUTHORIZATION) {
            if let Some(token) = cookie_value(&parts.headers, PLAYER_COOKIE) {
                return player_session_user(state, parts, &token).await;
            }
        }
        let token = parts
            .headers
            .get(header::AUTHORIZATION)
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.strip_prefix("Bearer "))
            .ok_or(AppError::Unauthorized)?;
        let claims = decode_access_token(state, token.trim())?;
        user_from_claims(state, claims).await
    }
}

/// Web player cookie login. State-changing requests must come from this origin (CSRF defence on
/// top of SameSite=Strict); 403 otherwise.
async fn player_session_user(state: &AppState, parts: &Parts, token: &str) -> AppResult<AuthUser> {
    let row: Option<(Id, String, String, i64)> = sqlx::query_as(
        "SELECT u.id, u.username, u.role, u.token_gen FROM sessions s JOIN users u ON u.id = s.user_id \
         WHERE s.token_hash = ? AND s.kind = 'player' AND s.expires_at > ? AND u.disabled = 0",
    )
    .bind(sha256_hex(token))
    .bind(now())
    .fetch_optional(&state.db)
    .await?;
    let (id, username, role, token_gen) = row.ok_or(AppError::Unauthorized)?;
    if crate::admin::check_origin(parts, state).is_err() {
        return Err(AppError::Forbidden);
    }
    Ok(AuthUser {
        id,
        username,
        role: parse_role(&role),
        device_id: None,
        token_gen,
        via_cookie: true,
    })
}

/// Authenticated admin (Bearer JWT only: the web player cookie is refused with 403). 401 when
/// not logged in, 403 when not admin.
#[derive(Debug, Clone)]
pub struct AdminUser(pub AuthUser);

impl FromRequestParts<AppState> for AdminUser {
    type Rejection = AppError;
    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, AppError> {
        let u = AuthUser::from_request_parts(parts, state).await?;
        if u.role != Role::Admin || u.via_cookie {
            return Err(AppError::Forbidden);
        }
        Ok(AdminUser(u))
    }
}

// ---------- Cookie sessions (admin panel, web player) ----------

/// Whether the admin cookie gets `Secure`: PUBLIC_URL is https, or the request reached the
/// reverse proxy over HTTPS (`X-Forwarded-Proto: https`). Trusting the header is safe here: a
/// spoofed value only makes the client's own cookie stricter.
fn secure_cookie(state: &AppState, headers: &HeaderMap) -> bool {
    state.config.public_url.starts_with("https://")
        || headers
            .get("x-forwarded-proto")
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.split(',').next())
            .is_some_and(|v| v.trim().eq_ignore_ascii_case("https"))
}

/// The two cookie session kinds (`sessions.kind`), each with its own cookie.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionKind {
    /// Admin panel (`mesic_session`, admins only).
    Admin,
    /// Web player (`mesic_player`, any user; /api/v1 only).
    Player,
}

impl SessionKind {
    fn cookie(self) -> &'static str {
        match self {
            SessionKind::Admin => SESSION_COOKIE,
            SessionKind::Player => PLAYER_COOKIE,
        }
    }
    fn db(self) -> &'static str {
        match self {
            SessionKind::Admin => "admin",
            SessionKind::Player => "player",
        }
    }
    fn ttl(self) -> i64 {
        match self {
            SessionKind::Admin => SESSION_TTL,
            SessionKind::Player => PLAYER_SESSION_TTL,
        }
    }
}

fn cookie(
    state: &AppState,
    headers: &HeaderMap,
    kind: SessionKind,
    value: &str,
    max_age: i64,
) -> HeaderValue {
    let secure = if secure_cookie(state, headers) {
        "; Secure"
    } else {
        ""
    };
    HeaderValue::from_str(&format!(
        "{}={value}; Path=/; HttpOnly; SameSite=Strict; Max-Age={max_age}{secure}",
        kind.cookie()
    ))
    .expect("valid cookie")
}

/// Creates an admin panel session for `user_id`; returns the `Set-Cookie` header value to send
/// (`headers`: the login request's, for `X-Forwarded-Proto`).
pub async fn create_session(
    state: &AppState,
    user_id: Id,
    headers: &HeaderMap,
) -> AppResult<HeaderValue> {
    create_session_of(state, SessionKind::Admin, user_id, headers).await
}

/// Creates a session of `kind`; returns the `Set-Cookie` header value to send.
pub async fn create_session_of(
    state: &AppState,
    kind: SessionKind,
    user_id: Id,
    headers: &HeaderMap,
) -> AppResult<HeaderValue> {
    let token = random_token(32);
    sqlx::query("DELETE FROM sessions WHERE expires_at < ?")
        .bind(now())
        .execute(&state.db)
        .await?;
    sqlx::query(
        "INSERT INTO sessions(token_hash, user_id, expires_at, created_at, kind) VALUES (?, ?, ?, ?, ?)",
    )
    .bind(sha256_hex(&token))
    .bind(user_id)
    .bind(now() + kind.ttl())
    .bind(now())
    .bind(kind.db())
    .execute(&state.db)
    .await?;
    Ok(cookie(state, headers, kind, &token, kind.ttl()))
}

/// Deletes the request's admin session; returns the `Set-Cookie` value that clears the cookie.
pub async fn destroy_session(state: &AppState, headers: &HeaderMap) -> AppResult<HeaderValue> {
    destroy_session_of(state, SessionKind::Admin, headers).await
}

/// Deletes the request's session of `kind`; returns the `Set-Cookie` value that clears it.
pub async fn destroy_session_of(
    state: &AppState,
    kind: SessionKind,
    headers: &HeaderMap,
) -> AppResult<HeaderValue> {
    if let Some(t) = cookie_value(headers, kind.cookie()) {
        sqlx::query("DELETE FROM sessions WHERE token_hash = ? AND kind = ?")
            .bind(sha256_hex(&t))
            .bind(kind.db())
            .execute(&state.db)
            .await?;
    }
    Ok(cookie(state, headers, kind, "", 0))
}

/// Value of the admin session cookie, if present.
pub fn session_token(headers: &HeaderMap) -> Option<String> {
    cookie_value(headers, SESSION_COOKIE)
}

/// Value of cookie `name`, if present and not empty.
pub fn cookie_value(headers: &HeaderMap, name: &str) -> Option<String> {
    headers
        .get_all(header::COOKIE)
        .iter()
        .filter_map(|v| v.to_str().ok())
        .flat_map(|v| v.split(';'))
        .find_map(|c| {
            c.trim()
                .strip_prefix(name)?
                .strip_prefix('=')
                .map(String::from)
        })
        .filter(|t| !t.is_empty())
}

/// Admin panel user from the session cookie. Redirects to /admin/login when missing/expired, 403 when not admin
/// (also 403 for API clients that send `Authorization` instead of a panel session).
#[derive(Debug, Clone)]
pub struct AdminSession(pub User);

impl FromRequestParts<AppState> for AdminSession {
    type Rejection = Response;
    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, Response> {
        let Some(token) = session_token(&parts.headers) else {
            if parts.headers.contains_key(header::AUTHORIZATION) {
                return Err(AppError::Forbidden.into_response());
            }
            return Err(Redirect::to("/admin/login").into_response());
        };
        let row: Option<(Id, String, String)> = sqlx::query_as(
            "SELECT u.id, u.username, u.role FROM sessions s JOIN users u ON u.id = s.user_id \
             WHERE s.token_hash = ? AND s.kind = 'admin' AND s.expires_at > ? AND u.disabled = 0",
        )
        .bind(sha256_hex(&token))
        .bind(now())
        .fetch_optional(&state.db)
        .await
        .map_err(|e| AppError::from(e).into_response())?;
        let Some((id, username, role)) = row else {
            return Err(Redirect::to("/admin/login").into_response());
        };
        let role = parse_role(&role);
        if role != Role::Admin {
            return Err(AppError::Forbidden.into_response());
        }
        Ok(AdminSession(User { id, username, role }))
    }
}

/// Client IP of the TCP peer (requires `into_make_service_with_connect_info`), "unknown" otherwise.
pub struct ClientIp(pub String);

impl<S: Send + Sync> FromRequestParts<S> for ClientIp {
    type Rejection = std::convert::Infallible;
    async fn from_request_parts(parts: &mut Parts, _: &S) -> Result<Self, Self::Rejection> {
        Ok(ClientIp(client_ip(&parts.extensions)))
    }
}
