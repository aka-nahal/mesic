//! Setup wizard / onboarding tests.
use super::tests::{add_track, call, fresh, get, post_form, session, setup, users, wav, ORIGIN};
use crate::auth::KEY_GENERATED_PASSWORD;
use crate::config::Config;
use crate::db::setting;
use crate::state::AppState;
use axum::body::Body;
use axum::http::{header, HeaderMap, Request, StatusCode};
use mesic_core::Role;
use tower::ServiceExt;

fn location(h: &HeaderMap) -> &str {
    h[header::LOCATION].to_str().unwrap()
}

/// Status and headers only (for endless responses such as SSE).
async fn head_of(st: &AppState, req: Request<Body>) -> (StatusCode, HeaderMap) {
    let res = crate::app(st.clone()).oneshot(req).await.unwrap();
    (res.status(), res.headers().clone())
}

async fn done(st: &AppState) -> bool {
    super::setup::done(st).await
}

#[tokio::test(flavor = "multi_thread")]
async fn fresh_install_sends_admin_to_setup() {
    let (_d, st) = fresh().await;
    assert_eq!(setting(&st.db, "onboarding_done").await, None);
    crate::auth::create_user(&st, "root", "secret1", Role::Admin)
        .await
        .unwrap();
    // Login lands on the wizard.
    let (s, h, _) = call(
        &st,
        post_form("/admin/login", None, "username=root&password=secret1"),
    )
    .await;
    assert!(s.is_redirection(), "{s}");
    assert_eq!(location(&h), "/admin/setup");
    let cookie = h[header::SET_COOKIE].to_str().unwrap();
    let cookie = cookie.split(';').next().unwrap().to_string();
    // Full-page GETs go there too, until it is finished or skipped.
    for page in [
        "/admin",
        "/admin/users",
        "/admin/library",
        "/admin/settings",
    ] {
        let (s, h, _) = call(&st, get(page, Some(&cookie))).await;
        assert_eq!(s, StatusCode::SEE_OTHER, "{page}");
        assert_eq!(location(&h), "/admin/setup", "{page}");
    }
    let (s, _, body) = call(&st, get("/admin/setup", Some(&cookie))).await;
    assert_eq!(s, StatusCode::OK);
    assert!(body.contains("Step 1 of 4"), "{body}");
    assert!(body.contains("Skip setup"));
    // Out-of-range steps are clamped.
    let (_, _, body) = call(&st, get("/admin/setup?step=9", Some(&cookie))).await;
    assert!(body.contains("Step 4 of 4"));
    assert!(body.contains("Metadata lookup"));
    // Logged-out visitors still go to the login page, not the wizard.
    let (_, h, _) = call(&st, get("/admin", None)).await;
    assert_eq!(location(&h), "/admin/login");
}

#[tokio::test(flavor = "multi_thread")]
async fn htmx_sse_assets_api_and_posts_are_not_redirected() {
    let (_d, st) = fresh().await;
    let (admin, _, _) = users(&st).await;
    // HTMX fragment requests.
    let mut r = get("/admin/library?q=x", Some(&admin));
    r.headers_mut()
        .insert("hx-request", "true".parse().unwrap());
    assert_eq!(call(&st, r).await.0, StatusCode::OK);
    let mut r = get("/admin/logs/lines", Some(&admin));
    r.headers_mut()
        .insert("hx-request", "true".parse().unwrap());
    assert_eq!(call(&st, r).await.0, StatusCode::OK);
    // SSE.
    let mut r = get("/admin/scan/events", Some(&admin));
    r.headers_mut()
        .insert(header::ACCEPT, "text/event-stream".parse().unwrap());
    let (s, h) = head_of(&st, r).await;
    assert_eq!(s, StatusCode::OK);
    assert!(h[header::CONTENT_TYPE]
        .to_str()
        .unwrap()
        .starts_with("text/event-stream"));
    // Assets, login page, APIs.
    let (s, _, _) = call(&st, get("/admin/assets/admin.css", Some(&admin))).await;
    assert_eq!(s, StatusCode::OK);
    let (s, _, _) = call(&st, get("/admin/login", Some(&admin))).await;
    assert_eq!(s, StatusCode::OK);
    let (s, _, _) = call(&st, get("/api/v1/me", Some(&admin))).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    let (s, h, _) = call(&st, get("/rest/ping.view", Some(&admin))).await;
    assert!(!s.is_redirection(), "{s}");
    assert!(!h.contains_key(header::LOCATION));
    // POSTs keep working (and land where they always did).
    let (s, h, _) = call(
        &st,
        post_form(
            "/admin/users",
            Some(&admin),
            "username=carol&password=secret3&role=user",
        ),
    )
    .await;
    assert!(s.is_redirection());
    assert!(location(&h).starts_with("/admin/users?msg="));
    // Logout is a POST too.
    let (_, h, _) = call(&st, post_form("/admin/logout", Some(&admin), "")).await;
    assert_eq!(location(&h), "/admin/login");
}

#[tokio::test(flavor = "multi_thread")]
async fn skip_and_finish_stop_the_redirect() {
    for (action, msg) in [("skip", "Setup skipped"), ("finish", "Setup finished")] {
        let (_d, st) = fresh().await;
        let (admin, _, _) = users(&st).await;
        assert_eq!(
            call(&st, get("/admin", Some(&admin))).await.0,
            StatusCode::SEE_OTHER
        );
        let (s, h, _) = call(
            &st,
            post_form(&format!("/admin/setup/{action}"), Some(&admin), ""),
        )
        .await;
        assert!(s.is_redirection(), "{action}");
        let loc = location(&h).to_string();
        assert!(loc.starts_with("/admin?msg="), "{loc}");
        assert!(done(&st).await);
        let (s, _, body) = call(&st, get(&loc, Some(&admin))).await;
        assert_eq!(s, StatusCode::OK, "{action}");
        assert!(body.contains(msg), "{body}");
        // The wizard stays reachable ("Run setup again" in Settings).
        let (_, _, body) = call(&st, get("/admin/settings", Some(&admin))).await;
        assert!(body.contains("href=\"/admin/setup\""));
        assert_eq!(
            call(&st, get("/admin/setup?step=2", Some(&admin))).await.0,
            StatusCode::OK
        );
        // Login goes to the dashboard now.
        let (_, h, _) = call(
            &st,
            post_form("/admin/login", None, "username=root&password=secret1"),
        )
        .await;
        assert_eq!(location(&h), "/admin");
    }
}

/// Upgrading an install that has users marks onboarding done (migration 0700); a fresh
/// database leaves it unset.
#[tokio::test(flavor = "multi_thread")]
async fn existing_install_is_not_redirected_after_upgrade() {
    let (d, st) = fresh().await;
    let (admin, _, _) = users(&st).await;
    // Pretend 0700 had not run yet on this database, then upgrade it.
    sqlx::query("DELETE FROM _sqlx_migrations WHERE version = 700")
        .execute(&st.db)
        .await
        .unwrap();
    let path = st.config.data_dir.join("t.db");
    let db = crate::db::open(&path).await.unwrap();
    let st = AppState::new(db, Config::for_test(d.path()));
    assert_eq!(
        setting(&st.db, "onboarding_done").await.as_deref(),
        Some("true")
    );
    let (s, _, body) = call(&st, get("/admin", Some(&admin))).await;
    assert_eq!(s, StatusCode::OK);
    assert!(body.contains("Dashboard"));
    // Re-running the migrations on a fresh, empty database leaves it unset.
    let (_d2, st2) = fresh().await;
    assert_eq!(setting(&st2.db, "onboarding_done").await, None);
}

#[tokio::test(flavor = "multi_thread")]
async fn non_admin_cannot_use_setup() {
    let (_d, st) = fresh().await;
    let (_, bob, _) = users(&st).await;
    assert_eq!(
        call(&st, get("/admin/setup", Some(&bob))).await.0,
        StatusCode::FORBIDDEN
    );
    for path in ["skip", "finish", "scan", "app-password", "checklist/hide"] {
        let (s, _, _) = call(
            &st,
            post_form(&format!("/admin/setup/{path}"), Some(&bob), ""),
        )
        .await;
        assert_eq!(s, StatusCode::FORBIDDEN, "{path}");
    }
    assert!(!done(&st).await);
    let (_, h, _) = call(&st, get("/admin/setup", None)).await;
    assert_eq!(location(&h), "/admin/login");
}

#[tokio::test(flavor = "multi_thread")]
async fn generated_password_flag_and_password_step() {
    // ADMIN_PASSWORD configured: no flag.
    let (d, st) = fresh().await;
    let mut cfg = Config::for_test(d.path());
    cfg.admin_password = Some("configured1".into());
    let st_env = AppState::new(st.db.clone(), cfg);
    crate::auth::bootstrap_admin(&st_env).await.unwrap();
    assert_eq!(setting(&st.db, KEY_GENERATED_PASSWORD).await, None);
    // Runs only on an empty users table: a second start changes nothing.
    crate::auth::bootstrap_admin(&st_env).await.unwrap();
    let n: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM users")
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(n, 1);

    // No ADMIN_PASSWORD: generated, flagged with the admin's id.
    let (_d, st) = fresh().await;
    crate::auth::bootstrap_admin(&st).await.unwrap();
    let id: i64 = sqlx::query_scalar("SELECT id FROM users WHERE username = 'admin'")
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(
        setting(&st.db, KEY_GENERATED_PASSWORD).await,
        Some(id.to_string())
    );
    let cookie = session(&st, id).await;
    let (_, _, body) = call(&st, get("/admin/setup", Some(&cookie))).await;
    assert!(body.contains("Change your password now"), "{body}");
    let (_, _, body) = call(&st, get("/admin/setup", Some(&cookie))).await;
    assert!(body.contains("Step 1 of 4"));
    // Mismatch and too short are refused; the flag stays.
    let (_, h, _) = call(
        &st,
        post_form(
            "/admin/setup/password",
            Some(&cookie),
            "password=newpass1&confirm=newpass2",
        ),
    )
    .await;
    assert!(location(&h).starts_with("/admin/setup?step=1&msg="));
    let (_, h, _) = call(
        &st,
        post_form(
            "/admin/setup/password",
            Some(&cookie),
            "password=ab&confirm=ab",
        ),
    )
    .await;
    assert!(location(&h).starts_with("/admin/setup?step=1&msg="));
    assert!(setting(&st.db, KEY_GENERATED_PASSWORD).await.is_some());
    // A real change clears it and signs this browser back in.
    let (s, h, _) = call(
        &st,
        post_form(
            "/admin/setup/password",
            Some(&cookie),
            "password=newpass1&confirm=newpass1",
        ),
    )
    .await;
    assert!(s.is_redirection());
    let loc = location(&h).to_string();
    assert!(loc.starts_with("/admin/setup?step=2&msg="), "{loc}");
    assert_eq!(setting(&st.db, KEY_GENERATED_PASSWORD).await, None);
    let fresh_cookie = h[header::SET_COOKIE].to_str().unwrap();
    let fresh_cookie = fresh_cookie.split(';').next().unwrap().to_string();
    assert_eq!(
        call(&st, get("/admin/setup", Some(&cookie))).await.0,
        StatusCode::SEE_OTHER,
        "old session ended"
    );
    let (s, _, body) = call(&st, get(&loc, Some(&fresh_cookie))).await;
    assert_eq!(s, StatusCode::OK);
    assert!(body.contains("Password changed"), "{body}");
    assert!(!body.contains("Change your password now"));
    let ok = crate::auth::check_login(&st, "t", "admin", "newpass1").await;
    assert!(ok.is_ok());

    // The users page (or any other path through set_password) clears it too.
    let (_d, st) = fresh().await;
    crate::auth::bootstrap_admin(&st).await.unwrap();
    let other = crate::auth::create_user(&st, "root", "secret1", Role::Admin)
        .await
        .unwrap();
    let root = session(&st, other).await;
    crate::db::set_setting(&st.db, "onboarding_done", "true")
        .await
        .unwrap();
    // Another user's password change leaves the flag alone.
    call(
        &st,
        post_form(
            &format!("/admin/users/{other}/password"),
            Some(&root),
            "password=whatever1",
        ),
    )
    .await;
    assert!(setting(&st.db, KEY_GENERATED_PASSWORD).await.is_some());
    let root = session(&st, other).await;
    let first = setting(&st.db, KEY_GENERATED_PASSWORD).await.unwrap();
    call(
        &st,
        post_form(
            &format!("/admin/users/{first}/password"),
            Some(&root),
            "password=changed1",
        ),
    )
    .await;
    assert_eq!(setting(&st.db, KEY_GENERATED_PASSWORD).await, None);
}

#[tokio::test(flavor = "multi_thread")]
async fn library_and_apps_steps() {
    let (_d, st) = fresh().await;
    let (admin, _, _) = users(&st).await;
    // Empty music folder: the Docker volume fix is shown.
    let (_, _, body) = call(&st, get("/admin/setup?step=2", Some(&admin))).await;
    assert!(body.contains("The music folder is"), "{body}");
    assert!(body.contains("MUSIC_HOST_DIR:-./music}:/music"));
    assert!(body.contains("sse-connect=\"/admin/scan/events\""));
    // Files present: counted, no fix shown.
    let m = &st.config.music_dir;
    std::fs::create_dir_all(m.join("A")).unwrap();
    std::fs::write(m.join("A/one.wav"), wav(8000)).unwrap();
    std::fs::write(m.join("A/cover.jpg"), b"x").unwrap();
    std::fs::write(m.join("two.FLAC"), b"x").unwrap();
    let (_, _, body) = call(&st, get("/admin/setup?step=2", Some(&admin))).await;
    assert!(!body.contains("The music folder is"));
    assert!(body.contains("<b>2</b>"), "{body}");
    // Scan now starts a scan and comes back to the step.
    let (_, h, _) = call(&st, post_form("/admin/setup/scan", Some(&admin), "")).await;
    assert!(location(&h).starts_with("/admin/setup?step=2&msg="));
    for _ in 0..100 {
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        if st.scan_status().last_finished.is_some() {
            break;
        }
    }
    let tracks: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM tracks")
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert!(tracks >= 1);

    // Server URL: proxy headers, else Host.
    let mut r = get("/admin/setup?step=3", Some(&admin));
    r.headers_mut()
        .insert("x-forwarded-proto", "https".parse().unwrap());
    r.headers_mut()
        .insert("x-forwarded-host", "music.example.com".parse().unwrap());
    let (_, _, body) = call(&st, r).await;
    assert!(
        body.contains("value=\"https://music.example.com\""),
        "{body}"
    );
    let (_, _, body) = call(&st, get("/admin/setup?step=3", Some(&admin))).await;
    assert!(body.contains("value=\"http://mesic.test\""));
    assert!(body.contains("https://github.com/aka-nahal/mesic/releases/latest"));
    // App password: generated, shown once (after a redirect, never in the URL), stored.
    let (s, h, _) = call(
        &st,
        post_form("/admin/setup/app-password", Some(&admin), ""),
    )
    .await;
    assert!(s.is_redirection());
    let loc = h[header::LOCATION].to_str().unwrap().to_string();
    assert!(loc.starts_with("/admin/setup?step=3&msg="), "{loc}");
    let (s, _, body) = call(&st, get(&loc, Some(&admin))).await;
    assert_eq!(s, StatusCode::OK);
    assert!(body.contains("it is not shown again"), "{body}");
    assert!(body.contains("Step 3 of 4"));
    let set: bool = sqlx::query_scalar(
        "SELECT subsonic_password IS NOT NULL FROM users WHERE username = 'root'",
    )
    .fetch_one(&st.db)
    .await
    .unwrap();
    assert!(set);
    let (_, _, body) = call(&st, get("/admin/setup?step=3", Some(&admin))).await;
    assert!(!body.contains("it is not shown again"));
    assert!(body.contains("Generate a new app password"));
}

#[tokio::test(flavor = "multi_thread")]
async fn public_url_is_the_server_url() {
    let (d, st) = fresh().await;
    let mut cfg = Config::for_test(d.path());
    cfg.public_url = "https://tunes.example.org".into();
    let st = AppState::new(st.db.clone(), cfg);
    let (admin, _, _) = users(&st).await;
    let (_, _, body) = call(&st, get("/admin/setup?step=3", Some(&admin))).await;
    assert!(body.contains("value=\"https://tunes.example.org\""));
    assert!(!body.contains("Detected from this browser"));
}

#[tokio::test(flavor = "multi_thread")]
async fn dashboard_checklist_detects_state_and_hides() {
    let (_d, st) = setup().await;
    let admin_id = crate::auth::create_user(&st, "root", "secret1", Role::Admin)
        .await
        .unwrap();
    let admin = session(&st, admin_id).await;
    let (_, _, body) = call(&st, get("/admin", Some(&admin))).await;
    assert!(body.contains("Getting started"), "{body}");
    assert!(body.contains("<a href=\"/admin/scan\">Add music"));
    assert!(body.contains("<a href=\"/admin/users\">Create an account"));
    // Real state flips items to done.
    add_track(&st, 1, "Song").await;
    crate::auth::create_user(&st, "bob", "secret2", Role::User)
        .await
        .unwrap();
    let (_, _, body) = call(&st, get("/admin", Some(&admin))).await;
    assert!(!body.contains("<a href=\"/admin/scan\">Add music"));
    assert!(body.contains("<span>Add music"));
    assert!(body.contains("<span>Create an account"));
    // Hide is a POST with the usual origin check.
    let mut r = post_form("/admin/setup/checklist/hide", Some(&admin), "");
    r.headers_mut()
        .insert(header::ORIGIN, "https://evil.example".parse().unwrap());
    assert_eq!(call(&st, r).await.0, StatusCode::FORBIDDEN);
    let (s, h, _) = call(
        &st,
        post_form("/admin/setup/checklist/hide", Some(&admin), ""),
    )
    .await;
    assert!(s.is_redirection());
    assert!(location(&h).starts_with("/admin?msg="));
    let (_, _, body) = call(&st, get("/admin", Some(&admin))).await;
    assert!(!body.contains("Getting started"));

    // All done: hidden without asking.
    let (d, st) = setup().await;
    let mut cfg = Config::for_test(d.path());
    cfg.public_url = "https://tunes.example.org".into();
    let st = AppState::new(st.db.clone(), cfg);
    let (admin, _, _) = users(&st).await;
    add_track(&st, 1, "Song").await;
    let (_, _, body) = call(&st, get("/admin", Some(&admin))).await;
    assert!(body.contains("Getting started"));
    sqlx::query("INSERT INTO devices(id, user_id, name, download_key, created_at) VALUES ('d1', 2, 'Phone', 'k', 0)")
        .execute(&st.db)
        .await
        .unwrap();
    let (_, _, body) = call(&st, get("/admin", Some(&admin))).await;
    assert!(!body.contains("Getting started"), "{body}");
}

#[tokio::test(flavor = "multi_thread")]
async fn setup_posts_refuse_foreign_origin() {
    let (_d, st) = fresh().await;
    let (admin, _, _) = users(&st).await;
    for (path, form) in [
        ("skip", ""),
        ("finish", ""),
        ("scan", ""),
        ("app-password", ""),
        ("checklist/hide", ""),
        ("password", "password=evilpass&confirm=evilpass"),
    ] {
        for origin in [Some("https://evil.example"), Some("null"), None] {
            let mut r = post_form(&format!("/admin/setup/{path}"), Some(&admin), form);
            match origin {
                Some(o) => {
                    r.headers_mut().insert(header::ORIGIN, o.parse().unwrap());
                }
                None => {
                    r.headers_mut().remove(header::ORIGIN);
                }
            }
            assert_eq!(call(&st, r).await.0, StatusCode::FORBIDDEN, "{path}");
        }
    }
    assert!(!done(&st).await);
    assert_eq!(
        setting(&st.db, super::setup::KEY_CHECKLIST_HIDDEN).await,
        None
    );
    assert!(crate::auth::check_login(&st, "t", "root", "secret1")
        .await
        .is_ok());
    // Same origin works.
    let mut r = post_form("/admin/setup/skip", Some(&admin), "");
    r.headers_mut()
        .insert(header::ORIGIN, ORIGIN.parse().unwrap());
    assert!(call(&st, r).await.0.is_redirection());
    assert!(done(&st).await);
}

/// The last step links into the panel: reaching it ends onboarding, so those links open.
#[tokio::test(flavor = "multi_thread")]
async fn last_step_ends_onboarding() {
    let (_d, st) = fresh().await;
    let (admin, bob, _) = users(&st).await;
    for step in 1..4 {
        call(&st, get(&format!("/admin/setup?step={step}"), Some(&admin))).await;
        assert!(!done(&st).await, "step {step}");
    }
    call(&st, get("/admin/setup?step=4", None)).await;
    call(&st, get("/admin/setup?step=4", Some(&bob))).await;
    assert!(!done(&st).await, "only an admin can finish setup");
    let (s, _, body) = call(&st, get("/admin/setup?step=4", Some(&admin))).await;
    assert_eq!(s, StatusCode::OK);
    assert!(body.contains("href=\"/admin/files\""));
    let (s, _, _) = call(&st, get("/admin/files", Some(&admin))).await;
    assert_eq!(s, StatusCode::OK);
}
