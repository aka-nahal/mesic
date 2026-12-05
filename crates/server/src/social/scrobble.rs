//! Scrobbling to ListenBrainz and Last.fm.
//!
//! A reported play that qualifies (track >= 30 s, listened >= 50 % or >= 4 min) is queued in
//! `scrobble_queue`, one row per linked service. A single background worker sends due rows and
//! reschedules failures with exponential backoff, so scrobbles made while a service (or the
//! server's network) is down go out later. The queue is capped per user.
//!
//! Last.fm is enabled by its API key and shared secret, set in the admin panel (Settings,
//! Integrations) and read at use time. Env `LISTENBRAINZ_API_URL`, `LASTFM_API_URL` and
//! `LASTFM_AUTH_URL` override the service endpoints.
use crate::auth::AuthUser;
use crate::db::now;
use crate::error::{AppError, AppResult};
use crate::integrations;
use crate::state::AppState;
use axum::extract::{Query, State};
use axum::Json;
use md5::{Digest, Md5};
use mesic_core::*;
use serde::Deserialize;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::Duration;
use utoipa::IntoParams;

const BATCH: usize = 50;
const MAX_QUEUED_PER_USER: i64 = 5000;
const MAX_ATTEMPTS: i64 = 25;
/// Last.fm rejects scrobbles older than 14 days.
const LASTFM_MAX_AGE: i64 = 14 * 86_400;

#[derive(Debug, Clone)]
pub struct ScrobbleConfig {
    pub listenbrainz_url: String,
    pub lastfm_url: String,
    pub lastfm_auth_url: String,
}

impl ScrobbleConfig {
    pub fn from_env() -> Self {
        let env = |k: &str| std::env::var(k).ok().filter(|v| !v.trim().is_empty());
        ScrobbleConfig {
            listenbrainz_url: env("LISTENBRAINZ_API_URL")
                .unwrap_or_else(|| "https://api.listenbrainz.org".into())
                .trim_end_matches('/')
                .to_string(),
            lastfm_url: env("LASTFM_API_URL")
                .unwrap_or_else(|| "https://ws.audioscrobbler.com/2.0/".into()),
            lastfm_auth_url: env("LASTFM_AUTH_URL")
                .unwrap_or_else(|| "https://www.last.fm/api/auth/".into()),
        }
    }
}

/// Scrobble worker state, held in `AppState`.
pub struct Runtime {
    wake: tokio::sync::Notify,
    started: AtomicBool,
    cfg: Mutex<ScrobbleConfig>,
}

impl Default for Runtime {
    fn default() -> Self {
        Runtime {
            wake: tokio::sync::Notify::new(),
            started: AtomicBool::new(false),
            cfg: Mutex::new(ScrobbleConfig::from_env()),
        }
    }
}

impl Runtime {
    pub fn config(&self) -> ScrobbleConfig {
        self.cfg.lock().unwrap().clone()
    }
    /// Replaces the endpoints (tests).
    pub fn set_config(&self, c: ScrobbleConfig) {
        *self.cfg.lock().unwrap() = c;
    }
}

/// The standard rule: track at least 30 s, and listened to half of it or 4 minutes.
pub fn eligible(duration_ms: i64, listened_ms: i64) -> bool {
    duration_ms >= 30_000 && (listened_ms * 2 >= duration_ms || listened_ms >= 240_000)
}

/// Starts the background worker (idempotent; must run inside a Tokio runtime).
pub fn spawn(st: &AppState) {
    if st.social.started.swap(true, Ordering::SeqCst) {
        return;
    }
    let st = st.clone();
    tokio::spawn(async move {
        loop {
            match process_due(&st).await {
                Ok(n) if n >= BATCH => continue,
                Ok(_) => {}
                Err(e) => tracing::warn!("scrobble worker: {e:#}"),
            }
            tokio::select! {
                _ = st.social.wake.notified() => {}
                _ = tokio::time::sleep(Duration::from_secs(60)) => {}
            }
        }
    });
}

/// Hook for a newly inserted `plays` row: queues scrobbles for the user's linked services.
/// Never fails the caller; errors are logged.
pub async fn on_play(st: &AppState, play_id: Id) {
    if let Err(e) = queue_play(st, play_id).await {
        tracing::warn!("queue scrobble: {e:#}");
    }
}

async fn queue_play(st: &AppState, play_id: Id) -> anyhow::Result<()> {
    let row: Option<(Id, Id, i64, i64, i64)> = sqlx::query_as(
        "SELECT p.user_id, p.track_id, p.played_at, p.listened_ms, t.duration_ms FROM plays p JOIN tracks t ON t.id = p.track_id WHERE p.id = ?",
    )
    .bind(play_id).fetch_optional(&st.db).await?;
    let Some((uid, tid, at, listened, dur)) = row else {
        return Ok(());
    };
    if !eligible(dur, listened) {
        return Ok(());
    }
    let lastfm_on = integrations::lastfm(&st.db).await.is_some();
    let services: Vec<String> =
        sqlx::query_scalar("SELECT service FROM scrobble_tokens WHERE user_id = ?")
            .bind(uid)
            .fetch_all(&st.db)
            .await?;
    let t = now();
    let mut queued = false;
    for s in services {
        if s == "lastfm" && !lastfm_on {
            continue;
        }
        sqlx::query("INSERT INTO scrobble_queue(user_id, service, play_id, track_id, listened_at, next_try_at, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)")
            .bind(uid).bind(&s).bind(play_id).bind(tid).bind(at).bind(t).bind(t).execute(&st.db).await?;
        queued = true;
    }
    if queued {
        sqlx::query(
            "DELETE FROM scrobble_queue WHERE user_id = ?1 AND id NOT IN \
            (SELECT id FROM scrobble_queue WHERE user_id = ?1 ORDER BY id DESC LIMIT ?2)",
        )
        .bind(uid)
        .bind(MAX_QUEUED_PER_USER)
        .execute(&st.db)
        .await?;
        spawn(st);
        st.social.wake.notify_one();
    }
    Ok(())
}

enum SendError {
    Retry(String),
    Fatal(String),
}

struct Item {
    id: Id,
    user_id: Id,
    service: String,
    play_id: Option<Id>,
    listened_at: i64,
    attempts: i64,
    title: String,
    artist: String,
    album: String,
    duration_ms: i64,
    token: Option<String>,
}

type ItemRow = (
    Id,
    String,
    Option<Id>,
    i64,
    i64,
    String,
    String,
    String,
    i64,
    Option<String>,
);

/// Sends every due queue row once. Returns how many rows were claimed.
pub async fn process_due(st: &AppState) -> anyhow::Result<usize> {
    let t = now();
    // Claim rows by pushing them out 5 minutes so a concurrent pass skips them.
    let ids: Vec<Id> = sqlx::query_scalar(
        "UPDATE scrobble_queue SET next_try_at = ?1 + 300 WHERE id IN \
         (SELECT id FROM scrobble_queue WHERE next_try_at <= ?1 ORDER BY id LIMIT ?2) RETURNING id",
    )
    .bind(t)
    .bind(BATCH as i64)
    .fetch_all(&st.db)
    .await?;
    let cfg = st.social.config();
    let lastfm = integrations::lastfm(&st.db).await;
    for id in &ids {
        let r: Option<ItemRow> = sqlx::query_as(
            "SELECT q.user_id, q.service, q.play_id, q.listened_at, q.attempts, t.title, ar.name, al.title, t.duration_ms, tok.token \
             FROM scrobble_queue q JOIN tracks t ON t.id = q.track_id JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id \
             LEFT JOIN scrobble_tokens tok ON tok.user_id = q.user_id AND tok.service = q.service WHERE q.id = ?",
        )
        .bind(id).fetch_optional(&st.db).await?;
        let Some(r) = r else { continue };
        let it = Item {
            id: *id,
            user_id: r.0,
            service: r.1,
            play_id: r.2,
            listened_at: r.3,
            attempts: r.4,
            title: r.5,
            artist: r.6,
            album: r.7,
            duration_ms: r.8,
            token: r.9,
        };
        let res = match (&it.token, it.service.as_str()) {
            (None, _) => Err(SendError::Fatal("service unlinked".into())),
            (Some(tok), "listenbrainz") => send_listenbrainz(st, &cfg, tok, &it).await,
            (Some(tok), "lastfm") => match &lastfm {
                Some((key, secret)) => send_lastfm(st, &cfg, key, secret, tok, &it).await,
                None => Err(SendError::Fatal("Last.fm not configured".into())),
            },
            _ => Err(SendError::Fatal("unknown service".into())),
        };
        match res {
            Ok(()) => {
                sqlx::query("DELETE FROM scrobble_queue WHERE id = ?")
                    .bind(it.id)
                    .execute(&st.db)
                    .await?;
                if let Some(p) = it.play_id {
                    sqlx::query("UPDATE plays SET scrobbled = 1 WHERE id = ?")
                        .bind(p)
                        .execute(&st.db)
                        .await?;
                }
            }
            Err(SendError::Fatal(e)) => {
                tracing::info!(
                    "dropping {} scrobble for user {}: {e}",
                    it.service,
                    it.user_id
                );
                sqlx::query("DELETE FROM scrobble_queue WHERE id = ?")
                    .bind(it.id)
                    .execute(&st.db)
                    .await?;
            }
            Err(SendError::Retry(e)) => {
                let attempts = it.attempts + 1;
                let too_old = it.service == "lastfm" && it.listened_at < now() - LASTFM_MAX_AGE;
                if attempts >= MAX_ATTEMPTS || too_old {
                    tracing::info!("giving up {} scrobble {}: {e}", it.service, it.id);
                    sqlx::query("DELETE FROM scrobble_queue WHERE id = ?")
                        .bind(it.id)
                        .execute(&st.db)
                        .await?;
                } else {
                    let delay = (60i64 << attempts.min(12)).min(6 * 3600);
                    sqlx::query("UPDATE scrobble_queue SET attempts = ?, next_try_at = ?, last_error = ? WHERE id = ?")
                        .bind(attempts).bind(now() + delay).bind(e.chars().take(300).collect::<String>()).bind(it.id)
                        .execute(&st.db).await?;
                }
            }
        }
    }
    Ok(ids.len())
}

fn http_err(e: reqwest::Error) -> SendError {
    SendError::Retry(e.to_string())
}

async fn send_listenbrainz(
    st: &AppState,
    cfg: &ScrobbleConfig,
    token: &str,
    it: &Item,
) -> Result<(), SendError> {
    let body = serde_json::json!({
        "listen_type": "single",
        "payload": [{
            "listened_at": it.listened_at,
            "track_metadata": {
                "artist_name": it.artist,
                "track_name": it.title,
                "release_name": it.album,
                "additional_info": {
                    "duration_ms": it.duration_ms,
                    "media_player": "Mesic",
                    "submission_client": "Mesic",
                    "submission_client_version": env!("CARGO_PKG_VERSION"),
                }
            }
        }]
    });
    let res = st
        .http
        .post(format!("{}/1/submit-listens", cfg.listenbrainz_url))
        .header("Authorization", format!("Token {token}"))
        .json(&body)
        .send()
        .await
        .map_err(http_err)?;
    let s = res.status();
    if s.is_success() {
        Ok(())
    } else if s.as_u16() == 401 || s.as_u16() == 400 {
        Err(SendError::Fatal(format!("ListenBrainz HTTP {s}")))
    } else {
        Err(SendError::Retry(format!("ListenBrainz HTTP {s}")))
    }
}

/// Last.fm `api_sig`: md5 of the params sorted by name, as name+value pairs, then the secret.
pub fn lastfm_sig(params: &[(&str, &str)], secret: &str) -> String {
    let mut p: Vec<_> = params
        .iter()
        .filter(|(k, _)| *k != "format" && *k != "callback")
        .collect();
    p.sort_by(|a, b| a.0.cmp(b.0));
    let mut h = Md5::new();
    for (k, v) in p {
        h.update(k.as_bytes());
        h.update(v.as_bytes());
    }
    h.update(secret.as_bytes());
    hex::encode(h.finalize())
}

/// Calls a signed Last.fm method (POST, JSON response).
async fn lastfm_call(
    st: &AppState,
    cfg: &ScrobbleConfig,
    secret: &str,
    params: &[(&str, &str)],
) -> Result<serde_json::Value, SendError> {
    let sig = lastfm_sig(params, secret);
    let mut form: Vec<(&str, &str)> = params.to_vec();
    form.push(("api_sig", &sig));
    form.push(("format", "json"));
    let res = st
        .http
        .post(&cfg.lastfm_url)
        .form(&form)
        .send()
        .await
        .map_err(http_err)?;
    let status = res.status();
    let v: serde_json::Value = res.json().await.unwrap_or(serde_json::Value::Null);
    if let Some(code) = v.get("error").and_then(|e| e.as_i64()) {
        let msg = v
            .get("message")
            .and_then(|m| m.as_str())
            .unwrap_or("")
            .to_string();
        // 11 service offline, 16 temporary error, 29 rate limit.
        return Err(if matches!(code, 11 | 16 | 29) {
            SendError::Retry(format!("Last.fm error {code}: {msg}"))
        } else {
            SendError::Fatal(format!("Last.fm error {code}: {msg}"))
        });
    }
    if status.is_server_error() || status.as_u16() == 429 {
        return Err(SendError::Retry(format!("Last.fm HTTP {status}")));
    }
    if !status.is_success() {
        return Err(SendError::Fatal(format!("Last.fm HTTP {status}")));
    }
    Ok(v)
}

async fn send_lastfm(
    st: &AppState,
    cfg: &ScrobbleConfig,
    key: &str,
    secret: &str,
    sk: &str,
    it: &Item,
) -> Result<(), SendError> {
    let ts = it.listened_at.to_string();
    let dur = (it.duration_ms / 1000).to_string();
    lastfm_call(
        st,
        cfg,
        secret,
        &[
            ("method", "track.scrobble"),
            ("artist", &it.artist),
            ("track", &it.title),
            ("album", &it.album),
            ("timestamp", &ts),
            ("duration", &dur),
            ("api_key", key),
            ("sk", sk),
        ],
    )
    .await
    .map(|_| ())
}

// ---------- settings endpoints ----------

async fn status(st: &AppState, uid: Id) -> AppResult<ScrobbleStatus> {
    let services: Vec<String> =
        sqlx::query_scalar("SELECT service FROM scrobble_tokens WHERE user_id = ?")
            .bind(uid)
            .fetch_all(&st.db)
            .await?;
    let pending: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM scrobble_queue WHERE user_id = ?")
        .bind(uid)
        .fetch_one(&st.db)
        .await?;
    let available = integrations::lastfm(&st.db).await.is_some();
    Ok(ScrobbleStatus {
        listenbrainz: services.iter().any(|s| s == "listenbrainz"),
        lastfm: available && services.iter().any(|s| s == "lastfm"),
        lastfm_available: available,
        pending,
    })
}

async fn set_token(st: &AppState, uid: Id, service: &str, token: &str) -> AppResult<()> {
    let token = token.trim();
    if token.is_empty() {
        sqlx::query("DELETE FROM scrobble_tokens WHERE user_id = ? AND service = ?")
            .bind(uid)
            .bind(service)
            .execute(&st.db)
            .await?;
        sqlx::query("DELETE FROM scrobble_queue WHERE user_id = ? AND service = ?")
            .bind(uid)
            .bind(service)
            .execute(&st.db)
            .await?;
        return Ok(());
    }
    if token.len() > 256 || !token.chars().all(|c| c.is_ascii_graphic()) {
        return Err(AppError::BadRequest("invalid token".into()));
    }
    sqlx::query("INSERT INTO scrobble_tokens(user_id, service, token, created_at) VALUES (?, ?, ?, ?) \
        ON CONFLICT(user_id, service) DO UPDATE SET token = excluded.token, created_at = excluded.created_at")
        .bind(uid).bind(service).bind(token).bind(now()).execute(&st.db).await?;
    Ok(())
}

#[utoipa::path(get, path = "/api/v1/me/scrobble", tag = "stats", responses((status = 200, body = ScrobbleStatus)))]
pub async fn get_scrobble(
    State(st): State<AppState>,
    u: AuthUser,
) -> AppResult<Json<ScrobbleStatus>> {
    Ok(Json(status(&st, u.id).await?))
}

#[utoipa::path(put, path = "/api/v1/me/scrobble", tag = "stats", request_body = UpdateScrobble,
    responses((status = 200, body = ScrobbleStatus), (status = 400)))]
pub async fn put_scrobble(
    State(st): State<AppState>,
    u: AuthUser,
    Json(req): Json<UpdateScrobble>,
) -> AppResult<Json<ScrobbleStatus>> {
    if let Some(t) = &req.listenbrainz_token {
        set_token(&st, u.id, "listenbrainz", t).await?;
    }
    if let Some(t) = &req.lastfm_session_key {
        if !t.trim().is_empty() && integrations::lastfm(&st.db).await.is_none() {
            return Err(AppError::BadRequest(
                "Last.fm is not configured on this server".into(),
            ));
        }
        set_token(&st, u.id, "lastfm", t).await?;
    }
    Ok(Json(status(&st, u.id).await?))
}

#[derive(Deserialize, IntoParams)]
pub struct AuthUrlQuery {
    /// Where Last.fm sends the browser back to (with `?token=`); usually an app deep link.
    cb: Option<String>,
}

#[utoipa::path(get, path = "/api/v1/me/lastfm/auth-url", tag = "stats", params(AuthUrlQuery),
    responses((status = 200, body = LastfmAuthUrl), (status = 400)))]
pub async fn lastfm_auth_url(
    State(st): State<AppState>,
    _u: AuthUser,
    Query(q): Query<AuthUrlQuery>,
) -> AppResult<Json<LastfmAuthUrl>> {
    let cfg = st.social.config();
    let (key, _) = integrations::lastfm(&st.db)
        .await
        .ok_or_else(|| AppError::BadRequest("Last.fm is not configured on this server".into()))?;
    let mut ser = form_urlencoded::Serializer::new(String::new());
    ser.append_pair("api_key", &key);
    if let Some(cb) = q.cb.filter(|c| !c.is_empty()) {
        ser.append_pair("cb", &cb);
    }
    Ok(Json(LastfmAuthUrl {
        url: format!("{}?{}", cfg.lastfm_auth_url, ser.finish()),
    }))
}

#[derive(Deserialize, IntoParams)]
pub struct CallbackQuery {
    token: String,
}

/// Exchanges the token Last.fm handed back for a session key (auth.getSession) and stores it.
#[utoipa::path(get, path = "/api/v1/me/lastfm/callback", tag = "stats", params(CallbackQuery),
    responses((status = 200, body = LastfmLinked), (status = 400)))]
pub async fn lastfm_callback(
    State(st): State<AppState>,
    u: AuthUser,
    Query(q): Query<CallbackQuery>,
) -> AppResult<Json<LastfmLinked>> {
    let cfg = st.social.config();
    let (key, secret) = integrations::lastfm(&st.db)
        .await
        .ok_or_else(|| AppError::BadRequest("Last.fm is not configured on this server".into()))?;
    if q.token.is_empty() || q.token.len() > 128 {
        return Err(AppError::BadRequest("invalid token".into()));
    }
    let v = lastfm_call(
        &st,
        &cfg,
        &secret,
        &[
            ("method", "auth.getSession"),
            ("token", &q.token),
            ("api_key", &key),
        ],
    )
    .await
    .map_err(|e| match e {
        SendError::Retry(m) | SendError::Fatal(m) => AppError::BadRequest(m),
    })?;
    let session = v.get("session");
    let sk = session
        .and_then(|s| s.get("key"))
        .and_then(|k| k.as_str())
        .ok_or_else(|| AppError::BadRequest("Last.fm returned no session".into()))?;
    let name = session
        .and_then(|s| s.get("name"))
        .and_then(|k| k.as_str())
        .unwrap_or("")
        .to_string();
    set_token(&st, u.id, "lastfm", sk).await?;
    Ok(Json(LastfmLinked { name }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn eligibility_rule() {
        assert!(!eligible(29_000, 29_000), "short track");
        assert!(eligible(200_000, 100_000), "half");
        assert!(!eligible(200_000, 99_000));
        assert!(eligible(600_000, 240_000), "4 minutes");
        assert!(!eligible(0, 100_000), "unknown duration");
    }

    #[test]
    fn signature_sorts_and_skips_format() {
        let s = lastfm_sig(
            &[
                ("token", "t"),
                ("api_key", "k"),
                ("method", "auth.getSession"),
                ("format", "json"),
            ],
            "sec",
        );
        let mut h = Md5::new();
        h.update(b"api_keykmethodauth.getSessiontokentsec");
        assert_eq!(s, hex::encode(h.finalize()));
    }
}
