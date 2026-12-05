//! Settings, Integrations: write-only keys stored in the settings table, read at use time.
use super::tests::{call, get, post_form, req, setup, users};
use crate::db::{set_setting, setting};
use crate::integrations::{self, *};
use axum::body::Body;
use axum::http::{header, Method, Request, StatusCode};
use std::collections::HashMap;

const KEY: &str = "lfm-key-0123456789abcdef";
const SECRET: &str = "lfm-secret-fedcba9876543210";
const TOKEN: &str = "7|coolify-token-xyz";
const URL: &str = "https://coolify.example/api/v1/deploy?uuid=abc&force=false";

fn enc(s: &str) -> String {
    form_urlencoded::byte_serialize(s.as_bytes()).collect()
}

async fn save(st: &crate::state::AppState, cookie: &str, form: &str) -> String {
    let (s, h, _) = call(
        st,
        post_form("/admin/settings/integrations", Some(cookie), form),
    )
    .await;
    assert!(s.is_redirection(), "{s}");
    let (_, _, page) = call(st, get(h[header::LOCATION].to_str().unwrap(), Some(cookie))).await;
    page
}

#[tokio::test(flavor = "multi_thread")]
async fn save_keep_replace_clear_and_never_echo() {
    let (_d, st) = setup().await;
    let (admin, _, _) = users(&st).await;
    let (_, _, page) = call(&st, get("/admin/settings", Some(&admin))).await;
    assert!(page.contains(r#"id="integrations""#), "{page}");
    assert_eq!(page.matches("Not set").count(), 3, "{page}");
    assert!(!update_configured(&st).await);

    let form = format!(
        "lastfm_api_key={}&lastfm_api_secret={}&update_webhook_url={}&update_webhook_token={}&update_webhook_method=GET",
        enc(KEY),
        enc(SECRET),
        enc(URL),
        enc(TOKEN)
    );
    let page = save(&st, &admin, &form).await;
    assert!(page.contains("Integrations saved."), "{page}");
    assert_eq!(
        integrations::get(&st.db, KEY_LASTFM_KEY).await.as_deref(),
        Some(KEY)
    );
    assert_eq!(
        integrations::get(&st.db, KEY_LASTFM_SECRET)
            .await
            .as_deref(),
        Some(SECRET)
    );
    assert_eq!(
        integrations::get(&st.db, KEY_WEBHOOK_TOKEN)
            .await
            .as_deref(),
        Some(TOKEN)
    );
    assert_eq!(
        integrations::get(&st.db, KEY_WEBHOOK_URL).await.as_deref(),
        Some(URL)
    );
    assert_eq!(webhook_method(&st.db).await, Method::GET);
    // Used right away, no restart.
    assert_eq!(lastfm(&st.db).await, Some((KEY.into(), SECRET.into())));
    assert!(update_configured(&st).await);

    // The page says "Saved" but never contains a secret (raw or escaped); the URL is shown.
    let (_, _, page) = call(&st, get("/admin/settings", Some(&admin))).await;
    assert_eq!(
        page.matches(r#"<span class="badge ok">Saved</span>"#)
            .count(),
        3
    );
    assert!(!page.contains("Not set"));
    for s in [KEY, SECRET, TOKEN, "coolify-token"] {
        assert!(!page.contains(s), "secret {s} echoed");
    }
    assert!(page.contains("deploy?uuid=abc&#38;force=false\""), "{page}");
    assert!(page.contains(r#"<option value="GET" selected>"#));
    assert!(page.contains(r#"name="clear_update_webhook_token""#));
    // Nor in the dashboard.
    let (_, _, dash) = call(&st, get("/admin", Some(&admin))).await;
    assert!(!dash.contains(TOKEN) && !dash.contains(SECRET));

    // Blank secret fields keep the saved values.
    save(
        &st,
        &admin,
        &format!(
            "lastfm_api_key=&lastfm_api_secret=&update_webhook_url={}&update_webhook_token=&update_webhook_method=POST",
            enc(URL)
        ),
    )
    .await;
    assert_eq!(lastfm(&st.db).await, Some((KEY.into(), SECRET.into())));
    assert_eq!(
        integrations::get(&st.db, KEY_WEBHOOK_TOKEN)
            .await
            .as_deref(),
        Some(TOKEN)
    );
    assert_eq!(webhook_method(&st.db).await, Method::POST);

    // Typing a value replaces one; Clear removes another.
    save(
        &st,
        &admin,
        &format!(
            "lastfm_api_key=new-key&lastfm_api_secret=&clear_lastfm_api_secret=1&update_webhook_url={}&update_webhook_token=",
            enc(URL)
        ),
    )
    .await;
    assert_eq!(
        integrations::get(&st.db, KEY_LASTFM_KEY).await.as_deref(),
        Some("new-key")
    );
    assert_eq!(integrations::get(&st.db, KEY_LASTFM_SECRET).await, None);
    assert_eq!(lastfm(&st.db).await, None, "Last.fm needs both");
    // Clearing the URL turns the webhook off.
    save(
        &st,
        &admin,
        "update_webhook_url=&update_webhook_token=&clear_update_webhook_token=1",
    )
    .await;
    assert_eq!(integrations::get(&st.db, KEY_WEBHOOK_URL).await, None);
    assert_eq!(integrations::get(&st.db, KEY_WEBHOOK_TOKEN).await, None);
    assert!(!update_configured(&st).await);
    let (_, _, page) = call(&st, get("/admin/settings", Some(&admin))).await;
    assert_eq!(page.matches("Not set").count(), 2, "{page}");
}

async fn update_configured(st: &crate::state::AppState) -> bool {
    crate::update::webhook_configured(st).await
}

#[tokio::test(flavor = "multi_thread")]
async fn invalid_values_are_refused() {
    let (_d, st) = setup().await;
    let (admin, _, _) = users(&st).await;
    for (form, msg) in [
        (
            "update_webhook_url=ftp%3A%2F%2Fx",
            "Deploy webhook URL must be an http(s) URL",
        ),
        (
            "update_webhook_url=not+a+url",
            "Deploy webhook URL must be an http(s) URL",
        ),
        ("update_webhook_method=DELETE", "Method must be POST or GET"),
        (
            "lastfm_api_key=has+space",
            "Last.fm API key must be printable ASCII",
        ),
    ] {
        let page = save(&st, &admin, form).await;
        assert!(page.contains(msg), "{form}: {page}");
    }
    for k in [KEY_WEBHOOK_URL, KEY_WEBHOOK_METHOD, KEY_LASTFM_KEY] {
        assert_eq!(setting(&st.db, k).await, None, "{k}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn only_admins_from_this_origin() {
    let (_d, st) = setup().await;
    let (admin, bob, _) = users(&st).await;
    let form = format!("update_webhook_url={}&update_webhook_token=t", enc(URL));
    let (s, _, _) = call(
        &st,
        post_form("/admin/settings/integrations", Some(&bob), &form),
    )
    .await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    let (s, _, _) = call(&st, post_form("/admin/settings/integrations", None, &form)).await;
    assert!(s == StatusCode::FORBIDDEN || s.is_redirection(), "{s}");
    let mut r = post_form("/admin/settings/integrations", Some(&admin), &form);
    r.headers_mut()
        .insert(header::ORIGIN, "https://evil.example".parse().unwrap());
    assert_eq!(call(&st, r).await.0, StatusCode::FORBIDDEN);
    assert_eq!(integrations::get(&st.db, KEY_WEBHOOK_URL).await, None);
    assert_eq!(integrations::get(&st.db, KEY_WEBHOOK_TOKEN).await, None);
    // A non-admin can't read the settings page either.
    let (s, _, _) = call(&st, get("/admin/settings", Some(&bob))).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
}

#[tokio::test(flavor = "multi_thread")]
async fn scrobble_api_follows_the_settings() {
    let (_d, st) = setup().await;
    let (admin, _, _) = users(&st).await;
    crate::auth::create_user(&st, "carol", "password1", mesic_core::Role::User)
        .await
        .unwrap();
    let body =
        serde_json::json!({"username": "carol", "password": "password1", "device_name": "phone"});
    let mut r = req(
        Method::POST,
        "/api/v1/auth/login",
        None,
        Body::from(body.to_string()),
    );
    r.headers_mut()
        .insert(header::CONTENT_TYPE, "application/json".parse().unwrap());
    let (_, _, b) = call(&st, r).await;
    let tok: mesic_core::TokenPair = serde_json::from_str(&b).unwrap();
    let status = || async {
        let r = Request::get("/api/v1/me/scrobble")
            .header(
                header::AUTHORIZATION,
                format!("Bearer {}", tok.access_token),
            )
            .body(Body::empty())
            .unwrap();
        let (s, _, b) = call(&st, r).await;
        assert_eq!(s, StatusCode::OK);
        serde_json::from_str::<serde_json::Value>(&b).unwrap()["lastfm_available"]
            .as_bool()
            .unwrap()
    };
    assert!(!status().await);
    save(
        &st,
        &admin,
        &format!(
            "lastfm_api_key={}&lastfm_api_secret={}",
            enc(KEY),
            enc(SECRET)
        ),
    )
    .await;
    assert!(status().await);
    let r = Request::get("/api/v1/me/lastfm/auth-url")
        .header(
            header::AUTHORIZATION,
            format!("Bearer {}", tok.access_token),
        )
        .body(Body::empty())
        .unwrap();
    let (_, _, b) = call(&st, r).await;
    assert!(b.contains(&format!("api_key={KEY}")), "{b}");
    assert!(!b.contains(SECRET));
    save(&st, &admin, "clear_lastfm_api_key=1").await;
    assert!(!status().await);
}

#[tokio::test(flavor = "multi_thread")]
async fn env_vars_are_imported_once() {
    let (_d, st) = setup().await;
    let env: HashMap<&str, &str> = HashMap::from([
        ("LASTFM_API_KEY", KEY),
        ("LASTFM_API_SECRET", " "),
        ("UPDATE_WEBHOOK_URL", URL),
        ("UPDATE_WEBHOOK_TOKEN", TOKEN),
        ("UPDATE_WEBHOOK_METHOD", "patch"),
    ]);
    let look = |k: &str| env.get(k).map(|v| v.to_string());
    // A value already in the settings wins over the env var.
    set_setting(&st.db, KEY_WEBHOOK_TOKEN, "from-panel")
        .await
        .unwrap();
    let imported = integrations::import_env(&st.db, look).await.unwrap();
    assert_eq!(imported, vec!["LASTFM_API_KEY", "UPDATE_WEBHOOK_URL"]);
    assert_eq!(
        integrations::get(&st.db, KEY_LASTFM_KEY).await.as_deref(),
        Some(KEY)
    );
    assert_eq!(
        integrations::get(&st.db, KEY_LASTFM_SECRET).await,
        None,
        "blank skipped"
    );
    assert_eq!(
        integrations::get(&st.db, KEY_WEBHOOK_URL).await.as_deref(),
        Some(URL)
    );
    assert_eq!(
        integrations::get(&st.db, KEY_WEBHOOK_TOKEN)
            .await
            .as_deref(),
        Some("from-panel")
    );
    assert_eq!(
        integrations::get(&st.db, KEY_WEBHOOK_METHOD).await,
        None,
        "invalid skipped"
    );
    // Once only: clearing a key in the panel is not undone by the env var at the next start.
    set_setting(&st.db, KEY_LASTFM_KEY, "").await.unwrap();
    let imported = integrations::import_env(&st.db, look).await.unwrap();
    assert!(imported.is_empty());
    assert_eq!(integrations::get(&st.db, KEY_LASTFM_KEY).await, None);
}
