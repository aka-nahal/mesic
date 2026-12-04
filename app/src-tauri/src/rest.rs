//! Generic `/api/v1` calls for the frontend (recommendations, group play, social...): the token
//! stays here, the webview only names a relative path. Also the unauthenticated group invite
//! calls and the guest pass (a session-scoped token kept in memory, never handed to the webview).
use mesic_api_client::reqwest::{self, Method, StatusCode, Url};
use mesic_api_client::Client;
use mesic_core::{Id, StreamUrl, Tier};
use serde::Serialize;
use serde_json::Value;
use tauri::{ipc::Response, AppHandle, State};

use crate::App;

/// Error shape the frontend turns into `ApiError` (status is None for network/local errors).
#[derive(Debug, Serialize)]
pub struct ApiError {
    status: Option<u16>,
    code: String,
    message: String,
}

impl ApiError {
    fn local(code: &str, message: impl ToString) -> Self {
        ApiError { status: None, code: code.into(), message: message.to_string() }
    }
    fn from_body(status: u16, body: &str) -> Self {
        let v: Value = serde_json::from_str(body).unwrap_or(Value::Null);
        let message = v.get("error").and_then(Value::as_str).map(String::from).unwrap_or_else(|| {
            if body.trim().is_empty() || body.len() > 300 { format!("Server returned {status}") } else { body.trim().to_string() }
        });
        let code = v.get("code").and_then(Value::as_str).map(String::from).unwrap_or_else(|| {
            match status {
                401 => "unauthorized",
                403 => "forbidden",
                404 => "not_found",
                429 => "rate_limited",
                _ => "http_error",
            }
            .into()
        });
        ApiError { status: Some(status), code, message }
    }
}

impl From<mesic_api_client::Error> for ApiError {
    fn from(e: mesic_api_client::Error) -> Self {
        match e {
            mesic_api_client::Error::Status { status, body } => ApiError::from_body(status, &body),
            mesic_api_client::Error::NoSession => ApiError::local("unauthorized", "Not logged in"),
            other => ApiError::local("network", other),
        }
    }
}

impl From<reqwest::Error> for ApiError {
    fn from(e: reqwest::Error) -> Self {
        ApiError::local("network", e)
    }
}

/// Session-scoped guest token from `POST /group/{code}/guest`.
#[derive(Clone)]
pub struct GuestPass {
    pub server: Url,
    pub token: String,
}

impl GuestPass {
    /// `ws(s)://<server>/api/v1/ws?token=<guest token>`
    pub fn ws_url(&self) -> Result<Url, String> {
        let mut u = api_url(&self.server, "ws").map_err(|e| e.message)?;
        let scheme = if u.scheme() == "https" { "wss" } else { "ws" };
        u.set_scheme(scheme).ok();
        u.query_pairs_mut().append_pair("token", &self.token);
        Ok(u)
    }
}

fn http() -> &'static reqwest::Client {
    static C: std::sync::OnceLock<reqwest::Client> = std::sync::OnceLock::new();
    C.get_or_init(reqwest::Client::new)
}

/// Only relative paths below `/api/v1/` (no scheme, no `..`).
fn check_path(path: &str) -> Result<&str, ApiError> {
    let p = path.trim_start_matches('/');
    if p.is_empty() || p.contains("://") || p.split(['/', '?']).any(|s| s == "..") || p.starts_with("auth/") {
        return Err(ApiError::local("bad_path", "Invalid API path"));
    }
    Ok(p)
}

fn server_url(server: &str) -> Result<Url, ApiError> {
    let mut u = Url::parse(server.trim()).map_err(|e| ApiError::local("bad_server", e))?;
    if !matches!(u.scheme(), "http" | "https") {
        return Err(ApiError::local("bad_server", "Server URL must start with http:// or https://"));
    }
    if !u.path().ends_with('/') {
        u.set_path(&format!("{}/", u.path()));
    }
    Ok(u)
}

fn api_url(server: &Url, path: &str) -> Result<Url, ApiError> {
    let p = check_path(path)?;
    server.join("api/v1/").and_then(|u| u.join(p)).map_err(|e| ApiError::local("bad_path", e))
}

fn method(m: &str) -> Result<Method, ApiError> {
    Method::from_bytes(m.to_ascii_uppercase().as_bytes()).map_err(|_| ApiError::local("bad_method", "Invalid method"))
}

async fn read(res: reqwest::Response) -> Result<reqwest::Response, ApiError> {
    if res.status().is_success() {
        return Ok(res);
    }
    let status = res.status().as_u16();
    Err(ApiError::from_body(status, &res.text().await.unwrap_or_default()))
}

/// Sends with `token`; one refresh + retry on 401 for account tokens.
async fn send(client: Option<&Client>, url: Url, m: Method, body: Option<&Value>, guest_token: Option<&str>) -> Result<reqwest::Response, ApiError> {
    let mut retried = false;
    loop {
        let token = match (guest_token, client) {
            (Some(t), _) => Some(t.to_string()),
            (None, Some(c)) => c.tokens().map(|t| t.access_token),
            _ => None,
        };
        let mut req = http().request(m.clone(), url.clone());
        if let Some(t) = token {
            req = req.bearer_auth(t);
        }
        if let Some(b) = body {
            req = req.json(b);
        }
        let res = req.send().await?;
        if res.status() == StatusCode::UNAUTHORIZED && !retried && guest_token.is_none() {
            if let Some((c, t)) = client.and_then(|c| Some((c, c.tokens()?))) {
                retried = true;
                c.refresh(&t.refresh_token).await?;
                continue;
            }
        }
        return read(res).await;
    }
}

async fn json(res: reqwest::Response) -> Result<Value, ApiError> {
    let bytes = res.bytes().await?;
    if bytes.is_empty() {
        return Ok(Value::Null);
    }
    serde_json::from_slice(&bytes).map_err(|e| ApiError::local("bad_response", e))
}

/// Calls `/api/v1/<path>` with the account token (or the guest pass when `guest`); returns the
/// server it went to along with the JSON answer.
async fn call(app: &App, m: Method, path: &str, body: Option<&Value>, guest: bool) -> Result<(Url, Value), ApiError> {
    if guest {
        let g = app.ws.guest().ok_or_else(|| ApiError::local("unauthorized", "No guest pass"))?;
        let url = api_url(&g.server, path)?;
        return Ok((g.server.clone(), json(send(None, url, m, body, Some(&g.token)).await?).await?));
    }
    let c = app.client().map_err(|e| ApiError::local("unauthorized", e))?;
    let url = api_url(c.server(), path)?;
    Ok((c.server().clone(), json(send(Some(&c), url, m, body, None).await?).await?))
}

/// `method /api/v1/<path>` with the account token (or the guest pass when `guest`).
#[tauri::command]
pub async fn api_call(app: State<'_, App>, method: String, path: String, body: Option<Value>, guest: Option<bool>) -> Result<Value, ApiError> {
    let m = self::method(&method)?;
    Ok(call(&app, m, &path, body.as_ref(), guest.unwrap_or(false)).await?.1)
}

/// `GET /api/v1/group/{code}/stream-url/{track_id}?tier=` (account token, or the guest pass when
/// `guest`): stream URL of a track in the session, made absolute like `Client::stream_url`.
#[tauri::command]
pub async fn group_stream_url(app: State<'_, App>, code: String, track_id: Id, tier: Tier, guest: bool) -> Result<StreamUrl, ApiError> {
    let path = format!("group/{}/stream-url/{track_id}?tier={}", encode(&code), tier.as_str());
    let (server, v) = call(&app, Method::GET, &path, None, guest).await?;
    let mut s: StreamUrl = serde_json::from_value(v).map_err(|e| ApiError::local("bad_response", e))?;
    s.url = resolve(&server, &s.url)?.to_string();
    Ok(s)
}

/// An absolute URL as is; a path relative to the server URL (which may have a prefix).
fn resolve(server: &Url, url: &str) -> Result<Url, ApiError> {
    Url::parse(url).or_else(|_| server.join(url.trim_start_matches('/'))).map_err(|e| ApiError::local("bad_response", e))
}

/// Raw bytes (images) from an authenticated `GET /api/v1/<path>`; empty when there is none.
#[tauri::command]
pub async fn api_bytes(app: State<'_, App>, path: String) -> Result<Response, ApiError> {
    let c = app.client().map_err(|e| ApiError::local("unauthorized", e))?;
    let url = api_url(c.server(), &path)?;
    match send(Some(&c), url, Method::GET, None, None).await {
        Ok(res) => Ok(Response::new(res.bytes().await?.to_vec())),
        Err(e) if e.status == Some(404) || e.status == Some(204) => Ok(Response::new(Vec::new())),
        Err(e) => Err(e),
    }
}

/// `GET <server>/api/v1/group/{code}`: invite lookup (no login needed).
#[tauri::command]
pub async fn group_lookup(server: String, code: String) -> Result<Value, ApiError> {
    let url = api_url(&server_url(&server)?, &format!("group/{}", encode(&code)))?;
    json(send(None, url, Method::GET, None, None).await?).await
}

/// Joins as a guest: keeps the guest pass and connects the WebSocket with it.
/// Returns `{member_id, state, expires_at}` (the token stays here).
#[tauri::command]
pub async fn guest_join(app_handle: AppHandle, app: State<'_, App>, server: String, code: String, name: String) -> Result<Value, ApiError> {
    let server = server_url(&server)?;
    let url = api_url(&server, &format!("group/{}/guest", encode(&code)))?;
    let body = serde_json::json!({ "name": name });
    let mut v = json(send(None, url, Method::POST, Some(&body), None).await?).await?;
    let token = v
        .as_object_mut()
        .and_then(|o| o.remove("token"))
        .and_then(|t| t.as_str().map(String::from))
        .ok_or_else(|| ApiError::local("bad_response", "No guest token"))?;
    let pass = GuestPass { server, token };
    app.ws.start_guest(app_handle, pass);
    Ok(v)
}

/// Drops the guest pass and its WebSocket.
#[tauri::command]
pub fn guest_leave(app: State<App>) {
    app.ws.stop_guest();
}

fn encode(s: &str) -> String {
    s.chars().filter(|c| c.is_ascii_alphanumeric()).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_stay_below_api() {
        let s = server_url("https://h/mesic").unwrap();
        assert_eq!(api_url(&s, "radio?seed_track=1").unwrap().as_str(), "https://h/mesic/api/v1/radio?seed_track=1");
        assert_eq!(api_url(&s, "/me/history").unwrap().as_str(), "https://h/mesic/api/v1/me/history");
        for bad in ["http://evil/x", "../admin", "a/../../x", "auth/login", ""] {
            assert!(api_url(&s, bad).is_err(), "{bad}");
        }
        assert!(server_url("file:///etc").is_err());
    }

    #[test]
    fn group_stream_urls_resolve_against_the_server() {
        let s = server_url("https://h/mesic").unwrap();
        assert_eq!(resolve(&s, "/api/v1/stream/5?sig=x").unwrap().as_str(), "https://h/mesic/api/v1/stream/5?sig=x");
        assert_eq!(resolve(&s, "https://cdn/api/v1/stream/5").unwrap().as_str(), "https://cdn/api/v1/stream/5");
    }

    #[test]
    fn error_bodies() {
        let e = ApiError::from_body(409, r#"{"error":"Session is full","code":"session_full"}"#);
        assert_eq!((e.code.as_str(), e.message.as_str()), ("session_full", "Session is full"));
        let e = ApiError::from_body(404, "");
        assert_eq!(e.code, "not_found");
    }
}
