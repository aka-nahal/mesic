//! Browser web player: the SvelteKit app (`app/build`, embedded at compile time) served at `/`,
//! plus its cookie login (`POST /api/v1/auth/web-login`, `/web-logout`).
//!
//! The app only falls back to `index.html` for its own page routes (see [`PLAYER_ROUTES`]); any
//! other unknown path, `/api/...` included, stays a 404. Hashed assets under `_app/immutable/`
//! are cached forever, everything else is revalidated. Without a built app (`cargo build` before
//! `npm run build`) the page routes answer with a short "not built" page.
use crate::admin::SameOrigin;
use crate::auth::{self, ClientIp, SessionKind};
use crate::error::AppResult;
use crate::state::AppState;
use axum::extract::State;
use axum::http::{header, HeaderMap, HeaderValue, Method, StatusCode, Uri};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use base64::Engine;
use mesic_core::{LoginRequest, User};
use sha2::{Digest, Sha256};
use std::borrow::Cow;

#[derive(rust_embed::RustEmbed)]
#[folder = "../../app/build/"]
#[allow_missing = true]
struct App;

/// First path segments that are pages of the player (served `index.html`).
const PLAYER_ROUTES: &[&str] = &[
    "", "login", "setup", "search", "library", "settings", "now", "queue", "album", "artist",
    "playlist", "mix", "history", "wrapped", "friends",
];

pub fn router() -> Router<AppState> {
    Router::new()
        .route("/api/v1/auth/web-login", post(web_login))
        .route("/api/v1/auth/web-logout", post(web_logout))
        .route("/manifest.webmanifest", get(manifest))
        .route("/icons/{name}", get(icon))
        .fallback(fallback)
}

// ---------- login ----------

/// Web player login: checks the password (rate limited like every login) and sets the
/// httpOnly `mesic_player` session cookie (`device_name` is ignored). Same-origin requests only.
#[utoipa::path(post, path = "/api/v1/auth/web-login", tag = "auth", security(()), request_body = LoginRequest,
    responses((status = 200, body = User), (status = 401), (status = 403), (status = 429)))]
pub(crate) async fn web_login(
    State(st): State<AppState>,
    _: SameOrigin,
    ClientIp(ip): ClientIp,
    headers: HeaderMap,
    Json(req): Json<LoginRequest>,
) -> AppResult<Response> {
    let user = auth::check_login(&st, &ip, &req.username, &req.password).await?;
    let cookie = auth::create_session_of(&st, SessionKind::Player, user.id, &headers).await?;
    tracing::info!("web player login: {}", user.username);
    Ok(([(header::SET_COOKIE, cookie)], Json::<User>(user)).into_response())
}

/// Ends the web player session and clears its cookie. Same-origin requests only.
#[utoipa::path(post, path = "/api/v1/auth/web-logout", tag = "auth", security(()), responses((status = 204), (status = 403)))]
pub(crate) async fn web_logout(
    State(st): State<AppState>,
    _: SameOrigin,
    headers: HeaderMap,
) -> AppResult<Response> {
    let cookie = auth::destroy_session_of(&st, SessionKind::Player, &headers).await?;
    Ok((StatusCode::NO_CONTENT, [(header::SET_COOKIE, cookie)]).into_response())
}

// ---------- manifest and icons ----------

// Embedded on their own (not only in the built app) so they work before `npm run build` too.
const ICON_512: &[u8] = include_bytes!("../../../app/static/icons/icon-512.png");
const ICON_256: &[u8] = include_bytes!("../../../app/static/icons/icon-256.png");
const ICON_180: &[u8] = include_bytes!("../../../app/static/icons/apple-touch-icon.png");

const MANIFEST: &str = r##"{"name":"Mesic","short_name":"Mesic","start_url":"/","scope":"/","display":"standalone","background_color":"#0a0a0a","theme_color":"#0a0a0a","icons":[{"src":"/icons/icon-256.png","sizes":"256x256","type":"image/png"},{"src":"/icons/icon-512.png","sizes":"512x512","type":"image/png"}]}"##;

async fn manifest() -> Response {
    (
        [
            (header::CONTENT_TYPE, "application/manifest+json"),
            (header::CACHE_CONTROL, "no-cache"),
        ],
        MANIFEST,
    )
        .into_response()
}

async fn icon(axum::extract::Path(name): axum::extract::Path<String>) -> Response {
    let data = match name.as_str() {
        "icon-512.png" => ICON_512,
        "icon-256.png" => ICON_256,
        "apple-touch-icon.png" => ICON_180,
        _ => return StatusCode::NOT_FOUND.into_response(),
    };
    (
        [
            (header::CONTENT_TYPE, "image/png"),
            (header::CACHE_CONTROL, "public, max-age=86400"),
        ],
        data,
    )
        .into_response()
}

// ---------- app files ----------

/// One file of the built app.
pub(crate) struct File {
    pub data: Cow<'static, [u8]>,
    pub hash: [u8; 32],
}

fn embedded(path: &str) -> Option<File> {
    App::get(path).map(|f| File {
        hash: f.metadata.sha256_hash(),
        data: f.data,
    })
}

async fn fallback(
    State(st): State<AppState>,
    method: Method,
    uri: Uri,
    headers: HeaderMap,
) -> Response {
    serve(
        &st.config.public_url,
        &method,
        uri.path(),
        &headers,
        embedded,
    )
}

/// Whether `path` (with leading `/`) is a page of the player.
pub(crate) fn is_player_route(path: &str) -> bool {
    let first = path.trim_start_matches('/').split('/').next().unwrap_or("");
    PLAYER_ROUTES.contains(&first)
}

/// Answers a request the other routers didn't match: an app file, `index.html` for a player
/// page, or 404. `files` looks up a path inside the built app.
pub(crate) fn serve(
    public_url: &str,
    method: &Method,
    path: &str,
    headers: &HeaderMap,
    files: impl Fn(&str) -> Option<File>,
) -> Response {
    if method != Method::GET && method != Method::HEAD {
        return StatusCode::NOT_FOUND.into_response();
    }
    let rel = path.trim_start_matches('/');
    if rel.split(['/', '\\']).any(|s| s == "..") {
        return StatusCode::NOT_FOUND.into_response();
    }
    if !rel.is_empty() && !rel.ends_with('/') && rel != "index.html" {
        if let Some(f) = files(rel) {
            let cache = if rel.starts_with("_app/immutable/") {
                "public, max-age=31536000, immutable"
            } else {
                "no-cache"
            };
            return file_response(f, content_type(rel), cache, headers);
        }
    }
    if !is_player_route(path) {
        return StatusCode::NOT_FOUND.into_response();
    }
    match files("index.html") {
        Some(f) => index(&f.data, public_url),
        None => not_built(),
    }
}

fn file_response(f: File, ct: &str, cache: &str, headers: &HeaderMap) -> Response {
    let etag = format!("\"{}\"", hex::encode(&f.hash[..12]));
    let mut res = if headers
        .get(header::IF_NONE_MATCH)
        .is_some_and(|v| v.as_bytes() == etag.as_bytes())
    {
        StatusCode::NOT_MODIFIED.into_response()
    } else {
        ([(header::CONTENT_TYPE, ct)], f.data.into_owned()).into_response()
    };
    let h = res.headers_mut();
    h.insert(header::ETAG, HeaderValue::from_str(&etag).expect("etag"));
    h.insert(
        header::CACHE_CONTROL,
        HeaderValue::from_str(cache).expect("cache"),
    );
    h.insert(
        header::X_CONTENT_TYPE_OPTIONS,
        HeaderValue::from_static("nosniff"),
    );
    res
}

fn content_type(path: &str) -> &'static str {
    match path.rsplit('.').next() {
        Some("js") => "text/javascript; charset=utf-8",
        Some("css") => "text/css; charset=utf-8",
        Some("html") => "text/html; charset=utf-8",
        Some("json") => "application/json",
        Some("svg") => "image/svg+xml",
        Some("png") => "image/png",
        Some("ico") => "image/x-icon",
        Some("woff2") => "font/woff2",
        Some("txt") => "text/plain; charset=utf-8",
        Some("webmanifest") => "application/manifest+json",
        _ => "application/octet-stream",
    }
}

/// Tags added to the app's `<head>`: manifest, icons and home-screen web app settings.
const HEAD_EXTRA: &str = r#"<link rel="manifest" href="/manifest.webmanifest">
<link rel="icon" type="image/png" href="/icons/icon-256.png">
<link rel="apple-touch-icon" href="/icons/apple-touch-icon.png">
<meta name="mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-capable" content="yes">
<meta name="apple-mobile-web-app-title" content="Mesic">
<meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
</head>"#;

/// `index.html` with the web-only head tags, a CSP allowing exactly its inline bootstrap
/// script, and no caching (it names the current hashed assets).
fn index(html: &[u8], public_url: &str) -> Response {
    let html = String::from_utf8_lossy(html);
    let csp = csp(&inline_script_hashes(&html), public_url);
    let body = html.replacen("</head>", HEAD_EXTRA, 1);
    page(body, &csp)
}

fn page(body: String, csp: &str) -> Response {
    let mut res = (
        [
            (header::CONTENT_TYPE, "text/html; charset=utf-8"),
            (header::CACHE_CONTROL, "no-cache"),
        ],
        body,
    )
        .into_response();
    let h = res.headers_mut();
    h.insert(
        header::CONTENT_SECURITY_POLICY,
        HeaderValue::from_str(csp).expect("csp"),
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
    res
}

fn not_built() -> Response {
    page(
        "<!doctype html><meta charset=utf-8><title>Mesic</title><h1>Web player not built</h1>\
         <p>Run <code>npm ci &amp;&amp; npm run build</code> in <code>app/</code>, then rebuild the server.</p>"
            .into(),
        &csp(&[], ""),
    )
}

/// `'sha256-…'` sources for every inline `<script>` (SvelteKit's bootstrap).
pub(crate) fn inline_script_hashes(html: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut rest = html;
    while let Some(i) = rest.find("<script") {
        rest = &rest[i + 7..];
        let Some(end_tag) = rest.find('>') else { break };
        let attrs = &rest[..end_tag];
        rest = &rest[end_tag + 1..];
        let Some(close) = rest.find("</script>") else {
            break;
        };
        if !attrs.contains("src=") {
            let digest = Sha256::digest(&rest.as_bytes()[..close]);
            out.push(format!(
                "'sha256-{}'",
                base64::engine::general_purpose::STANDARD.encode(digest)
            ));
        }
        rest = &rest[close..];
    }
    out
}

/// Content-Security-Policy for the player: everything from this origin (plus PUBLIC_URL's origin,
/// which absolute stream URLs point to), inline styles (Svelte style attributes), blob: images.
pub(crate) fn csp(script_hashes: &[String], public_url: &str) -> String {
    let public = public_url
        .split_once("://")
        .map(|(scheme, rest)| {
            let host = rest.split(['/', '?', '#']).next().unwrap_or("");
            format!(" {scheme}://{host}")
        })
        .unwrap_or_default();
    let scripts = script_hashes.iter().fold(String::new(), |s, h| s + " " + h);
    format!(
        "default-src 'self'; script-src 'self'{scripts}; style-src 'self' 'unsafe-inline'; \
         img-src 'self' data: blob:{public}; media-src 'self' blob:{public}; connect-src 'self'{public}; \
         font-src 'self'; manifest-src 'self'; worker-src 'none'; frame-ancestors 'none'; \
         form-action 'self'; base-uri 'none'; object-src 'none'"
    )
}
