//! Settings tabs, transcode cache page and the log viewer.
use super::tests::{add_track, call, get, post_form, setup, users};
use axum::body::Body;
use axum::http::{header, Request, StatusCode};

fn location(h: &axum::http::HeaderMap) -> &str {
    h[header::LOCATION].to_str().unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn settings_tabs_round_trip() {
    let (_d, st) = setup().await;
    let (admin, _, _) = users(&st).await;
    // Every tab renders; unknown tabs fall back to general.
    for (tab, shown) in [
        (
            "general",
            r#"id="general" class="set-panel" data-tab-panel="general" aria-labelledby="general-h">"#,
        ),
        (
            "streaming",
            r#"data-tab-panel="streaming" aria-labelledby="streaming-h">"#,
        ),
        (
            "updates",
            r#"data-tab-panel="updates" aria-labelledby="updates-h">"#,
        ),
        (
            "bogus",
            r#"data-tab-panel="general" aria-labelledby="general-h">"#,
        ),
    ] {
        let (s, _, body) = call(
            &st,
            get(&format!("/admin/settings?tab={tab}"), Some(&admin)),
        )
        .await;
        assert_eq!(s, StatusCode::OK);
        assert!(body.contains(shown), "{tab}: {body}");
    }
    // The quality tiers are listed with their bitrates.
    let (_, _, body) = call(&st, get("/admin/settings?tab=streaming", Some(&admin))).await;
    for t in [
        "96",
        "160",
        "256",
        "name=\"tier_low\"",
        "name=\"allow_original\"",
    ] {
        assert!(body.contains(t), "{t}");
    }
    // Saving comes back to the tab it was saved from; errors go to the general tab.
    let form = "download_checkin_days=30&group_max_session_minutes=60&tab=streaming&tier_low=1";
    let (_, h, _) = call(&st, post_form("/admin/settings", Some(&admin), form)).await;
    assert!(
        location(&h).starts_with("/admin/settings?tab=streaming&msg="),
        "{}",
        location(&h)
    );
    let form = "download_checkin_days=0&group_max_session_minutes=60&tab=streaming";
    let (_, h, _) = call(&st, post_form("/admin/settings", Some(&admin), form)).await;
    assert!(
        location(&h).starts_with("/admin/settings?tab=general&msg=%21"),
        "{}",
        location(&h)
    );
    let (_, h, _) = call(
        &st,
        post_form(
            "/admin/settings/integrations",
            Some(&admin),
            "update_webhook_url=",
        ),
    )
    .await;
    assert!(location(&h).starts_with("/admin/settings?tab=integrations&msg="));
    let (_, _, page) = call(&st, get(location(&h), Some(&admin))).await;
    assert!(page.contains("Integrations saved.") && page.contains(r#"id="integrations""#));
}

#[tokio::test(flavor = "multi_thread")]
async fn transcodes_page_and_retry() {
    let (_d, st) = setup().await;
    let (admin, _, _) = users(&st).await;
    // Empty library: a helpful empty state.
    let (_, _, body) = call(&st, get("/admin/transcodes", Some(&admin))).await;
    assert!(body.contains("No music to transcode yet"), "{body}");
    add_track(&st, 1, "Song One").await;
    sqlx::query(
        "INSERT INTO transcodes(track_id, tier, size, built_at) VALUES (1, 'normal', 2048, ?)",
    )
    .bind(crate::db::now())
    .execute(&st.db)
    .await
    .unwrap();
    let (_, _, body) = call(&st, get("/admin/transcodes", Some(&admin))).await;
    assert!(
        body.contains("Recently built") && body.contains("Song One"),
        "{body}"
    );
    assert!(body.contains(r#"hx-trigger="every 3s, mesic:visible from:body""#));
    assert!(body.contains("/admin/transcodes/retry"));
    let (s, h, _) = call(&st, post_form("/admin/transcodes/retry", Some(&admin), "")).await;
    assert!(s.is_redirection());
    let (_, _, page) = call(&st, get(location(&h), Some(&admin))).await;
    assert!(
        page.contains("Failed builds will be tried again."),
        "{page}"
    );
}

#[test]
fn eta_and_highlight() {
    use super::system::{eta, highlight};
    assert_eq!(eta(0, 5, 600), None);
    assert_eq!(eta(10, 0, 600), None);
    assert_eq!(eta(10, 10, 600).as_deref(), Some("about 10 min"));
    assert_eq!(eta(600, 10, 600).as_deref(), Some("about 10 h"));
    assert_eq!(
        highlight("Scan done: SCAN", "scan"),
        vec![
            ("Scan".to_string(), true),
            (" done: ".to_string(), false),
            ("SCAN".to_string(), true)
        ]
    );
    assert_eq!(
        highlight("äbc", "B"),
        vec![("ä".into(), false), ("b".into(), true), ("c".into(), false)]
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn log_viewer_filters_and_download() {
    use tracing_subscriber::prelude::*;
    let (_d, st) = setup().await;
    let (admin, bob, _) = users(&st).await;
    let sub = tracing_subscriber::registry().with(super::log_layer());
    tracing::subscriber::with_default(sub, || {
        tracing::warn!("viewer needle <b>warn</b> line");
        tracing::info!("viewer haystack info line");
    });
    let (_, _, body) = call(&st, get("/admin/logs/lines?q=NEEDLE", Some(&admin))).await;
    assert!(body.contains("viewer <mark>needle</mark>"), "{body}");
    assert!(
        body.contains("&#60;b&#62;warn") && !body.contains("<b>warn"),
        "escaped: {body}"
    );
    assert!(!body.contains("haystack"));
    assert!(body.contains(r#"id="log-shown" hx-swap-oob="true""#));
    let (_, _, body) = call(
        &st,
        get("/admin/logs/lines?level=warn&q=viewer", Some(&admin)),
    )
    .await;
    assert!(body.contains("needle") && !body.contains("haystack"));
    // The page keeps the filters and has no out-of-band fragments of its own.
    let (_, _, page) = call(&st, get("/admin/logs?level=warn&q=needle", Some(&admin))).await;
    assert!(page.contains(r#"value="warn" checked"#) && page.contains(r#"value="needle""#));
    assert!(!page.contains("hx-swap-oob"));
    // Download: the whole buffer as a text file, admins only.
    let (s, h, text) = call(&st, get("/admin/logs/download", Some(&admin))).await;
    assert_eq!(s, StatusCode::OK);
    assert!(h[header::CONTENT_DISPOSITION]
        .to_str()
        .unwrap()
        .starts_with("attachment"));
    assert!(text.contains("viewer haystack info line") && text.contains("WARN"));
    let (s, _, _) = call(&st, get("/admin/logs/download", Some(&bob))).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
}

/// The generated first-start password is printed to the console but never reaches the in-memory
/// log ring, so neither the logs page nor the download can show it.
#[tokio::test(flavor = "current_thread")]
async fn generated_admin_password_stays_out_of_the_log_viewer() {
    use std::sync::{Arc, Mutex};
    use tracing_subscriber::prelude::*;
    #[derive(Clone)]
    struct Buf(Arc<Mutex<Vec<u8>>>);
    impl std::io::Write for Buf {
        fn write(&mut self, b: &[u8]) -> std::io::Result<usize> {
            self.0.lock().unwrap().extend_from_slice(b);
            Ok(b.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }
    let (_d, st) = super::tests::fresh().await;
    assert!(st.config.admin_password.is_none());
    let console = Buf(Arc::new(Mutex::new(Vec::new())));
    let w = console.clone();
    let sub = tracing_subscriber::registry()
        .with(
            tracing_subscriber::fmt::layer()
                .with_ansi(false)
                .with_writer(move || w.clone()),
        )
        .with(super::log_layer());
    {
        let _g = tracing::subscriber::set_default(sub);
        crate::auth::bootstrap_admin(&st).await.unwrap();
    }
    let out = String::from_utf8(console.0.lock().unwrap().clone()).unwrap();
    let pw = out
        .split("with password: ")
        .nth(1)
        .and_then(|r| r.split_whitespace().next())
        .expect("password printed on the console")
        .to_string();
    assert!(pw.len() >= 12, "{out}");
    let ring = super::logs::recent(None);
    assert!(ring.iter().all(|l| !l.message.contains(&pw)));
    assert!(ring.iter().any(
        |l| l.target == super::logs::CONSOLE_ONLY && l.message.contains("console output only")
    ));
    let id: mesic_core::Id = sqlx::query_scalar("SELECT id FROM users WHERE role = 'admin'")
        .fetch_one(&st.db)
        .await
        .unwrap();
    let admin = super::tests::session(&st, id).await;
    crate::db::set_setting(&st.db, "onboarding_done", "true")
        .await
        .unwrap();
    let (s, _, text) = call(&st, get("/admin/logs/download", Some(&admin))).await;
    assert_eq!(s, StatusCode::OK);
    assert!(
        !text.contains(&pw) && text.contains("console output only"),
        "{text}"
    );
    let (_, _, page) = call(&st, get("/admin/logs?q=password", Some(&admin))).await;
    assert!(!page.contains(&pw));
}

/// Page loads get a readable page for errors; htmx and script requests keep the plain response.
#[tokio::test(flavor = "multi_thread")]
async fn errors_have_a_page() {
    let (_d, st) = setup().await;
    let (admin, bob, _) = users(&st).await;
    let html = |mut r: Request<Body>| {
        r.headers_mut()
            .insert(header::ACCEPT, "text/html,*/*;q=0.8".parse().unwrap());
        r
    };
    for (path, code, title) in [
        ("/admin/library/track/999", 404, "Not found"),
        ("/admin/library/album/999", 404, "Not found"),
        ("/admin/users/999", 404, "Not found"),
        ("/admin/nope", 404, "Not found"),
        ("/admin/library/album/abc", 400, "That didn't work"),
    ] {
        let (s, h, body) = call(&st, html(get(path, Some(&admin)))).await;
        assert_eq!(s.as_u16(), code, "{path}");
        assert!(
            body.contains(&title.replace('\'', "&#39;")),
            "{path}: {body}"
        );
        assert!(body.contains("href=\"/admin\""), "{path}");
        assert!(h.contains_key(header::CONTENT_SECURITY_POLICY));
        assert_eq!(h[header::CONTENT_TYPE], "text/html; charset=utf-8");
    }
    // htmx and scripts: unchanged.
    let mut r = html(get("/admin/users/999", Some(&admin)));
    r.headers_mut()
        .insert("hx-request", "true".parse().unwrap());
    let (s, _, body) = call(&st, r).await;
    assert_eq!((s, body.as_str()), (StatusCode::NOT_FOUND, ""));
    let (s, _, body) = call(&st, get("/admin/users/999", Some(&admin))).await;
    assert_eq!((s, body.as_str()), (StatusCode::NOT_FOUND, ""));
    // A cross-origin post is still refused, and says why.
    let mut r = html(post_form("/admin/scan", Some(&admin), ""));
    r.headers_mut()
        .insert(header::ORIGIN, "https://evil.example".parse().unwrap());
    let (s, _, body) = call(&st, r).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    assert!(body.contains("PUBLIC_URL"), "{body}");
    // Access rules are the same with a browser's Accept header.
    let (s, _, _) = call(&st, html(get("/admin/users", None))).await;
    assert!(s.is_redirection());
    let (s, _, body) = call(&st, html(get("/admin/users", Some(&bob)))).await;
    assert!(s.is_redirection() || s == StatusCode::FORBIDDEN);
    assert!(!body.contains("New user"));
}
