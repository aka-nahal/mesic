//! Subsonic authentication.
//!
//! Accepted, per request:
//! - `u` + `p` (plain or `enc:<hex>`): the account password (argon2, rate limited, verified
//!   results cached in memory for 10 minutes) or the user's Subsonic app password.
//! - `u` + `t` + `s`: `t = md5(app_password + s)`. The account password is stored as an argon2
//!   hash, so token auth uses a separate per-user *Subsonic app password*, set through
//!   `POST /api/v1/me/subsonic-password` and stored AES-256-GCM encrypted (key derived from the
//!   JWT secret; rotating JWT_SECRET invalidates stored app passwords).
//! - `apiKey` (OpenSubsonic apiKeyAuthentication): the app password itself, looked up by sha256
//!   (rate limited per client IP like the other mechanisms). App passwords are not unique across
//!   users; a key shared by several accounts identifies none of them and is refused.
use super::{Params, SubErr, SubResult};
use crate::auth::{random_token, rate_ok, sha256_hex, AuthUser};
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::{Aes256Gcm, Nonce};
use argon2::password_hash::rand_core::{OsRng, RngCore};
use axum::body::Bytes;
use axum::extract::State;
use axum::http::StatusCode;
use axum::Json;
use base64::Engine;
use hmac::{Hmac, Mac};
use md5::{Digest, Md5};
use mesic_core::Id;
use serde_json::Value;
use sha2::Sha256;
use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

const FAIL_LIMIT_PER_MIN: u32 = 10;
const CACHE_TTL: Duration = Duration::from_secs(600);

#[derive(Debug, Clone)]
pub struct SubUser {
    pub id: Id,
    pub username: String,
    pub admin: bool,
    pub downloads: bool,
}

fn key(st: &AppState) -> [u8; 32] {
    let mut m = <Hmac<Sha256> as Mac>::new_from_slice(&st.config.jwt_secret).expect("hmac key");
    m.update(b"mesic subsonic app password v1");
    m.finalize().into_bytes().into()
}

/// base64(nonce || AES-256-GCM(password)).
pub fn encrypt(st: &AppState, pw: &str) -> String {
    let cipher = Aes256Gcm::new_from_slice(&key(st)).expect("key len");
    let mut nonce = [0u8; 12];
    OsRng.fill_bytes(&mut nonce);
    let mut out = nonce.to_vec();
    out.extend(
        cipher
            .encrypt(Nonce::from_slice(&nonce), pw.as_bytes())
            .expect("aes-gcm encrypt"),
    );
    base64::engine::general_purpose::STANDARD.encode(out)
}

pub fn decrypt(st: &AppState, s: &str) -> Option<String> {
    let raw = base64::engine::general_purpose::STANDARD.decode(s).ok()?;
    if raw.len() < 12 {
        return None;
    }
    let cipher = Aes256Gcm::new_from_slice(&key(st)).ok()?;
    let pt = cipher
        .decrypt(Nonce::from_slice(&raw[..12]), &raw[12..])
        .ok()?;
    String::from_utf8(pt).ok()
}

fn ct_eq(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

pub fn md5_hex(s: &str) -> String {
    hex::encode(Md5::digest(s.as_bytes()))
}

/// Sets (or with `None` clears) a user's Subsonic app password.
pub async fn set_subsonic_password(st: &AppState, user_id: Id, pw: Option<&str>) -> AppResult<()> {
    let (enc, hash) = match pw {
        Some(p) => (Some(encrypt(st, p)), Some(sha256_hex(p))),
        None => (None, None),
    };
    sqlx::query("UPDATE users SET subsonic_password = ?, subsonic_key_hash = ? WHERE id = ?")
        .bind(enc)
        .bind(hash)
        .bind(user_id)
        .execute(&st.db)
        .await?;
    Ok(())
}

/// Body of `POST /api/v1/me/subsonic-password` (optional; empty body = random password).
#[derive(serde::Deserialize, utoipa::ToSchema)]
pub struct SetAppPassword {
    /// 8-128 characters.
    pub password: Option<String>,
}

/// The Subsonic credentials to enter in a client.
#[derive(serde::Serialize, utoipa::ToSchema)]
pub struct AppPassword {
    pub username: String,
    pub password: String,
}

/// `POST /api/v1/me/subsonic-password` (Bearer JWT). Body `{"password": "..."}` sets it; an empty
/// body generates a random one. Returns `{"username", "password"}`.
#[utoipa::path(post, path = "/api/v1/me/subsonic-password", tag = "subsonic",
    request_body(content = Option<SetAppPassword>, description = "empty body: generate a random app password"),
    responses((status = 200, body = AppPassword), (status = 400)))]
pub async fn set_password_route(
    State(st): State<AppState>,
    u: AuthUser,
    body: Bytes,
) -> AppResult<Json<AppPassword>> {
    let given = if body.iter().all(u8::is_ascii_whitespace) {
        None
    } else {
        let v: Value = serde_json::from_slice(&body)
            .map_err(|_| AppError::BadRequest("invalid JSON".into()))?;
        v.get("password")
            .and_then(Value::as_str)
            .map(String::from)
            .filter(|s| !s.is_empty())
    };
    let pw = match given {
        Some(p) if p.len() < 8 || p.len() > 128 => {
            return Err(AppError::BadRequest(
                "password must be 8-128 characters".into(),
            ))
        }
        Some(p) => p,
        None => random_token(18),
    };
    set_subsonic_password(&st, u.id, Some(&pw)).await?;
    Ok(Json(AppPassword {
        username: u.username,
        password: pw,
    }))
}

/// `DELETE /api/v1/me/subsonic-password`: disables token / apiKey auth for the user.
#[utoipa::path(delete, path = "/api/v1/me/subsonic-password", tag = "subsonic", responses((status = 204)))]
pub async fn clear_password_route(
    State(st): State<AppState>,
    u: AuthUser,
) -> AppResult<StatusCode> {
    set_subsonic_password(&st, u.id, None).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Verified `u`+`p` logins: sha256(user, password, stored hash) → verified at.
fn cache() -> &'static Mutex<HashMap<String, Instant>> {
    static C: OnceLock<Mutex<HashMap<String, Instant>>> = OnceLock::new();
    C.get_or_init(Default::default)
}

/// True when `key` already had `limit` failures this minute (does not count).
fn blocked(st: &AppState, key: &str, limit: u32) -> bool {
    st.login_attempts
        .lock()
        .unwrap()
        .get(key)
        .is_some_and(|(t, n)| t.elapsed() < Duration::from_secs(60) && *n >= limit)
}

type Row = (Id, String, String, bool, String, Option<String>);
const USER_SQL: &str = "SELECT id, username, role, downloads_enabled, password_hash, subsonic_password FROM users WHERE disabled = 0 AND ";

fn sub_user(r: &Row) -> SubUser {
    SubUser {
        id: r.0,
        username: r.1.clone(),
        admin: r.2 == "admin",
        downloads: r.3,
    }
}

pub async fn authenticate(st: &AppState, p: &Params, ip: &str) -> SubResult<SubUser> {
    if let Some(k) = p.get("apiKey") {
        if p.get("u").is_some() {
            return Err(SubErr::new(
                43,
                "Multiple conflicting authentication mechanisms provided",
            ));
        }
        let fail_key = format!("subsonic-apikey:{ip}");
        if blocked(st, &fail_key, FAIL_LIMIT_PER_MIN) {
            return Err(AppError::TooManyRequests.into());
        }
        let rows: Vec<Row> = sqlx::query_as(&format!("{USER_SQL}subsonic_key_hash = ? LIMIT 2"))
            .bind(sha256_hex(k))
            .fetch_all(&st.db)
            .await?;
        return match rows.as_slice() {
            [r] => Ok(sub_user(r)),
            _ => {
                rate_ok(st, &fail_key, FAIL_LIMIT_PER_MIN);
                Err(SubErr::new(44, "Invalid API key"))
            }
        };
    }
    let username = p.req("u")?;
    let row: Option<Row> = sqlx::query_as(&format!("{USER_SQL}username = ?"))
        .bind(username)
        .fetch_optional(&st.db)
        .await?;
    let app_pw = row
        .as_ref()
        .and_then(|r| r.5.as_deref())
        .and_then(|e| decrypt(st, e));

    if let (Some(t), Some(salt)) = (p.get("t"), p.get("s")) {
        let fail_key = format!("subsonic:{}", username.to_lowercase());
        if blocked(st, &fail_key, FAIL_LIMIT_PER_MIN) {
            return Err(AppError::TooManyRequests.into());
        }
        let ok = app_pw.as_deref().is_some_and(|pw| {
            ct_eq(
                md5_hex(&format!("{pw}{salt}")).as_bytes(),
                t.to_ascii_lowercase().as_bytes(),
            )
        });
        return match row {
            Some(r) if ok => Ok(sub_user(&r)),
            _ => {
                rate_ok(st, &fail_key, FAIL_LIMIT_PER_MIN);
                Err(SubErr::new(
                    40,
                    "Wrong username or token (token auth needs a Subsonic app password, set in your account)",
                ))
            }
        };
    }

    let raw = p.req("p")?;
    let pw = match raw.strip_prefix("enc:") {
        Some(h) => hex::decode(h)
            .ok()
            .and_then(|b| String::from_utf8(b).ok())
            .ok_or_else(SubErr::bad_auth)?,
        None => raw.to_string(),
    };
    if let Some(r) = &row {
        if app_pw
            .as_deref()
            .is_some_and(|a| ct_eq(a.as_bytes(), pw.as_bytes()))
        {
            return Ok(sub_user(r));
        }
        let ck = sha256_hex(&format!("{}\0{pw}\0{}", r.0, r.4));
        {
            let mut c = cache().lock().unwrap();
            match c.get(&ck) {
                Some(t) if t.elapsed() < CACHE_TTL => return Ok(sub_user(r)),
                Some(_) => {
                    c.remove(&ck);
                }
                None => {}
            }
        }
        crate::auth::check_login(st, ip, username, &pw).await?;
        let mut c = cache().lock().unwrap();
        if c.len() > 10_000 {
            c.retain(|_, t| t.elapsed() < CACHE_TTL);
        }
        c.insert(ck, Instant::now());
        return Ok(sub_user(r));
    }
    // Unknown user: same rate limiting / timing as a wrong password.
    crate::auth::check_login(st, ip, username, &pw).await?;
    Err(SubErr::bad_auth())
}
