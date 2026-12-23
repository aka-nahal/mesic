//! Admin panel under /admin: server-rendered Askama pages + HTMX, assets embedded with rust-embed.
//!
//! Security: every page uses the `Admin` extractor (`AdminSession`: redirect to login / 403 for
//! non-admins); every non-GET request must carry an Origin (or Referer) matching the Host
//! (CSRF defence on top of the SameSite=Strict cookie); pages get a strict CSP.
use crate::auth::{self, AdminSession, ClientIp};
use crate::state::AppState;
use askama::Template;
use axum::extract::{FromRequestParts, Path, Request, State};
use axum::http::request::Parts;
use axum::http::{header, HeaderMap, HeaderValue, Method, StatusCode};
use axum::middleware::{self, Next};
use axum::response::{Html, IntoResponse, Redirect, Response};
use axum::routing::{any, get, post};
use axum::{Form, Router};
use hmac::{Hmac, Mac};
use mesic_core::Role;
use serde::Deserialize;
use sha2::Sha256;

mod duplicates;
mod files;
mod library;
mod live;
pub mod logs;
mod meta;
mod overview;
mod setup;
mod system;
#[cfg(test)]
mod tests;
#[cfg(test)]
mod tests_duplicates;
#[cfg(test)]
mod tests_files;
#[cfg(test)]
mod tests_integrations;
#[cfg(test)]
mod tests_people;
#[cfg(test)]
mod tests_setup;
#[cfg(test)]
mod tests_system;
#[cfg(test)]
mod tests_update;
mod users;

pub use library::clean_upload_tmp;
pub use logs::log_layer;

pub fn router() -> Router<AppState> {
    Router::new()
        .route("/admin", get(overview::dashboard))
        .route("/admin/", get(overview::dashboard))
        .route("/admin/login", get(login_page).post(login))
        .route("/admin/logout", post(logout))
        .route("/admin/assets/{*path}", get(asset))
        .route("/admin/library", get(library::index))
        .route("/admin/library/artist/{id}", get(library::artist))
        .route("/admin/library/album/{id}", get(library::album))
        .route(
            "/admin/library/track/{id}",
            get(library::track).post(library::save_track),
        )
        .route(
            "/admin/upload",
            get(library::upload_page).post(library::upload),
        )
        .route(
            "/admin/scan",
            get(overview::scan_page).post(overview::start_scan),
        )
        .route("/admin/scan/events", get(overview::scan_events))
        .route("/admin/files", get(files::index).post(files::action))
        .route(
            "/admin/duplicates",
            get(duplicates::page).post(duplicates::remove),
        )
        .route("/admin/meta/track/{id}", get(meta::track))
        .route("/admin/meta/track/{id}/apply", post(meta::apply_track))
        .route("/admin/meta/album/{id}", get(meta::album))
        .route("/admin/meta/album/{id}/apply", post(meta::apply_album))
        .route("/admin/meta/tracks", get(meta::tracks))
        .route("/admin/meta/tracks/apply", post(meta::apply_tracks))
        .route("/admin/meta/cover", get(meta::cover))
        .route("/admin/users", get(users::list).post(users::create))
        .route("/admin/users/{id}", get(users::detail))
        .route("/admin/users/{id}/password", post(users::password))
        .route("/admin/users/{id}/role", post(users::role))
        .route("/admin/users/{id}/downloads", post(users::downloads))
        .route("/admin/users/{id}/delete", post(users::delete))
        .route("/admin/users/{id}/subsonic", post(users::subsonic))
        .route("/admin/users/{id}/status", post(users::status))
        .route("/admin/users/{id}/signout", post(users::signout))
        .route(
            "/admin/shares/revoke-expired",
            post(users::revoke_expired_shares),
        )
        .route("/admin/devices/{id}/revoke", post(users::revoke_device))
        .route("/admin/stats", get(overview::stats))
        .route("/admin/playlists", get(users::playlists))
        .route("/admin/playlists/{id}/delete", post(users::delete_playlist))
        .route("/admin/shares", get(users::shares))
        .route("/admin/shares/{token}/revoke", post(users::revoke_share))
        .route(
            "/admin/settings",
            get(system::settings).post(system::save_settings),
        )
        .route(
            "/admin/settings/integrations",
            post(system::save_integrations),
        )
        .route("/admin/update", post(system::update_now))
        .route("/admin/update/check", post(system::update_check))
        .route("/admin/transcodes", get(system::transcodes))
        .route("/admin/transcodes/{action}", post(system::transcode_action))
        .route("/admin/logs", get(system::logs_page))
        .route("/admin/logs/lines", get(system::log_lines))
        .route("/admin/logs/download", get(system::log_download))
        .route("/admin/groups", get(live::groups))
        .route("/admin/groups/{code}/end", post(live::end_group))
        .route("/admin/analysis", get(live::analysis))
        .route("/admin/analysis/{action}", post(live::analysis_action))
        .route("/admin/setup", get(setup::wizard))
        .route("/admin/setup/password", post(setup::password))
        .route("/admin/setup/scan", post(setup::scan))
        .route("/admin/setup/app-password", post(setup::app_password))
        .route("/admin/setup/finish", post(setup::finish))
        .route("/admin/setup/skip", post(setup::skip))
        .route("/admin/setup/checklist/hide", post(setup::hide_checklist))
        .route("/admin/{*path}", any(|| async { StatusCode::NOT_FOUND }))
        .layer(middleware::from_fn(error_pages))
        .layer(middleware::from_fn(security_headers))
}

/// Admin page extractor: `AdminSession` (login redirect / 403) plus, for any non-GET/HEAD
/// request, a same-origin check of Origin/Referer against Host or PUBLIC_URL (CSRF defence).
/// Full-page GETs go to the setup wizard until onboarding is finished or skipped.
pub(crate) struct Admin(pub mesic_core::User);

impl FromRequestParts<AppState> for Admin {
    type Rejection = Response;
    async fn from_request_parts(parts: &mut Parts, st: &AppState) -> Result<Self, Response> {
        check_origin(parts, st)?;
        let AdminSession(u) = AdminSession::from_request_parts(parts, st).await?;
        if setup::is_full_page(parts) && !setup::done(st).await {
            return Err(Redirect::to("/admin/setup").into_response());
        }
        Ok(Admin(u))
    }
}

/// Same-origin check only (for login/logout, which have no admin session yet).
pub(crate) struct SameOrigin;

impl FromRequestParts<AppState> for SameOrigin {
    type Rejection = Response;
    async fn from_request_parts(parts: &mut Parts, st: &AppState) -> Result<Self, Response> {
        check_origin(parts, st).map(|_| SameOrigin)
    }
}

/// Shown when a form post is refused, most often because a reverse proxy changed the Host header.
const CROSS_ORIGIN: &str =
    "The request was refused because it came from another address (cross-origin). \
    Open the panel at its usual address and try again. Behind a reverse proxy, pass the Host \
    header through or set PUBLIC_URL.";

/// 403 for state-changing requests that don't come from this origin.
pub(crate) fn check_origin(parts: &Parts, st: &AppState) -> Result<(), Response> {
    if matches!(parts.method, Method::GET | Method::HEAD)
        || same_origin(parts, &st.config.public_url)
    {
        return Ok(());
    }
    tracing::warn!(
        "admin: refused cross-origin {} {}",
        parts.method,
        parts.uri.path()
    );
    Err((StatusCode::FORBIDDEN, CROSS_ORIGIN).into_response())
}

/// Shared page context (layout, nav, signed flash message).
pub(crate) struct Ctx {
    pub user: String,
    pub active: &'static str,
    pub msg: Option<String>,
    pub err: bool,
    /// When the last library scan finished, for the page header.
    pub last_scan: String,
}

pub(crate) struct NavItem {
    pub href: &'static str,
    pub label: &'static str,
    pub on: bool,
    /// Heading of the nav group this item starts, if it is the first of one.
    pub group: Option<&'static str>,
}

/// (href, label, active key, group). Items of a group are listed together.
const NAV: &[(&str, &str, &str, &str)] = &[
    ("/admin", "Dashboard", "dashboard", ""),
    ("/admin/library", "Library", "library", "Library"),
    ("/admin/upload", "Upload", "upload", "Library"),
    ("/admin/files", "Files", "files", "Library"),
    ("/admin/duplicates", "Duplicates", "duplicates", "Library"),
    ("/admin/scan", "Scan", "scan", "Library"),
    ("/admin/analysis", "Analysis", "analysis", "Library"),
    ("/admin/users", "Users", "users", "Listeners"),
    ("/admin/stats", "Stats", "stats", "Listeners"),
    ("/admin/playlists", "Playlists", "playlists", "Listeners"),
    ("/admin/shares", "Share links", "shares", "Listeners"),
    ("/admin/groups", "Group sessions", "groups", "Listeners"),
    ("/admin/transcodes", "Transcodes", "transcodes", "System"),
    ("/admin/settings", "Settings", "settings", "System"),
    ("/admin/logs", "Logs", "logs", "System"),
];

impl Ctx {
    pub fn new(st: &AppState, s: &Admin, active: &'static str, f: &FlashQ) -> Ctx {
        let (msg, err) = f.verify(st);
        Ctx::with_msg(st, s, active, msg, err)
    }
    pub fn with_msg(
        st: &AppState,
        s: &Admin,
        active: &'static str,
        msg: Option<String>,
        err: bool,
    ) -> Ctx {
        Ctx {
            user: s.0.username.clone(),
            active,
            msg,
            err,
            last_scan: fmt_time(st.scan_status().last_finished),
        }
    }
    /// Window title: the label of the active nav section.
    pub fn title(&self) -> &'static str {
        NAV.iter()
            .find(|n| n.2 == self.active)
            .map_or("Mesic", |n| n.1)
    }
    /// Nav group of the active section ("" for the dashboard), for the top bar breadcrumb.
    pub fn group(&self) -> &'static str {
        NAV.iter().find(|n| n.2 == self.active).map_or("", |n| n.3)
    }
    /// First letter of the user name, for the avatar.
    pub fn initial(&self) -> String {
        self.user
            .chars()
            .next()
            .map_or_else(|| "?".into(), |c| c.to_uppercase().collect())
    }
    pub fn nav(&self) -> Vec<NavItem> {
        let mut prev = "";
        NAV.iter()
            .map(|(href, label, key, group)| {
                let first = *group != prev;
                prev = group;
                NavItem {
                    href,
                    label,
                    on: *key == self.active,
                    group: (first && !group.is_empty()).then_some(*group),
                }
            })
            .collect()
    }
}

/// `?msg=..&sig=..` flash message, HMAC-signed so links can't inject text into admin pages.
#[derive(Deserialize, Default)]
pub(crate) struct FlashQ {
    msg: Option<String>,
    sig: Option<String>,
}

fn flash_mac(st: &AppState, msg: &str) -> Hmac<Sha256> {
    let mut m = Hmac::<Sha256>::new_from_slice(&st.config.jwt_secret).expect("hmac key");
    m.update(b"admin-flash:");
    m.update(msg.as_bytes());
    m
}

impl FlashQ {
    pub(crate) fn verify(&self, st: &AppState) -> (Option<String>, bool) {
        let (Some(msg), Some(sig)) = (&self.msg, &self.sig) else {
            return (None, false);
        };
        let ok = hex::decode(sig)
            .ok()
            .is_some_and(|s| flash_mac(st, msg).verify_slice(&s).is_ok());
        if !ok {
            return (None, false);
        }
        match msg.strip_prefix('!') {
            Some(e) => (Some(e.to_string()), true),
            None => (Some(msg.clone()), false),
        }
    }
}

pub(crate) fn enc(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || b"-_.~".contains(&b) {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// 303 redirect to `path` with a signed flash message (prefix `!` = error).
pub(crate) fn flash(st: &AppState, path: &str, msg: &str) -> Response {
    let sig = hex::encode(flash_mac(st, msg).finalize().into_bytes());
    let sep = if path.contains('?') { '&' } else { '?' };
    Redirect::to(&format!("{path}{sep}msg={}&sig={sig}", enc(msg))).into_response()
}

/// Renders a template to an HTML response.
pub(crate) fn render<T: Template>(t: &T) -> Response {
    match t.render() {
        Ok(s) => Html(s).into_response(),
        Err(e) => {
            tracing::error!("template: {e}");
            (StatusCode::INTERNAL_SERVER_ERROR, "template error").into_response()
        }
    }
}

/// Error page response helper: logs internal errors, keeps message generic.
pub(crate) fn fail(e: impl std::fmt::Display) -> Response {
    tracing::error!("admin: {e}");
    (StatusCode::INTERNAL_SERVER_ERROR, "internal error").into_response()
}

pub(crate) type PageResult = Result<Response, Response>;

pub(crate) trait OrFail<T> {
    fn or_fail(self) -> Result<T, Response>;
}
impl<T, E: std::fmt::Display> OrFail<T> for Result<T, E> {
    fn or_fail(self) -> Result<T, Response> {
        self.map_err(fail)
    }
}

// ---------- security middleware ----------

/// Host the request was sent to (Host header, or the URI authority for HTTP/2).
fn request_host(req: &Parts) -> Option<String> {
    req.headers
        .get(header::HOST)
        .and_then(|v| v.to_str().ok())
        .map(String::from)
        .or_else(|| req.uri.authority().map(|a| a.to_string()))
}

/// "https://host:port/path" -> "host:port"
fn authority_of(url: &str) -> Option<&str> {
    let rest = url.split_once("://")?.1;
    rest.split(['/', '?', '#']).next().filter(|a| !a.is_empty())
}

/// True when the request's Origin (or Referer) names this server (Host or PUBLIC_URL).
pub(crate) fn same_origin(req: &Parts, public_url: &str) -> bool {
    let h = &req.headers;
    let src = h
        .get(header::ORIGIN)
        .or_else(|| h.get(header::REFERER))
        .and_then(|v| v.to_str().ok());
    let Some(from) = src.and_then(authority_of) else {
        return false;
    };
    let host_ok = request_host(req).is_some_and(|host| host.eq_ignore_ascii_case(from));
    let public_ok = authority_of(public_url).is_some_and(|p| p.eq_ignore_ascii_case(from));
    host_ok || public_ok
}

/// CSP and hardening headers on every admin response; pages are never cached.
async fn security_headers(req: Request, next: Next) -> Response {
    let is_asset = req.uri().path().starts_with("/admin/assets/");
    let mut res = next.run(req).await;
    let h = res.headers_mut();
    h.insert(
        header::CONTENT_SECURITY_POLICY,
        HeaderValue::from_static(
            "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; \
             connect-src 'self'; frame-ancestors 'none'; form-action 'self'; base-uri 'none'; object-src 'none'",
        ),
    );
    h.insert(header::X_FRAME_OPTIONS, HeaderValue::from_static("DENY"));
    h.insert(
        header::X_CONTENT_TYPE_OPTIONS,
        HeaderValue::from_static("nosniff"),
    );
    h.insert(
        header::REFERRER_POLICY,
        HeaderValue::from_static("same-origin"),
    );
    if !is_asset && !h.contains_key(header::CACHE_CONTROL) {
        h.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    }
    res
}

/// Page for errors that would otherwise reach the browser as a blank or plain-text response.
#[derive(Template)]
#[template(
    ext = "html",
    source = r#"<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="color-scheme" content="light dark">
<title>{{ title }} · Mesic admin</title>
<script src="/admin/assets/theme.js"></script>
<link rel="stylesheet" href="/admin/assets/admin.css">
</head>
<body class="login">
<main class="login-wrap">
  <div class="login-card">
    <h1>{{ title }}</h1>
    <p class="login-sub">{{ text }}</p>
    <a class="btn primary wide lg" href="/admin">Open the dashboard</a>
    {% if logs %}<a class="btn ghost wide" href="/admin/logs">Open the logs</a>{% endif %}
  </div>
  <p class="login-foot">Error {{ code }}</p>
</main>
</body>
</html>"#
)]
struct ErrorPage<'a> {
    title: &'a str,
    text: &'a str,
    code: u16,
    logs: bool,
}

/// Gives browser page loads (Accept: text/html, not htmx or fetch) a readable page for errors
/// that have no HTML body of their own. Status and headers stay as they were.
async fn error_pages(req: Request, next: Next) -> Response {
    let wants_page = !req.headers().contains_key("hx-request")
        && req
            .headers()
            .get(header::ACCEPT)
            .and_then(|v| v.to_str().ok())
            .is_some_and(|a| a.contains("text/html"));
    let res = next.run(req).await;
    let status = res.status();
    let is = |res: &Response, kind: &str| {
        res.headers()
            .get(header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .is_some_and(|c| c.starts_with(kind))
    };
    if !wants_page
        || !(status.is_client_error() || status.is_server_error())
        || is(&res, "text/html")
    {
        return res;
    }
    let plain = is(&res, "text/plain");
    let (mut parts, body) = res.into_parts();
    // Only our own 403 texts are written for people; other bodies are parser or status details.
    let own = if status == StatusCode::FORBIDDEN && plain {
        axum::body::to_bytes(body, 4096)
            .await
            .ok()
            .and_then(|b| String::from_utf8(b.to_vec()).ok())
    } else {
        None
    };
    let (title, text) = match status {
        StatusCode::NOT_FOUND => (
            "Not found",
            "This page or item isn't here. It may have been renamed, merged or deleted.",
        ),
        StatusCode::FORBIDDEN => ("Not allowed", "You need an admin account for this page."),
        s if s.is_server_error() => (
            "Something went wrong",
            "The server could not finish this. Try again, or look at the logs for the reason.",
        ),
        _ => (
            "That didn't work",
            "The server could not read this request. Go back and try again.",
        ),
    };
    let page = render(&ErrorPage {
        title,
        text: own.as_deref().unwrap_or(text),
        code: status.as_u16(),
        logs: status.is_server_error(),
    });
    parts.headers.remove(header::CONTENT_LENGTH);
    parts.headers.insert(
        header::CONTENT_TYPE,
        HeaderValue::from_static("text/html; charset=utf-8"),
    );
    Response::from_parts(parts, page.into_body())
}

// ---------- assets ----------

#[derive(rust_embed::RustEmbed)]
#[folder = "assets/"]
struct Assets;

async fn asset(Path(path): Path<String>, headers: HeaderMap) -> Response {
    let Some(f) = Assets::get(&path) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let etag = format!("\"{}\"", hex::encode(&f.metadata.sha256_hash()[..12]));
    if headers
        .get(header::IF_NONE_MATCH)
        .is_some_and(|v| v.as_bytes() == etag.as_bytes())
    {
        return StatusCode::NOT_MODIFIED.into_response();
    }
    let ct = match path.rsplit('.').next() {
        Some("css") => "text/css; charset=utf-8",
        Some("js") => "text/javascript; charset=utf-8",
        Some("svg") => "image/svg+xml",
        Some("woff2") => "font/woff2",
        Some("txt") => "text/plain; charset=utf-8",
        _ => "application/octet-stream",
    };
    (
        [
            (header::CONTENT_TYPE, ct.to_string()),
            (header::ETAG, etag),
            (header::CACHE_CONTROL, "no-cache".to_string()),
        ],
        f.data.into_owned(),
    )
        .into_response()
}

// ---------- login / logout ----------

#[derive(Template)]
#[template(path = "admin/login.html")]
struct LoginPage {
    error: Option<String>,
    username: String,
}

async fn login_page() -> Response {
    render(&LoginPage {
        error: None,
        username: String::new(),
    })
}

const LOGIN_FAILED: &str =
    "The server could not check your login. Try again, or look at the server log.";

#[derive(Deserialize)]
struct LoginForm {
    username: String,
    password: String,
}

async fn login(
    State(st): State<AppState>,
    _: SameOrigin,
    ClientIp(ip): ClientIp,
    headers: HeaderMap,
    Form(f): Form<LoginForm>,
) -> Response {
    let fail = |msg: &str, code: StatusCode| {
        let mut r = render(&LoginPage {
            error: Some(msg.into()),
            username: f.username.clone(),
        });
        *r.status_mut() = code;
        r
    };
    match auth::check_login(&st, &ip, &f.username, &f.password).await {
        Ok(u) if u.role == Role::Admin => match auth::create_session(&st, u.id, &headers).await {
            Ok(cookie) => {
                tracing::info!("admin login: {}", u.username);
                let to = if setup::done(&st).await {
                    "/admin"
                } else {
                    "/admin/setup"
                };
                let mut r = Redirect::to(to).into_response();
                r.headers_mut().insert(header::SET_COOKIE, cookie);
                r
            }
            Err(e) => {
                tracing::error!("admin login: {e:?}");
                fail(LOGIN_FAILED, StatusCode::INTERNAL_SERVER_ERROR)
            }
        },
        Ok(_) => fail(
            "This account is not an administrator.",
            StatusCode::FORBIDDEN,
        ),
        Err(crate::error::AppError::TooManyRequests) => fail(
            "Too many attempts. Wait a minute and try again.",
            StatusCode::TOO_MANY_REQUESTS,
        ),
        Err(crate::error::AppError::Unauthorized) => {
            fail("Wrong username or password.", StatusCode::UNAUTHORIZED)
        }
        Err(e) => {
            tracing::error!("admin login: {e:?}");
            fail(LOGIN_FAILED, StatusCode::INTERNAL_SERVER_ERROR)
        }
    }
}

async fn logout(State(st): State<AppState>, _: SameOrigin, headers: HeaderMap) -> Response {
    let mut r = Redirect::to("/admin/login").into_response();
    if let Ok(c) = auth::destroy_session(&st, &headers).await {
        r.headers_mut().insert(header::SET_COOKIE, c);
    }
    r
}

// ---------- formatting helpers (used by templates via pre-formatted strings) ----------

/// 1536 -> "1.5 KB"
pub(crate) fn fmt_bytes(n: i64) -> String {
    let n = n.max(0) as f64;
    const U: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut v = n;
    let mut i = 0;
    while v >= 1024.0 && i < U.len() - 1 {
        v /= 1024.0;
        i += 1;
    }
    if i == 0 {
        format!("{n} B")
    } else {
        format!("{v:.1} {}", U[i])
    }
}

/// Unix seconds -> "2026-01-31 14:05 UTC" ("never" for None).
pub(crate) fn fmt_time(t: Option<i64>) -> String {
    let Some(t) = t else { return "never".into() };
    let days = t.div_euclid(86400);
    let secs = t.rem_euclid(86400);
    // Civil-from-days (Howard Hinnant).
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = yoe + era * 400 + i64::from(m <= 2);
    format!(
        "{y:04}-{m:02}-{d:02} {:02}:{:02} UTC",
        secs / 3600,
        (secs % 3600) / 60
    )
}

/// 185000 ms -> "3:05"
pub(crate) fn fmt_dur(ms: i64) -> String {
    let s = ms.max(0) / 1000;
    if s >= 3600 {
        format!("{}:{:02}:{:02}", s / 3600, (s % 3600) / 60, s % 60)
    } else {
        format!("{}:{:02}", s / 60, s % 60)
    }
}
