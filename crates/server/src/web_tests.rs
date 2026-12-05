//! Web player tests: cookie login/logout, cookie scope (player API yes, admin no), CSRF Origin
//! check, SPA fallback vs real 404s, cache headers.
use crate::config::Config;
use crate::state::AppState;
use crate::web::{self, File};
use axum::body::Body;
use axum::http::{header, HeaderMap, Method, Request, StatusCode};
use mesic_core::Role;
use std::borrow::Cow;
use tower::ServiceExt;

const HOST: &str = "mesic.test";
const ORIGIN: &str = "http://mesic.test";

async fn setup() -> (tempfile::TempDir, AppState) {
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config::for_test(dir.path());
    std::fs::create_dir_all(&cfg.data_dir).unwrap();
    std::fs::create_dir_all(&cfg.music_dir).unwrap();
    let db = crate::db::open(&cfg.data_dir.join("t.db")).await.unwrap();
    let st = AppState::new(db, cfg);
    crate::db::set_setting(&st.db, "onboarding_done", "true")
        .await
        .unwrap();
    crate::auth::create_user(&st, "root", "secret1", Role::Admin)
        .await
        .unwrap();
    crate::auth::create_user(&st, "bob", "secret2", Role::User)
        .await
        .unwrap();
    (dir, st)
}

async fn call(st: &AppState, req: Request<Body>) -> (StatusCode, HeaderMap, String) {
    let res = crate::app(st.clone()).oneshot(req).await.unwrap();
    let (p, b) = res.into_parts();
    let body = axum::body::to_bytes(b, usize::MAX).await.unwrap();
    (
        p.status,
        p.headers,
        String::from_utf8_lossy(&body).into_owned(),
    )
}

/// Request with Host, optional cookie and Origin, JSON body for non-GET.
fn req(
    method: Method,
    uri: &str,
    cookie: Option<&str>,
    origin: Option<&str>,
    body: Option<serde_json::Value>,
) -> Request<Body> {
    let mut r = Request::builder()
        .method(method)
        .uri(uri)
        .header(header::HOST, HOST);
    if let Some(c) = cookie {
        r = r.header(header::COOKIE, c);
    }
    if let Some(o) = origin {
        r = r.header(header::ORIGIN, o);
    }
    match body {
        Some(b) => r
            .header(header::CONTENT_TYPE, "application/json")
            .body(Body::from(b.to_string()))
            .unwrap(),
        None => r.body(Body::empty()).unwrap(),
    }
}

fn get(uri: &str, cookie: Option<&str>) -> Request<Body> {
    req(Method::GET, uri, cookie, None, None)
}

/// Logs in through the web endpoint; returns the `name=value` cookie pair and the full header.
async fn web_login(st: &AppState, user: &str, pw: &str) -> (StatusCode, String, String) {
    let body = serde_json::json!({ "username": user, "password": pw });
    let (s, h, _) = call(
        st,
        req(
            Method::POST,
            "/api/v1/auth/web-login",
            None,
            Some(ORIGIN),
            Some(body),
        ),
    )
    .await;
    let full = h
        .get(header::SET_COOKIE)
        .map(|v| v.to_str().unwrap().to_string())
        .unwrap_or_default();
    (s, full.split(';').next().unwrap_or("").to_string(), full)
}

#[tokio::test(flavor = "multi_thread")]
async fn cookie_login_and_logout() {
    let (_d, st) = setup().await;
    let creds = serde_json::json!({ "username": "bob", "password": "secret2" });
    // Login itself must be same-origin (login CSRF).
    for origin in [None, Some("http://evil.test")] {
        let r = req(
            Method::POST,
            "/api/v1/auth/web-login",
            None,
            origin,
            Some(creds.clone()),
        );
        assert_eq!(call(&st, r).await.0, StatusCode::FORBIDDEN);
    }
    let (s, c, _) = web_login(&st, "bob", "wrong").await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    assert!(c.is_empty());

    let (s, c, full) = web_login(&st, "bob", "secret2").await;
    assert_eq!(s, StatusCode::OK);
    assert!(c.starts_with("mesic_player=") && c.len() > 20, "{full}");
    for attr in ["HttpOnly", "SameSite=Strict", "Path=/", "Max-Age="] {
        assert!(full.contains(attr), "{attr} missing: {full}");
    }
    assert!(!full.contains("Secure"), "plain http: no Secure");

    let (s, _, body) = call(&st, get("/api/v1/me", Some(&c))).await;
    assert_eq!(s, StatusCode::OK);
    assert!(body.contains("\"bob\""));

    // Behind an HTTPS proxy the cookie is Secure.
    let mut r = req(
        Method::POST,
        "/api/v1/auth/web-login",
        None,
        Some(ORIGIN),
        Some(creds.clone()),
    );
    r.headers_mut()
        .insert("x-forwarded-proto", "https".parse().unwrap());
    let (_, h, _) = call(&st, r).await;
    assert!(h[header::SET_COOKIE].to_str().unwrap().contains("; Secure"));

    // Logout needs the same origin too, then clears the cookie and ends the session.
    let r = req(
        Method::POST,
        "/api/v1/auth/web-logout",
        Some(&c),
        Some("http://evil.test"),
        None,
    );
    assert_eq!(call(&st, r).await.0, StatusCode::FORBIDDEN);
    assert_eq!(
        call(&st, get("/api/v1/me", Some(&c))).await.0,
        StatusCode::OK
    );
    let r = req(
        Method::POST,
        "/api/v1/auth/web-logout",
        Some(&c),
        Some(ORIGIN),
        None,
    );
    let (s, h, _) = call(&st, r).await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    let cleared = h[header::SET_COOKIE].to_str().unwrap();
    assert!(cleared.starts_with("mesic_player=;") && cleared.contains("Max-Age=0"));
    assert_eq!(
        call(&st, get("/api/v1/me", Some(&c))).await.0,
        StatusCode::UNAUTHORIZED
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn cookie_login_is_rate_limited() {
    let (_d, st) = setup().await;
    for _ in 0..10 {
        assert_eq!(
            web_login(&st, "bob", "nope").await.0,
            StatusCode::UNAUTHORIZED
        );
    }
    assert_eq!(
        web_login(&st, "bob", "secret2").await.0,
        StatusCode::TOO_MANY_REQUESTS
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn cookie_works_on_player_api_with_origin_check() {
    let (_d, st) = setup().await;
    let (_, c, _) = web_login(&st, "bob", "secret2").await;
    for uri in [
        "/api/v1/home",
        "/api/v1/albums",
        "/api/v1/artists",
        "/api/v1/search?q=x",
        "/api/v1/playlists",
    ] {
        assert_eq!(
            call(&st, get(uri, Some(&c))).await.0,
            StatusCode::OK,
            "{uri}"
        );
        assert_eq!(
            call(&st, get(uri, None)).await.0,
            StatusCode::UNAUTHORIZED,
            "{uri}"
        );
    }
    // Missing track: authentication passed (404, not 401).
    assert_eq!(
        call(&st, get("/api/v1/tracks/999/stream-url", Some(&c)))
            .await
            .0,
        StatusCode::NOT_FOUND
    );

    // State-changing requests by cookie must come from this origin.
    let body = serde_json::json!({ "name": "Mine" });
    for origin in [None, Some("http://evil.test"), Some("null")] {
        let r = req(
            Method::POST,
            "/api/v1/playlists",
            Some(&c),
            origin,
            Some(body.clone()),
        );
        assert_eq!(call(&st, r).await.0, StatusCode::FORBIDDEN, "{origin:?}");
    }
    let r = req(
        Method::POST,
        "/api/v1/playlists",
        Some(&c),
        Some(ORIGIN),
        Some(body.clone()),
    );
    assert_eq!(call(&st, r).await.0, StatusCode::OK);
    let r = req(
        Method::POST,
        "/api/v1/plays",
        Some(&c),
        None,
        Some(
            serde_json::json!({ "track_id": 1, "listened_ms": 1000, "skipped": false, "played_at": 0 }),
        ),
    );
    assert_eq!(call(&st, r).await.0, StatusCode::FORBIDDEN);

    // A request with an Authorization header is never authenticated by the cookie.
    let mut r = get("/api/v1/me", Some(&c));
    r.headers_mut()
        .insert(header::AUTHORIZATION, "Bearer garbage".parse().unwrap());
    assert_eq!(call(&st, r).await.0, StatusCode::UNAUTHORIZED);

    // A disabled user's cookie stops working.
    sqlx::query("UPDATE users SET disabled = 1 WHERE username = 'bob'")
        .execute(&st.db)
        .await
        .unwrap();
    assert_eq!(
        call(&st, get("/api/v1/me", Some(&c))).await.0,
        StatusCode::UNAUTHORIZED
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn player_and_admin_cookies_do_not_cross() {
    let (_d, st) = setup().await;
    // An admin signed in to the web player...
    let (s, c, _) = web_login(&st, "root", "secret1").await;
    assert_eq!(s, StatusCode::OK);
    let token = c.strip_prefix("mesic_player=").unwrap();
    // ...gets no admin panel: neither with the player cookie nor with its value as the admin cookie.
    for cookie in [c.clone(), format!("mesic_session={token}")] {
        let (s, h, _) = call(&st, get("/admin", Some(&cookie))).await;
        assert_eq!(s, StatusCode::SEE_OTHER, "{cookie}");
        assert_eq!(h[header::LOCATION], "/admin/login");
        let (s, _, _) = call(&st, get("/admin/users", Some(&cookie))).await;
        assert_eq!(s, StatusCode::SEE_OTHER);
        let r = req(
            Method::POST,
            "/admin/scan",
            Some(&cookie),
            Some(ORIGIN),
            None,
        );
        assert_eq!(call(&st, r).await.0, StatusCode::SEE_OTHER);
    }
    // ...and no admin JSON API either (Bearer only).
    assert_eq!(
        call(&st, get("/api/v1/admin/ping", Some(&c))).await.0,
        StatusCode::FORBIDDEN
    );

    // The admin panel cookie is not a player session (and its value is no player cookie).
    let admin = crate::auth::create_session(&st, 1, &Default::default())
        .await
        .unwrap();
    let admin = admin
        .to_str()
        .unwrap()
        .split(';')
        .next()
        .unwrap()
        .to_string();
    assert_eq!(
        call(&st, get("/admin", Some(&admin))).await.0,
        StatusCode::OK
    );
    let value = admin.strip_prefix("mesic_session=").unwrap();
    for cookie in [admin.clone(), format!("mesic_player={value}")] {
        assert_eq!(
            call(&st, get("/api/v1/me", Some(&cookie))).await.0,
            StatusCode::UNAUTHORIZED,
            "{cookie}"
        );
    }
    // Admin logout leaves the player session alone.
    let r = req(
        Method::POST,
        "/admin/logout",
        Some(&admin),
        Some(ORIGIN),
        None,
    );
    call(&st, r).await;
    assert_eq!(
        call(&st, get("/api/v1/me", Some(&c))).await.0,
        StatusCode::OK
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn spa_fallback_only_for_player_routes() {
    let (_d, st) = setup().await;
    // Player pages: the app (or the "not built" page), never cached, with a CSP.
    for uri in [
        "/",
        "/login",
        "/album/3",
        "/artist/1",
        "/search",
        "/settings",
        "/now",
    ] {
        let (s, h, body) = call(&st, get(uri, None)).await;
        assert_eq!(s, StatusCode::OK, "{uri}");
        assert!(h[header::CONTENT_TYPE]
            .to_str()
            .unwrap()
            .starts_with("text/html"));
        assert_eq!(h[header::CACHE_CONTROL], "no-cache", "{uri}");
        let csp = h[header::CONTENT_SECURITY_POLICY].to_str().unwrap();
        assert!(csp.contains("frame-ancestors 'none'") && csp.contains("media-src 'self'"));
        assert!(body.contains("Mesic"));
    }
    // Everything else keeps its own answer; unknown paths stay 404.
    for uri in [
        "/api/v1/nope",
        "/api/nope",
        "/api",
        "/admin/nope",
        "/_app/immutable/missing.js",
        "/whatever",
        "/downloads",
        "/index.html",
        "/../etc/passwd",
    ] {
        let (s, _, body) = call(&st, get(uri, None)).await;
        assert_eq!(s, StatusCode::NOT_FOUND, "{uri}");
        assert!(!body.contains("<html"), "{uri} served a page");
    }
    assert_eq!(call(&st, get("/health", None)).await.2, "ok");
    let (s, h, _) = call(&st, get("/admin", None)).await;
    assert_eq!(s, StatusCode::SEE_OTHER);
    assert_eq!(h[header::LOCATION], "/admin/login");
    assert_eq!(
        call(&st, get("/api/v1/me", None)).await.0,
        StatusCode::UNAUTHORIZED
    );
    let (s, _, body) = call(&st, get("/rest/ping.view?f=json", None)).await;
    assert_eq!(s, StatusCode::OK);
    assert!(body.contains("subsonic-response"));
    let (_, _, body) = call(&st, get("/s/not-a-token", None)).await;
    assert!(!body.contains("__sveltekit") && !body.contains("Web player not built"));
    let (_, _, body) = call(&st, get("/join/ABCDEF", None)).await;
    assert!(!body.contains("__sveltekit") && !body.contains("Web player not built"));
    // Only GET/HEAD fall back.
    let r = req(Method::POST, "/album/3", None, Some(ORIGIN), None);
    assert_eq!(call(&st, r).await.0, StatusCode::NOT_FOUND);

    // Manifest and icons for "Add to home screen".
    let (s, h, body) = call(&st, get("/manifest.webmanifest", None)).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(h[header::CONTENT_TYPE], "application/manifest+json");
    let m: serde_json::Value = serde_json::from_str(&body).unwrap();
    assert_eq!(m["start_url"], "/");
    for icon in m["icons"].as_array().unwrap() {
        let (s, h, _) = call(&st, get(icon["src"].as_str().unwrap(), None)).await;
        assert_eq!(s, StatusCode::OK);
        assert_eq!(h[header::CONTENT_TYPE], "image/png");
    }
    assert_eq!(
        call(&st, get("/icons/nope.png", None)).await.0,
        StatusCode::NOT_FOUND
    );
}

const INDEX: &str = "<!doctype html><html><head><title>Mesic</title></head><body>\
<script src=\"/_app/x.js\"></script><script>\n\tboot();\n</script></body></html>";

fn fake(path: &str) -> Option<File> {
    let data: &'static [u8] = match path {
        "index.html" => INDEX.as_bytes(),
        "_app/immutable/entry/start.abc123.js" => b"export{}",
        "_app/version.json" => b"{\"version\":\"1\"}",
        _ => return None,
    };
    Some(File {
        data: Cow::Borrowed(data),
        hash: [7; 32],
    })
}

fn serve(path: &str, headers: &HeaderMap) -> axum::response::Response {
    web::serve(
        "https://music.example.com",
        &Method::GET,
        path,
        headers,
        fake,
    )
}

#[tokio::test]
async fn cache_headers_and_index() {
    let none = HeaderMap::new();
    // Hashed assets: cached forever, with an ETag.
    let r = serve("/_app/immutable/entry/start.abc123.js", &none);
    assert_eq!(r.status(), StatusCode::OK);
    let h = r.headers();
    assert_eq!(
        h[header::CACHE_CONTROL],
        "public, max-age=31536000, immutable"
    );
    assert_eq!(h[header::CONTENT_TYPE], "text/javascript; charset=utf-8");
    let etag = h[header::ETAG].clone();
    let mut cond = HeaderMap::new();
    cond.insert(header::IF_NONE_MATCH, etag);
    assert_eq!(
        serve("/_app/immutable/entry/start.abc123.js", &cond).status(),
        StatusCode::NOT_MODIFIED
    );
    // Unhashed files are revalidated.
    let r = serve("/_app/version.json", &none);
    assert_eq!(r.headers()[header::CACHE_CONTROL], "no-cache");

    // index.html: no-cache, web-only head tags, CSP with the inline script's hash.
    let r = serve("/playlist/9", &none);
    assert_eq!(r.status(), StatusCode::OK);
    assert_eq!(r.headers()[header::CACHE_CONTROL], "no-cache");
    let csp = r.headers()[header::CONTENT_SECURITY_POLICY]
        .to_str()
        .unwrap()
        .to_string();
    let hashes = web::inline_script_hashes(INDEX);
    assert_eq!(hashes.len(), 1, "the external script is not hashed");
    assert!(csp.contains(&format!("script-src 'self' {}", hashes[0])));
    assert!(csp.contains("media-src 'self' blob: https://music.example.com;"));
    assert!(!csp.contains("unsafe-eval"));
    let body = axum::body::to_bytes(r.into_body(), usize::MAX)
        .await
        .unwrap();
    let body = String::from_utf8_lossy(&body);
    assert!(body.contains(r#"<link rel="manifest" href="/manifest.webmanifest">"#));
    assert!(body.contains("boot();"));

    // Without a built app the player pages explain how to build it.
    let r = web::serve("", &Method::GET, "/", &none, |_| None);
    assert_eq!(r.status(), StatusCode::OK);
    let body = axum::body::to_bytes(r.into_body(), usize::MAX)
        .await
        .unwrap();
    assert!(String::from_utf8_lossy(&body).contains("Web player not built"));
}

#[test]
fn inline_script_hash_matches_csp_spec() {
    // CSP hashes cover the exact text between the tags.
    let h = web::inline_script_hashes("<script>alert(1)</script>");
    assert_eq!(h, ["'sha256-bhHHL3z2vDgxUt0W3dWQOrprscmda2Y5pLsLg4GF+pI='"]);
    assert!(web::is_player_route("/"));
    assert!(web::is_player_route("/album/1"));
    assert!(!web::is_player_route("/api/v1/albums"));
    assert!(!web::is_player_route("/admin"));
}
