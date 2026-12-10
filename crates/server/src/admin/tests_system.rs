//! Settings tabs, transcode cache page and the log viewer.
use super::tests::{add_track, call, get, post_form, setup, users};
use axum::http::{header, StatusCode};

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
