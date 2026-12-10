//! Admin panel HTTP tests (tower oneshot).
use crate::config::Config;
use crate::state::AppState;
use axum::body::Body;
use axum::http::{header, HeaderMap, Method, Request, StatusCode};
use mesic_core::{Id, Role};
use std::time::Duration;
use tower::ServiceExt;

pub(super) const HOST: &str = "mesic.test";
pub(super) const ORIGIN: &str = "http://mesic.test";

/// An onboarded install (setup wizard finished), which most tests exercise.
pub(super) async fn setup() -> (tempfile::TempDir, AppState) {
    let (dir, st) = fresh().await;
    crate::db::set_setting(&st.db, "onboarding_done", "true")
        .await
        .unwrap();
    (dir, st)
}

/// A fresh install: empty database, onboarding pending.
pub(super) async fn fresh() -> (tempfile::TempDir, AppState) {
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config::for_test(dir.path());
    std::fs::create_dir_all(&cfg.data_dir).unwrap();
    std::fs::create_dir_all(&cfg.music_dir).unwrap();
    let db = crate::db::open(&cfg.data_dir.join("t.db")).await.unwrap();
    (dir, AppState::new(db, cfg))
}

pub(super) async fn call(st: &AppState, req: Request<Body>) -> (StatusCode, HeaderMap, String) {
    let res = crate::app(st.clone()).oneshot(req).await.unwrap();
    let (p, b) = res.into_parts();
    let body = axum::body::to_bytes(b, usize::MAX).await.unwrap();
    (
        p.status,
        p.headers,
        String::from_utf8_lossy(&body).into_owned(),
    )
}

/// Request with Host, optional session cookie and (for POST) a same-origin Origin header.
pub(super) fn req(method: Method, uri: &str, cookie: Option<&str>, body: Body) -> Request<Body> {
    let mut r = Request::builder()
        .method(method.clone())
        .uri(uri)
        .header(header::HOST, HOST);
    if let Some(c) = cookie {
        r = r.header(header::COOKIE, c);
    }
    if method != Method::GET {
        r = r.header(header::ORIGIN, ORIGIN);
    }
    r.body(body).unwrap()
}

pub(super) fn get(uri: &str, cookie: Option<&str>) -> Request<Body> {
    req(Method::GET, uri, cookie, Body::empty())
}

pub(super) fn post_form(uri: &str, cookie: Option<&str>, form: &str) -> Request<Body> {
    let mut r = req(Method::POST, uri, cookie, Body::from(form.to_string()));
    r.headers_mut().insert(
        header::CONTENT_TYPE,
        "application/x-www-form-urlencoded".parse().unwrap(),
    );
    r
}

pub(super) async fn session(st: &AppState, user_id: Id) -> String {
    let c = crate::auth::create_session(st, user_id, &Default::default())
        .await
        .unwrap();
    c.to_str().unwrap().split(';').next().unwrap().to_string()
}

pub(super) async fn users(st: &AppState) -> (String, String, Id) {
    let admin = crate::auth::create_user(st, "root", "secret1", Role::Admin)
        .await
        .unwrap();
    let bob = crate::auth::create_user(st, "bob", "secret2", Role::User)
        .await
        .unwrap();
    (session(st, admin).await, session(st, bob).await, bob)
}

/// Minimal 16-bit mono PCM WAV (lofty-readable, scanner-indexable).
pub(super) fn wav(samples: u32) -> Vec<u8> {
    let rate = 8000u32;
    let data_len = samples * 2;
    let mut v = Vec::with_capacity(44 + data_len as usize);
    v.extend_from_slice(b"RIFF");
    v.extend_from_slice(&(36 + data_len).to_le_bytes());
    v.extend_from_slice(b"WAVEfmt ");
    v.extend_from_slice(&16u32.to_le_bytes());
    v.extend_from_slice(&1u16.to_le_bytes());
    v.extend_from_slice(&1u16.to_le_bytes());
    v.extend_from_slice(&rate.to_le_bytes());
    v.extend_from_slice(&(rate * 2).to_le_bytes());
    v.extend_from_slice(&2u16.to_le_bytes());
    v.extend_from_slice(&16u16.to_le_bytes());
    v.extend_from_slice(b"data");
    v.extend_from_slice(&data_len.to_le_bytes());
    for i in 0..samples {
        let s = ((i as f32 * 0.3).sin() * 8000.0) as i16;
        v.extend_from_slice(&s.to_le_bytes());
    }
    v
}

#[tokio::test(flavor = "multi_thread")]
async fn login_page_and_redirects() {
    let (_d, st) = setup().await;
    let (s, h, body) = call(&st, get("/admin/login", None)).await;
    assert_eq!(s, StatusCode::OK);
    assert!(body.contains("Admin login"));
    assert!(h[header::CONTENT_SECURITY_POLICY]
        .to_str()
        .unwrap()
        .contains("script-src 'self'"));
    let (s, h, _) = call(&st, get("/admin", None)).await;
    assert!(s.is_redirection(), "{s}");
    assert_eq!(h[header::LOCATION], "/admin/login");
    let (s, h, _) = call(&st, get("/admin/users", None)).await;
    assert!(s.is_redirection());
    assert_eq!(h[header::LOCATION], "/admin/login");
    let (s, h, css) = call(&st, get("/admin/assets/admin.css", None)).await;
    assert_eq!(s, StatusCode::OK);
    assert!(h[header::CONTENT_TYPE]
        .to_str()
        .unwrap()
        .starts_with("text/css"));
    assert!(css.contains("--bg"));
    assert_eq!(
        call(&st, get("/admin/assets/htmx-2.0.4.min.js", None))
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(
        call(&st, get("/admin/assets/../Cargo.toml", None)).await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn login_logout_flow() {
    let (_d, st) = setup().await;
    users(&st).await;
    // Wrong password.
    let (s, _, body) = call(
        &st,
        post_form("/admin/login", None, "username=root&password=nope"),
    )
    .await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    assert!(body.contains("Wrong username or password"));
    // Non-admin can't log in to the panel.
    let (s, h, _) = call(
        &st,
        post_form("/admin/login", None, "username=bob&password=secret2"),
    )
    .await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    assert!(h.get(header::SET_COOKIE).is_none());
    // Cross-origin login POST refused.
    let mut r = post_form("/admin/login", None, "username=root&password=secret1");
    r.headers_mut()
        .insert(header::ORIGIN, "http://evil.example".parse().unwrap());
    assert_eq!(call(&st, r).await.0, StatusCode::FORBIDDEN);
    // Admin login sets a strict cookie and lands on the dashboard.
    let (s, h, _) = call(
        &st,
        post_form("/admin/login", None, "username=root&password=secret1"),
    )
    .await;
    assert!(s.is_redirection());
    let set = h[header::SET_COOKIE].to_str().unwrap().to_string();
    assert!(set.contains("HttpOnly") && set.contains("SameSite=Strict"));
    let cookie = set.split(';').next().unwrap().to_string();
    let (s, _, body) = call(&st, get("/admin", Some(&cookie))).await;
    assert_eq!(s, StatusCode::OK);
    assert!(body.contains("Dashboard") && body.contains("Signed in as"));
    // Logout invalidates the session.
    let (s, _, _) = call(&st, post_form("/admin/logout", Some(&cookie), "")).await;
    assert!(s.is_redirection());
    let (s, h, _) = call(&st, get("/admin", Some(&cookie))).await;
    assert!(s.is_redirection());
    assert_eq!(h[header::LOCATION], "/admin/login");
}

const GET_ROUTES: &[&str] = &[
    "/admin",
    "/admin/",
    "/admin/library",
    "/admin/library?q=abc",
    "/admin/upload",
    "/admin/files",
    "/admin/files?root=music",
    "/admin/files?root=trash",
    "/admin/library?missing=1",
    "/admin/scan",
    "/admin/users",
    "/admin/stats",
    "/admin/playlists",
    "/admin/shares",
    "/admin/settings",
    "/admin/transcodes",
    "/admin/logs",
    "/admin/logs/lines",
    "/admin/logs/lines?level=warn&q=scan",
    "/admin/logs/download",
    "/admin/settings?tab=streaming",
    "/admin/groups",
    "/admin/analysis",
];

#[tokio::test(flavor = "multi_thread")]
async fn non_admin_gets_403_everywhere() {
    let (_d, st) = setup().await;
    let (admin, bob, bob_id) = users(&st).await;
    let user_page = format!("/admin/users/{bob_id}");
    let mut gets: Vec<&str> = GET_ROUTES.to_vec();
    gets.extend([
        user_page.as_str(),
        "/admin/library/artist/1",
        "/admin/library/album/1",
        "/admin/library/track/1",
        "/admin/scan/events",
    ]);
    for uri in &gets {
        let (s, _, _) = call(&st, get(uri, Some(&bob))).await;
        assert_eq!(s, StatusCode::FORBIDDEN, "GET {uri}");
    }
    let posts = [
        "/admin/scan",
        "/admin/users",
        "/admin/users/1/password",
        "/admin/users/1/role",
        "/admin/users/1/downloads",
        "/admin/users/1/delete",
        "/admin/users/1/subsonic",
        "/admin/devices/x/revoke",
        "/admin/playlists/1/delete",
        "/admin/shares/x/revoke",
        "/admin/settings",
        "/admin/transcodes/pause",
        "/admin/transcodes/clear",
        "/admin/transcodes/rebuild",
        "/admin/transcodes/retry",
        "/admin/library/track/1",
        "/admin/upload?name=a.mp3",
        "/admin/groups/ABCDEF/end",
        "/admin/analysis/pause",
        "/admin/analysis/resume",
        "/admin/analysis/wake",
        "/admin/analysis/workers",
        "/admin/analysis/recommend",
        "/admin/analysis/reset-weights",
        "/admin/update",
        "/admin/update/check",
    ];
    for uri in posts {
        let (s, _, _) = call(&st, post_form(uri, Some(&bob), "")).await;
        assert_eq!(s, StatusCode::FORBIDDEN, "POST {uri}");
    }
    // Nothing changed for bob.
    let role: String = sqlx::query_scalar("SELECT role FROM users WHERE id = 1")
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(role, "admin");
    // The admin can render every page.
    for uri in GET_ROUTES.iter().copied().chain([user_page.as_str()]) {
        let (s, _, body) = call(&st, get(uri, Some(&admin))).await;
        assert_eq!(s, StatusCode::OK, "admin GET {uri}: {body}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn csrf_origin_check() {
    let (_d, st) = setup().await;
    let (admin, _, bob_id) = users(&st).await;
    let uri = format!("/admin/users/{bob_id}/role");
    // No Origin/Referer.
    let mut r = post_form(&uri, Some(&admin), "role=admin");
    r.headers_mut().remove(header::ORIGIN);
    assert_eq!(call(&st, r).await.0, StatusCode::FORBIDDEN);
    // Foreign origin.
    let mut r = post_form(&uri, Some(&admin), "role=admin");
    r.headers_mut()
        .insert(header::ORIGIN, "https://evil.example".parse().unwrap());
    assert_eq!(call(&st, r).await.0, StatusCode::FORBIDDEN);
    // Origin "null" (sandboxed iframe / data: URL).
    let mut r = post_form(&uri, Some(&admin), "role=admin");
    r.headers_mut()
        .insert(header::ORIGIN, "null".parse().unwrap());
    assert_eq!(call(&st, r).await.0, StatusCode::FORBIDDEN);
    let role: String = sqlx::query_scalar("SELECT role FROM users WHERE id = ?")
        .bind(bob_id)
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(role, "user");
    // Same-origin Referer works when Origin is absent.
    let mut r = post_form(&uri, Some(&admin), "role=admin");
    r.headers_mut().remove(header::ORIGIN);
    r.headers_mut().insert(
        header::REFERER,
        format!("{ORIGIN}/admin/users").parse().unwrap(),
    );
    let (s, h, _) = call(&st, r).await;
    assert!(s.is_redirection());
    let loc = h[header::LOCATION].to_str().unwrap();
    assert!(loc.starts_with("/admin/users?msg="));
    // The signed flash renders; a tampered one doesn't.
    let (_, _, body) = call(&st, get(loc, Some(&admin))).await;
    assert!(body.contains("bob is now admin."), "{body}");
    let forged = "/admin/users?msg=Hacked&sig=00";
    let (_, _, body) = call(&st, get(forged, Some(&admin))).await;
    assert!(!body.contains("Hacked"));
}

#[tokio::test(flavor = "multi_thread")]
async fn user_management_guards() {
    let (_d, st) = setup().await;
    let (admin, _, bob_id) = users(&st).await;
    // Can't delete or demote yourself.
    call(&st, post_form("/admin/users/1/delete", Some(&admin), "")).await;
    call(
        &st,
        post_form("/admin/users/1/role", Some(&admin), "role=user"),
    )
    .await;
    let (n, role): (i64, String) =
        sqlx::query_as("SELECT COUNT(*), MAX(role) FROM users WHERE id = 1")
            .fetch_one(&st.db)
            .await
            .unwrap();
    assert_eq!((n, role.as_str()), (1, "admin"));
    // Create, disable downloads, revoke a device, delete.
    let (s, _, _) = call(
        &st,
        post_form(
            "/admin/users",
            Some(&admin),
            "username=carol&password=pw1234&role=user",
        ),
    )
    .await;
    assert!(s.is_redirection());
    // A refused create says why and reopens the dialog with the username (never the password).
    for (form, why, field) in [
        (
            "username=carol&password=pw9876&role=admin",
            "already taken",
            "username",
        ),
        (
            "username=dave&password=pw1&role=user",
            "too short",
            "password",
        ),
        (
            "username=%20&password=pw9876&role=user",
            "Enter a username",
            "username",
        ),
    ] {
        let (s, h, _) = call(&st, post_form("/admin/users", Some(&admin), form)).await;
        assert!(s.is_redirection(), "{form}");
        let loc = h[header::LOCATION].to_str().unwrap().to_string();
        assert!(!loc.contains("pw9876") && !loc.contains("pw1&"), "{loc}");
        let (_, _, page) = call(&st, get(&loc, Some(&admin))).await;
        assert!(
            page.contains(why) && !page.contains("needs 4+"),
            "{form}: {page}"
        );
        assert!(page.contains("data-open-on-load"), "{form}");
        assert!(!page.contains("pw9876"));
        let invalid = format!("name=\"{field}\" ");
        let at = page.find(&invalid).expect("field");
        let tag_end = at + page[at..].find('>').unwrap();
        assert!(
            page[at..tag_end].contains("aria-invalid=\"true\""),
            "{form}"
        );
    }
    let (_, _, page) = call(
        &st,
        get(
            "/admin/users?new=carol&role=admin&field=username&msg=%21forged&sig=00",
            Some(&admin),
        ),
    )
    .await;
    assert!(!page.contains("forged") && !page.contains("data-open-on-load"));
    call(
        &st,
        post_form(
            &format!("/admin/users/{bob_id}/downloads"),
            Some(&admin),
            "enabled=0",
        ),
    )
    .await;
    sqlx::query("INSERT INTO devices(id, user_id, name, download_key, created_at) VALUES ('dev1', ?, 'Phone', 'k', 0)")
        .bind(bob_id)
        .execute(&st.db)
        .await
        .unwrap();
    let (_, _, page) = call(&st, get(&format!("/admin/users/{bob_id}"), Some(&admin))).await;
    assert!(page.contains("Phone") && page.contains("check-in overdue"));
    call(
        &st,
        post_form("/admin/devices/dev1/revoke", Some(&admin), ""),
    )
    .await;
    let (dl, revoked): (bool, bool) = sqlx::query_as(
        "SELECT u.downloads_enabled, d.revoked FROM users u JOIN devices d ON d.user_id = u.id WHERE u.id = ?",
    )
    .bind(bob_id)
    .fetch_one(&st.db)
    .await
    .unwrap();
    assert!(!dl && revoked);
    // Subsonic app password: generated one is shown once on the page the POST redirects to,
    // never in a URL; reloading that page neither shows it again nor generates a new one.
    let sub = format!("/admin/users/{bob_id}/subsonic");
    let (s, h, _) = call(&st, post_form(&sub, Some(&admin), "action=generate")).await;
    assert!(s.is_redirection());
    let loc = h[header::LOCATION].to_str().unwrap().to_string();
    assert!(
        loc.starts_with(&format!("/admin/users/{bob_id}?tab=access&msg=")),
        "{loc}"
    );
    let (s, h, body) = call(&st, get(&loc, Some(&admin))).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(h[header::CACHE_CONTROL], "no-store");
    let stored = |st: AppState| async move {
        sqlx::query_scalar::<_, Option<String>>("SELECT subsonic_password FROM users WHERE id = ?")
            .bind(bob_id)
            .fetch_one(&st.db)
            .await
            .unwrap()
            .and_then(|e| crate::subsonic::auth::decrypt(&st, &e))
    };
    let plain = stored(st.clone()).await.unwrap();
    assert!(body.contains(&plain) && body.contains("not shown again"));
    assert!(!loc.contains(&plain));
    let (_, _, again) = call(&st, get(&loc, Some(&admin))).await;
    assert!(!again.contains(&plain) && !again.contains("not shown again"));
    assert_eq!(stored(st.clone()).await.as_deref(), Some(plain.as_str()));
    // Another admin session never sees a secret generated in this one.
    call(&st, post_form(&sub, Some(&admin), "action=generate")).await;
    let other = session(&st, 1).await;
    let (_, _, theirs) = call(&st, get(&loc, Some(&other))).await;
    assert!(!theirs.contains("not shown again"));
    let (s, h, _) = call(
        &st,
        post_form(&sub, Some(&admin), "action=set&password=short"),
    )
    .await;
    assert!(s.is_redirection() && h[header::LOCATION].to_str().unwrap().contains("msg=%21"));
    call(
        &st,
        post_form(&sub, Some(&admin), "action=set&password=longenough1"),
    )
    .await;
    assert_eq!(stored(st.clone()).await.as_deref(), Some("longenough1"));
    call(&st, post_form(&sub, Some(&admin), "action=clear")).await;
    assert!(stored(st.clone()).await.is_none());
    call(
        &st,
        post_form(&format!("/admin/users/{bob_id}/delete"), Some(&admin), ""),
    )
    .await;
    let names: Vec<String> = sqlx::query_scalar("SELECT username FROM users ORDER BY username")
        .fetch_all(&st.db)
        .await
        .unwrap();
    assert_eq!(names, ["carol", "root"]);
    // Settings round-trip and validation.
    let (s, _, _) = call(
        &st,
        post_form(
            "/admin/settings",
            Some(&admin),
            "tier_low=1&tier_high=1&lyrics_online=&download_checkin_days=14&group_max_session_minutes=90",
        ),
    )
    .await;
    assert!(s.is_redirection());
    assert_eq!(
        crate::db::setting(&st.db, "prebuild_tiers").await.unwrap(),
        "low,high"
    );
    assert!(!crate::db::setting_bool(&st.db, "lyrics_online", true).await);
    assert_eq!(
        crate::db::setting(&st.db, "download_checkin_days")
            .await
            .unwrap(),
        "14"
    );
    call(
        &st,
        post_form(
            "/admin/settings",
            Some(&admin),
            "download_checkin_days=0&group_max_session_minutes=90",
        ),
    )
    .await;
    assert_eq!(
        crate::db::setting(&st.db, "download_checkin_days")
            .await
            .unwrap(),
        "14"
    );
}

fn upload_req(name: &str, cookie: &str, data: Vec<u8>) -> Request<Body> {
    let uri = format!("/admin/upload?name={}", super::enc(name));
    let mut r = req(Method::POST, &uri, Some(cookie), Body::from(data));
    r.headers_mut().insert(
        header::CONTENT_TYPE,
        "application/octet-stream".parse().unwrap(),
    );
    r
}

#[tokio::test(flavor = "multi_thread")]
async fn upload_appears_after_scan_and_tags_edit() {
    let (_d, st) = setup().await;
    let (admin, _, _) = users(&st).await;
    let (s, _, body) = call(&st, upload_req("Test Tone.wav", &admin, wav(8000))).await;
    assert_eq!(s, StatusCode::CREATED, "{body}");
    assert!(
        body.contains("Unknown Artist/Unknown Album/Test Tone.wav"),
        "{body}"
    );
    // Same name again: kept, not overwritten.
    let (s, _, body) = call(&st, upload_req("Test Tone.wav", &admin, wav(4000))).await;
    assert_eq!(s, StatusCode::CREATED);
    assert!(body.contains("Test Tone (1).wav"), "{body}");

    // The upload triggered a scan in the background: wait for the tracks.
    let mut ids: Vec<Id> = Vec::new();
    for _ in 0..100 {
        ids = sqlx::query_scalar("SELECT id FROM tracks ORDER BY path")
            .fetch_all(&st.db)
            .await
            .unwrap();
        if ids.len() == 2 && !st.scan_status().running {
            break;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    assert_eq!(ids.len(), 2, "uploads not indexed");
    let (_, _, page) = call(&st, get("/admin/library?q=test%20tone", Some(&admin))).await;
    assert!(
        page.contains("Test Tone") && page.contains("uploaded"),
        "{page}"
    );

    // Tag edit on a writable upload: written to the file and the DB.
    let id = ids[0];
    let (s, _, _) = call(
        &st,
        post_form(
            &format!("/admin/library/track/{id}"),
            Some(&admin),
            "title=Sine+Wave&artist=Lab&album=Tests&track_no=3&year=2024&genre=Noise",
        ),
    )
    .await;
    assert!(s.is_redirection());
    let (title, artist, album, no, path): (String, String, String, i64, String) = sqlx::query_as(
        "SELECT t.title, ar.name, al.title, t.track_no, t.path FROM tracks t JOIN artists ar ON ar.id = t.artist_id \
         JOIN albums al ON al.id = t.album_id WHERE t.id = ?",
    )
    .bind(id)
    .fetch_one(&st.db)
    .await
    .unwrap();
    assert_eq!(
        (title.as_str(), artist.as_str(), album.as_str(), no),
        ("Sine Wave", "Lab", "Tests", 3)
    );
    let m = crate::scanner::read_meta(
        std::path::Path::new(&path),
        &st.config.covers_dir(),
        &Default::default(),
    );
    assert_eq!(
        (m.title.as_str(), m.artist.as_str(), m.year),
        ("Sine Wave", "Lab", Some(2024))
    );
    // A rescan keeps the edit (file and DB agree).
    crate::scanner::run_scan(&st).await.unwrap();
    let t: String = sqlx::query_scalar("SELECT title FROM tracks WHERE id = ?")
        .bind(id)
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(t, "Sine Wave");

    // Read-only file: DB override.
    let id2 = ids[1];
    let p2: String = sqlx::query_scalar("SELECT path FROM tracks WHERE id = ?")
        .bind(id2)
        .fetch_one(&st.db)
        .await
        .unwrap();
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(&p2, std::fs::Permissions::from_mode(0o444)).unwrap();
    let ro = !super::library::is_writable(std::path::Path::new(&p2));
    let (_, h, _) = call(
        &st,
        post_form(
            &format!("/admin/library/track/{id2}"),
            Some(&admin),
            "title=Other&artist=Lab&album=Tests",
        ),
    )
    .await;
    let t: String = sqlx::query_scalar("SELECT title FROM tracks WHERE id = ?")
        .bind(id2)
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(t, "Other");
    if ro {
        // (Skipped when running as root, where the mode bits don't make the file read-only.)
        let n: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM tag_overrides WHERE track_id = ?")
            .bind(id2)
            .fetch_one(&st.db)
            .await
            .unwrap();
        assert_eq!(n, 1);
        assert!(h[header::LOCATION].to_str().unwrap().contains("database"));
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn upload_rejects_bad_names() {
    let (_d, st) = setup().await;
    let (admin, _, _) = users(&st).await;
    for name in [
        "../evil.wav",
        "../../etc/evil.wav",
        "a/b.wav",
        "..\\evil.wav",
        ".hidden.wav",
        "..",
        "evil.exe",
        "noext",
        "",
        "x\u{0}.wav",
    ] {
        let (s, _, body) = call(&st, upload_req(name, &admin, wav(100))).await;
        assert_eq!(s, StatusCode::BAD_REQUEST, "{name:?}: {body}");
    }
    // Not audio despite the extension.
    let (s, _, _) = call(
        &st,
        upload_req("fake.mp3", &admin, b"hello world".repeat(50)),
    )
    .await;
    assert_eq!(s, StatusCode::UNPROCESSABLE_ENTITY);
    // Nothing was written anywhere.
    let files: Vec<_> = walkdir::WalkDir::new(&st.config.data_dir)
        .into_iter()
        .filter_map(Result::ok)
        .filter(|e| {
            e.file_type().is_file()
                && e.path()
                    .extension()
                    .is_some_and(|x| x == "wav" || x == "mp3")
        })
        .collect();
    assert!(files.is_empty(), "{files:?}");
    assert!(!st
        .config
        .data_dir
        .parent()
        .unwrap()
        .join("evil.wav")
        .exists());
}

#[test]
fn helpers() {
    assert_eq!(super::fmt_time(Some(0)), "1970-01-01 00:00 UTC");
    assert_eq!(super::fmt_time(Some(1_767_225_600)), "2026-01-01 00:00 UTC");
    assert_eq!(super::fmt_time(Some(951_782_400)), "2000-02-29 00:00 UTC");
    assert_eq!(super::fmt_bytes(1536), "1.5 KB");
    assert_eq!(super::fmt_dur(185_000), "3:05");
    assert!(super::library::check_upload_name("Song: One.mp3").is_ok());
    assert!(super::library::check_upload_name("../x.mp3").is_err());
}

#[test]
fn log_ring_buffer() {
    use tracing_subscriber::prelude::*;
    let sub = tracing_subscriber::registry().with(super::log_layer());
    tracing::subscriber::with_default(sub, || {
        tracing::warn!(user = "x", "ring buffer test line");
    });
    let lines = super::logs::recent(Some(tracing::Level::WARN));
    assert!(lines
        .iter()
        .any(|l| l.message.contains("ring buffer test line") && l.message.contains("user=x")));
}

pub(super) async fn add_track(st: &AppState, id: Id, title: &str) {
    sqlx::query("INSERT OR IGNORE INTO artists(id, name, created_at) VALUES (1, 'Artist', 0)")
        .execute(&st.db)
        .await
        .unwrap();
    sqlx::query(
        "INSERT OR IGNORE INTO albums(id, artist_id, title, added_at) VALUES (1, 1, 'Album', 0)",
    )
    .execute(&st.db)
    .await
    .unwrap();
    sqlx::query("INSERT INTO tracks(id, path, mtime, size, title, artist_id, album_id, duration_ms, added_at, updated_at) \
                 VALUES (?, ?, 0, 0, ?, 1, 1, 180000, 0, 0)")
        .bind(id)
        .bind(format!("/m/{id}.mp3"))
        .bind(title)
        .execute(&st.db)
        .await
        .unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn group_sessions_page_lists_and_ends() {
    let (_d, st) = setup().await;
    let (admin, bob, bob_id) = users(&st).await;
    add_track(&st, 1, "Morning Tune").await;
    let (_, _, body) = call(&st, get("/admin/groups", Some(&admin))).await;
    assert!(body.contains("No group sessions running."), "{body}");
    let gs = st
        .hub
        .create_session(
            crate::ws::MemberIdent::user(bob_id, "bob"),
            mesic_core::GroupMode::ListenTogether,
            Default::default(),
            &[1],
        )
        .await
        .unwrap();
    let code = gs.code.clone();
    let (s, _, body) = call(&st, get("/admin/groups", Some(&admin))).await;
    assert_eq!(s, StatusCode::OK);
    for want in [
        code.as_str(),
        "Morning Tune — Artist",
        "Listen together",
        "1/5",
        "0 min",
        "End session",
    ] {
        assert!(body.contains(want), "missing {want}: {body}");
    }
    // Non-admins can neither see nor end it.
    let uri = format!("/admin/groups/{code}/end");
    assert_eq!(
        call(&st, get("/admin/groups", Some(&bob))).await.0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        call(&st, post_form(&uri, Some(&bob), "")).await.0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(crate::ws::list_sessions(&st.hub).len(), 1);
    // Cross-origin POST refused.
    let mut r = post_form(&uri, Some(&admin), "");
    r.headers_mut()
        .insert(header::ORIGIN, "http://evil.test".parse().unwrap());
    assert_eq!(call(&st, r).await.0, StatusCode::FORBIDDEN);
    // The admin ends it.
    let (s, h, _) = call(&st, post_form(&uri, Some(&admin), "")).await;
    assert!(s.is_redirection());
    let loc = h[header::LOCATION].to_str().unwrap().to_string();
    assert!(loc.contains("ended"), "{loc}");
    assert!(crate::ws::list_sessions(&st.hub).is_empty());
    let (_, _, body) = call(&st, get(&loc, Some(&admin))).await;
    assert!(body.contains(&format!("Session {code} ended.")), "{body}");
    // Ending again: error flash, no crash.
    let (_, h, _) = call(&st, post_form(&uri, Some(&admin), "")).await;
    assert!(h[header::LOCATION]
        .to_str()
        .unwrap()
        .contains("not%20running"));

    // Group settings on the settings page, max members capped at 5.
    let (_, _, body) = call(&st, get("/admin/settings", Some(&admin))).await;
    for f in [
        "guest_join_enabled",
        "group_max_members",
        "group_max_session_minutes",
    ] {
        assert!(body.contains(&format!("name=\"{f}\"")), "{f}");
    }
    let form = "download_checkin_days=30&group_max_session_minutes=60&guest_join_enabled=1&group_max_members=";
    let (_, h, _) = call(
        &st,
        post_form("/admin/settings", Some(&admin), &format!("{form}6")),
    )
    .await;
    assert!(h[header::LOCATION].to_str().unwrap().contains("msg=%21"));
    let (_, h, _) = call(
        &st,
        post_form("/admin/settings", Some(&admin), &format!("{form}3")),
    )
    .await;
    assert!(!h[header::LOCATION].to_str().unwrap().contains("msg=%21"));
    assert_eq!(crate::ws::max_members(&st.db).await, 3);
    assert!(crate::db::setting_bool(&st.db, "guest_join_enabled", false).await);
    let (_, _, body) = call(&st, get("/admin/groups", Some(&admin))).await;
    assert!(
        body.contains("3 people per session") && body.contains("60 minutes"),
        "{body}"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn analysis_page_controls_job_and_weights() {
    let (_d, st) = setup().await;
    let (admin, bob, _) = users(&st).await;
    let (s, _, body) = call(&st, get("/admin/analysis", Some(&admin))).await;
    assert_eq!(s, StatusCode::OK);
    assert!(
        body.contains("Audio analysis") && body.contains("name=\"sound\""),
        "{body}"
    );
    assert!(body.contains("name=\"autoplay_default\" value=\"1\" checked"));
    assert_eq!(
        call(&st, get("/admin/analysis", Some(&bob))).await.0,
        StatusCode::FORBIDDEN
    );

    let post = |uri: &str, form: &str| post_form(uri, Some(&admin), form);
    let (s, _, _) = call(&st, post("/admin/analysis/pause", "")).await;
    assert!(s.is_redirection());
    assert!(crate::recommend::status(&st).paused);
    let (_, _, body) = call(&st, get("/admin/analysis", Some(&admin))).await;
    assert!(body.contains("/admin/analysis/resume"));
    call(&st, post("/admin/analysis/resume", "")).await;
    assert!(!crate::recommend::status(&st).paused);
    call(&st, post("/admin/analysis/wake", "")).await;

    call(&st, post("/admin/analysis/workers", "workers=3")).await;
    assert_eq!(crate::recommend::status(&st).workers, 3);
    let (_, h, _) = call(&st, post("/admin/analysis/workers", "workers=99")).await;
    assert!(h[header::LOCATION].to_str().unwrap().contains("msg=%21"));
    assert_eq!(crate::recommend::status(&st).workers, 3);

    let form = "sound=0.8&artist=0.5&genre=0.4&year=0.1&album=0&colisten=0.3&like=0.2&plays=0.05&skip=1&unanalyzed=0.2&jitter=0.1";
    let (_, h, _) = call(&st, post("/admin/analysis/recommend", form)).await;
    assert!(!h[header::LOCATION].to_str().unwrap().contains("msg=%21"));
    let w = crate::recommend::weights(&st).await;
    assert_eq!((w.sound, w.artist, w.album, w.skip), (0.8, 0.5, 0.0, 1.0));
    assert!(
        !crate::recommend::autoplay_default(&st).await,
        "unchecked box = off"
    );
    let (_, _, body) = call(&st, get("/admin/analysis", Some(&admin))).await;
    assert!(body.contains("value=\"0.8\""), "{body}");
    // Out of range or missing: refused, nothing changes.
    for bad in [
        form.replace("sound=0.8", "sound=9"),
        form.replace("&jitter=0.1", ""),
    ] {
        let (_, h, _) = call(
            &st,
            post(
                "/admin/analysis/recommend",
                &format!("{bad}&autoplay_default=1"),
            ),
        )
        .await;
        assert!(
            h[header::LOCATION].to_str().unwrap().contains("msg=%21"),
            "{bad}"
        );
    }
    assert_eq!(crate::recommend::weights(&st).await.sound, 0.8);
    assert!(!crate::recommend::autoplay_default(&st).await);
    call(
        &st,
        post(
            "/admin/analysis/recommend",
            &format!("{form}&autoplay_default=1"),
        ),
    )
    .await;
    assert!(crate::recommend::autoplay_default(&st).await);
    call(&st, post("/admin/analysis/reset-weights", "")).await;
    assert_eq!(
        crate::recommend::weights(&st).await,
        crate::recommend::Weights::default()
    );
    assert_eq!(
        call(&st, post("/admin/analysis/nope", "")).await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn tag_override_survives_rescan_and_scan_time_persists() {
    let (_d, st) = setup().await;
    let path = st.config.music_dir.join("tone.wav");
    std::fs::write(&path, wav(8000)).unwrap();
    crate::scanner::run_scan(&st).await.unwrap();
    let id: Id = sqlx::query_scalar("SELECT id FROM tracks")
        .fetch_one(&st.db)
        .await
        .unwrap();
    // An admin edit that could not be written to the file (read-only MUSIC_DIR).
    sqlx::query("INSERT INTO tag_overrides(track_id, title, artist, album, track_no, year, genre, updated_at) \
                 VALUES (?, 'Fixed Title', 'Fixed Artist', 'Fixed Album', 4, 1999, NULL, 0)")
        .bind(id)
        .execute(&st.db)
        .await
        .unwrap();
    // The file changes on disk (different size), so the rescan re-reads its tags.
    std::fs::write(&path, wav(6000)).unwrap();
    crate::scanner::run_scan(&st).await.unwrap();
    assert_eq!(st.scan_status().updated, 1, "file was re-read");
    let row: (Id, String, String, String, Option<i64>, Option<i64>) = sqlx::query_as(
        "SELECT t.id, t.title, ar.name, al.title, t.track_no, t.year FROM tracks t JOIN artists ar ON ar.id = t.artist_id \
         JOIN albums al ON al.id = t.album_id",
    )
    .fetch_one(&st.db)
    .await
    .unwrap();
    assert_eq!(
        row,
        (
            id,
            "Fixed Title".into(),
            "Fixed Artist".into(),
            "Fixed Album".into(),
            Some(4),
            Some(1999)
        )
    );
    // Orphaned rows from the file's own tags are gone.
    let n: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM albums")
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(n, 1);

    // Last scan time: persisted and restored into a fresh state (restart).
    let finished = st.scan_status().last_finished.unwrap();
    let saved = crate::db::setting(&st.db, "last_scan_finished").await;
    assert_eq!(saved, Some(finished.to_string()));
    let st2 = AppState::new(st.db.clone(), st.config.clone());
    assert_eq!(st2.scan_status().last_finished, None);
    crate::scanner::restore_last_finished(&st2).await;
    assert_eq!(st2.scan_status().last_finished, Some(finished));
    let (admin, _, _) = users(&st2).await;
    let (_, _, body) = call(&st2, get("/admin", Some(&admin))).await;
    assert!(body.contains(&super::fmt_time(Some(finished))), "{body}");
}

/// Upload names with bidi/format characters are refused; folder names from tags are cut by
/// bytes on a char boundary; leftovers in upload-tmp are cleaned at startup.
#[test]
fn upload_name_hardening() {
    use super::library::{check_upload_name, dir_segment};
    assert!(check_upload_name("song\u{202E}f3pm.flac").is_err());
    assert!(check_upload_name("a\u{200B}b.mp3").is_err());
    assert!(check_upload_name("Café – Ünïcode.mp3").is_ok());
    let long = dir_segment(Some("\u{1F3B5}".repeat(80)), "x");
    assert!(long.len() <= 200 && long.chars().all(|c| c == '\u{1F3B5}'));
    assert_eq!(long.chars().count(), 50);
    assert_eq!(dir_segment(Some("A\u{202E}B".into()), "x"), "AB");

    let t = tempfile::tempdir().unwrap();
    let tmp = t.path().join("upload-tmp");
    std::fs::create_dir_all(&tmp).unwrap();
    std::fs::write(tmp.join("abc.flac"), b"partial").unwrap();
    super::clean_upload_tmp(t.path());
    assert_eq!(std::fs::read_dir(&tmp).unwrap().count(), 0);
}

/// Tag edits are written to a copy that replaces the file atomically (the original is never
/// truncated in place); the audio survives and no temp file is left behind.
#[test]
fn tag_write_replaces_file_atomically() {
    use std::os::unix::fs::MetadataExt;
    let ok = std::process::Command::new("ffmpeg")
        .arg("-version")
        .output()
        .is_ok_and(|o| o.status.success());
    if !ok {
        return;
    }
    let t = tempfile::tempdir().unwrap();
    let f = t.path().join("song.flac");
    let st = std::process::Command::new("ffmpeg")
        .args(["-loglevel", "error", "-f", "lavfi", "-i", "sine=d=1"])
        .arg(&f)
        .status()
        .unwrap();
    assert!(st.success());
    let before = std::fs::metadata(&f).unwrap().ino();
    let tags = super::library::Tags {
        title: "New title".into(),
        artist: "A".into(),
        album: "B".into(),
        track_no: Some(1),
        year: None,
        genre: None,
    };
    super::library::write_file_tags(&f, &tags, None).unwrap();
    assert_ne!(
        std::fs::metadata(&f).unwrap().ino(),
        before,
        "replaced, not rewritten in place"
    );
    assert_eq!(
        std::fs::read_dir(t.path()).unwrap().count(),
        1,
        "no temp file left"
    );
    let probe = std::process::Command::new("ffprobe")
        .args([
            "-v",
            "error",
            "-show_entries",
            "format=duration:format_tags=title",
            "-of",
            "csv=p=0",
        ])
        .arg(&f)
        .output()
        .unwrap();
    let out = String::from_utf8_lossy(&probe.stdout);
    assert!(out.contains("New title") && out.contains("1.0"), "{out}");
    // A file lofty can't read is left untouched.
    let bad = t.path().join("bad.flac");
    std::fs::write(&bad, b"not flac").unwrap();
    assert!(super::library::write_file_tags(&bad, &tags, None).is_err());
    assert_eq!(std::fs::read(&bad).unwrap(), b"not flac");
}

/// Failed analyses: transient errors are classified for automatic retries, and the admin's
/// "Retry failed" button clears every failure so the job tries again.
#[tokio::test(flavor = "multi_thread")]
async fn analysis_retry_failed_button() {
    let (_d, st) = setup().await;
    let (admin, _, _) = users(&st).await;
    for (id, title) in [(1, "a"), (2, "b")] {
        add_track(&st, id, title).await;
    }
    for (id, err) in [
        (1, "spawn: Resource temporarily unavailable"),
        (2, "unsupported codec"),
    ] {
        sqlx::query("INSERT INTO analysis(track_id, vector, error, analyzed_at, transient) VALUES (?, NULL, ?, 0, ?)")
            .bind(id)
            .bind(err)
            .bind(crate::recommend::is_transient(err))
            .execute(&st.db)
            .await
            .unwrap();
    }
    assert!(crate::recommend::is_transient("analysis timed out"));
    assert!(crate::recommend::is_transient(
        "x; ffmpeg: spawn: No such file or directory (os error 2)"
    ));
    assert!(!crate::recommend::is_transient("file not found"));
    let (_, _, body) = call(&st, get("/admin/analysis", Some(&admin))).await;
    assert!(body.contains("/admin/analysis/retry"), "{body}");
    let (s, _, _) = call(&st, post_form("/admin/analysis/retry", Some(&admin), "")).await;
    assert!(s.is_redirection());
    let left: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM analysis")
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(left, 0);
}

/// Library search is case-insensitive for non-ASCII letters too (SQLite's lower() is ASCII-only),
/// and an out-of-range page shows the last page instead of an empty table.
#[tokio::test(flavor = "multi_thread")]
async fn library_search_folds_unicode_case_and_pages_clamp() {
    let (_d, st) = setup().await;
    let (admin, _, _) = users(&st).await;
    sqlx::query("INSERT INTO artists(id, name, created_at) VALUES (7, 'ÉMILE ÖSTRÖM', 0)")
        .execute(&st.db)
        .await
        .unwrap();
    sqlx::query(
        "INSERT INTO albums(id, artist_id, title, added_at) VALUES (7, 7, 'Ça Ira Été', 0)",
    )
    .execute(&st.db)
    .await
    .unwrap();
    sqlx::query("INSERT INTO tracks(id, path, mtime, size, title, artist_id, album_id, duration_ms, added_at, updated_at) \
                 VALUES (70, '/m/70.mp3', 0, 0, 'Über Straße', 7, 7, 1000, 0, 0)")
        .execute(&st.db)
        .await
        .unwrap();
    for (q, want) in [
        ("émile", "ÉMILE ÖSTRÖM"),
        ("öström", "ÉMILE ÖSTRÖM"),
        ("ça ira", "Ça Ira Été"),
        ("ÇA IRA ÉTÉ", "Ça Ira Été"),
        ("über", "Über Straße"),
    ] {
        let (_, _, page) = call(
            &st,
            get(&format!("/admin/library?q={}", super::enc(q)), Some(&admin)),
        )
        .await;
        assert!(
            page.contains(want) && !page.contains("No results"),
            "{q}: {page}"
        );
    }
    // ASCII and short terms still work through lower().
    let (_, _, page) = call(&st, get("/admin/library?q=ra", Some(&admin))).await;
    assert!(page.contains("Über Straße"));
    let (_, _, page) = call(&st, get("/admin/library?view=tracks&page=5", Some(&admin))).await;
    assert!(
        page.contains("Über Straße") && page.contains("1–1 of 1"),
        "{page}"
    );
}
