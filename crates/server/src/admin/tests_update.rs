//! Release check, GHCR image check, deploy webhook and the dashboard banner (mock GitHub/GHCR).
use super::tests::{call, get, post_form, setup, users};
use crate::integrations;
use crate::state::AppState;
use crate::update::{self, is_newer, parse_version, Deploy, UpdateConfig};
use axum::body::Body;
use axum::extract::State;
use axum::http::{header, HeaderMap, Method, Request, StatusCode, Uri};
use axum::response::IntoResponse;
use std::sync::{Arc, Mutex};

#[derive(Default)]
struct Mock {
    /// (method, path?query, authorization, user-agent)
    seen: Mutex<Vec<(String, String, String, String)>>,
    /// Status and body for /releases/latest.
    release: Mutex<(u16, String)>,
    /// Versions with a manifest on the mock registry.
    images: Mutex<Vec<String>>,
}

fn release_json(tag: &str, prerelease: bool) -> String {
    serde_json::json!({
        "tag_name": tag,
        "html_url": format!("https://github.com/aka-nahal/mesic/releases/tag/{tag}"),
        "body": "Fixes and things",
        "draft": false,
        "prerelease": prerelease,
    })
    .to_string()
}

async fn mock() -> (Arc<Mock>, String) {
    let m = Arc::new(Mock::default());
    let app = axum::Router::new()
        .fallback(
            |State(m): State<Arc<Mock>>, method: Method, uri: Uri, h: HeaderMap| async move {
                let hv = |k| {
                    h.get(k)
                        .and_then(|v: &header::HeaderValue| v.to_str().ok())
                        .unwrap_or("")
                        .to_string()
                };
                m.seen.lock().unwrap().push((
                    method.to_string(),
                    uri.to_string(),
                    hv(header::AUTHORIZATION),
                    hv(header::USER_AGENT),
                ));
                let path = uri.path();
                if path == "/repos/aka-nahal/mesic/releases/latest" {
                    let (s, b) = m.release.lock().unwrap().clone();
                    return (StatusCode::from_u16(s).unwrap(), b).into_response();
                }
                if path == "/token" {
                    return axum::Json(serde_json::json!({"token": "anon"})).into_response();
                }
                if let Some(v) = path.strip_prefix("/v2/aka-nahal/mesic/manifests/") {
                    let ok = hv(header::AUTHORIZATION) == "Bearer anon"
                        && hv(header::ACCEPT).contains("application/vnd.oci.image.index.v1+json")
                        && m.images.lock().unwrap().iter().any(|i| i == v);
                    return if ok {
                        StatusCode::OK
                    } else {
                        StatusCode::NOT_FOUND
                    }
                    .into_response();
                }
                if path == "/api/v1/deploy" {
                    return axum::Json(serde_json::json!({"deployments": []})).into_response();
                }
                StatusCode::NOT_FOUND.into_response()
            },
        )
        .with_state(m.clone());
    let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = l.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(l, app).await.unwrap() });
    (m, format!("http://{addr}"))
}

fn config(base: &str) -> UpdateConfig {
    UpdateConfig {
        github_api_url: base.into(),
        ghcr_url: base.into(),
        repo: "aka-nahal/mesic".into(),
    }
}

/// Points the update endpoints at `base` and sets (or clears) the deploy webhook in the
/// settings, where the admin panel stores it.
async fn use_mock(st: &AppState, base: &str, webhook: bool, method: Method) {
    st.update.set_config(config(base));
    let url = if webhook {
        format!("{base}/api/v1/deploy?uuid=abc&force=false")
    } else {
        String::new()
    };
    let token = if webhook { "cool-token" } else { "" };
    for (k, v) in [
        (integrations::KEY_WEBHOOK_URL, url.as_str()),
        (integrations::KEY_WEBHOOK_TOKEN, token),
        (integrations::KEY_WEBHOOK_METHOD, method.as_str()),
    ] {
        crate::db::set_setting(&st.db, k, v).await.unwrap();
    }
}

/// A version one major above this build.
fn newer() -> String {
    let (a, _, _) = parse_version(update::VERSION).unwrap();
    format!("{}.0.0", a + 1)
}

fn deploys(m: &Mock) -> Vec<(String, String, String, String)> {
    let seen = m.seen.lock().unwrap();
    seen.iter()
        .filter(|s| s.1.starts_with("/api/v1/deploy"))
        .cloned()
        .collect()
}

#[test]
fn semver_compare() {
    assert_eq!(parse_version("v1.2.3"), Some((1, 2, 3)));
    assert_eq!(parse_version("1.2.3"), Some((1, 2, 3)));
    assert_eq!(parse_version("v1.2.3-rc.1"), None);
    assert_eq!(parse_version("v1.2"), None);
    assert_eq!(parse_version("v1.2.3.4"), None);
    assert_eq!(parse_version("latest"), None);
    assert!(is_newer("0.1.10", "0.1.9"));
    assert!(is_newer("v1.0.0", "0.9.9"));
    assert!(!is_newer("0.1.0", "0.1.0"));
    assert!(!is_newer("0.0.9", "0.1.0"));
    assert!(!is_newer("1.0.0-beta", "0.1.0"));
}

#[tokio::test(flavor = "multi_thread")]
async fn check_against_mock_github() {
    let (_d, st) = setup().await;
    let (m, base) = mock().await;
    use_mock(&st, &base, false, Method::POST).await;
    // No releases yet: quietly nothing.
    *m.release.lock().unwrap() = (404, r#"{"message":"Not Found"}"#.into());
    assert!(update::check(&st).await.is_none());
    assert!(update::available(&st).await.is_none());
    let ua = m.seen.lock().unwrap()[0].3.clone();
    assert_eq!(ua, format!("Mesic/{}", update::VERSION));
    // Pre-release: ignored.
    *m.release.lock().unwrap() = (200, release_json(&format!("v{}", newer()), true));
    assert!(update::check(&st).await.is_none());
    // Older release: stored, no banner.
    *m.release.lock().unwrap() = (200, release_json("v0.0.1", false));
    assert_eq!(update::check(&st).await.unwrap().version, "0.0.1");
    assert!(update::available(&st).await.is_none());
    // Newer release: available, persisted in settings.
    *m.release.lock().unwrap() = (200, release_json(&format!("v{}", newer()), false));
    let r = update::check(&st).await.unwrap();
    assert_eq!(r.version, newer());
    assert_eq!(
        update::available(&st).await.unwrap().notes,
        "Fixes and things"
    );
    assert!(crate::db::setting(&st.db, "update_latest")
        .await
        .unwrap()
        .contains(&newer()));
    // A fresh state over the same DB reads the stored release (and GitHub down keeps it).
    let st2 = AppState::new(st.db.clone(), st.config.clone());
    st2.update.set_config(config("http://127.0.0.1:9"));
    assert!(update::check(&st2).await.is_none());
    assert_eq!(update::available(&st2).await.unwrap().version, newer());
}

#[tokio::test(flavor = "multi_thread")]
async fn manifest_check() {
    let (_d, st) = setup().await;
    let (m, base) = mock().await;
    use_mock(&st, &base, false, Method::POST).await;
    m.images.lock().unwrap().push("1.2.3".into());
    assert!(update::image_exists(&st, "1.2.3").await.unwrap());
    assert!(!update::image_exists(&st, "1.2.4").await.unwrap());
    let seen = m.seen.lock().unwrap().clone();
    assert!(
        seen.iter()
            .any(|s| s.1 == "/token?scope=repository%3Aaka-nahal%2Fmesic%3Apull"),
        "{seen:?}"
    );
    assert!(seen
        .iter()
        .any(|s| s.0 == "HEAD" && s.1 == "/v2/aka-nahal/mesic/manifests/1.2.3"));
}

#[tokio::test(flavor = "multi_thread")]
async fn webhook_uses_bearer_and_method() {
    let (_d, st) = setup().await;
    let (m, base) = mock().await;
    *m.release.lock().unwrap() = (200, release_json(&format!("v{}", newer()), false));
    use_mock(&st, &base, false, Method::POST).await;
    update::check(&st).await.unwrap();
    // Not configured.
    assert_eq!(update::deploy(&st, "t").await, Deploy::NotConfigured);
    // Image not built yet: webhook not called.
    use_mock(&st, &base, true, Method::GET).await;
    assert_eq!(
        update::deploy(&st, "t").await,
        Deploy::ImageMissing(newer())
    );
    assert!(deploys(&m).is_empty());
    // Image there: webhook called with Bearer and the configured method.
    m.images.lock().unwrap().push(newer());
    let Deploy::Triggered(r) = update::deploy(&st, "t").await else {
        panic!("not triggered")
    };
    assert!(r.ok, "{r:?}");
    use_mock(&st, &base, true, Method::POST).await;
    assert!(matches!(
        update::deploy(&st, "t").await,
        Deploy::Triggered(_)
    ));
    let d = deploys(&m);
    assert_eq!(d.len(), 2);
    assert_eq!(d[0].0, "GET");
    assert_eq!(d[1].0, "POST");
    assert_eq!(d[0].1, "/api/v1/deploy?uuid=abc&force=false");
    assert!(d.iter().all(|x| x.2 == "Bearer cool-token"));
    assert_eq!(update::last_deploy(&st).await.unwrap().version, newer());
}

#[tokio::test(flavor = "multi_thread")]
async fn auto_update_triggers_once_per_version() {
    let (_d, st) = setup().await;
    let (m, base) = mock().await;
    *m.release.lock().unwrap() = (200, release_json(&format!("v{}", newer()), false));
    use_mock(&st, &base, true, Method::POST).await;
    // auto_update off (default): checks, never deploys.
    assert!(!update::tick(&st).await);
    assert!(update::available(&st).await.is_some());
    crate::db::set_setting(&st.db, "auto_update", "true")
        .await
        .unwrap();
    // Image still building: pending, nothing called.
    assert!(update::tick(&st).await);
    assert!(deploys(&m).is_empty());
    m.images.lock().unwrap().push(newer());
    assert!(!update::tick(&st).await);
    assert!(!update::tick(&st).await);
    assert_eq!(deploys(&m).len(), 1);
    // update_check off: no requests at all.
    crate::db::set_setting(&st.db, "update_check", "false")
        .await
        .unwrap();
    let before = m.seen.lock().unwrap().len();
    assert!(!update::tick(&st).await);
    assert_eq!(m.seen.lock().unwrap().len(), before);
}

#[tokio::test(flavor = "multi_thread")]
async fn version_endpoint() {
    let (_d, st) = setup().await;
    let (s, _, body) = call(
        &st,
        Request::get("/api/v1/version").body(Body::empty()).unwrap(),
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    let v: serde_json::Value = serde_json::from_str(&body).unwrap();
    assert_eq!(v["version"], update::VERSION);
    assert!(v.get("commit").is_some());
}

#[tokio::test(flavor = "multi_thread")]
async fn banner_and_update_action() {
    let (_d, st) = setup().await;
    let (admin, bob, _) = users(&st).await;
    let (m, base) = mock().await;
    *m.release.lock().unwrap() = (200, release_json(&format!("v{}", newer()), false));
    use_mock(&st, &base, false, Method::POST).await;

    let (_, _, page) = call(&st, get("/admin", Some(&admin))).await;
    assert!(!page.contains("Update available"));
    update::check(&st).await.unwrap();
    let (_, _, page) = call(&st, get("/admin", Some(&admin))).await;
    assert!(
        page.contains(&format!("Mesic v{} is available", newer()))
            && page.contains(&format!("(you have v{})", update::VERSION))
            && page.contains("releases/tag/v"),
        "{page}"
    );
    // No webhook: instructions instead of the form.
    assert!(page.contains("docker compose pull") && !page.contains(r#"action="/admin/update""#));
    let (s, h, _) = call(&st, post_form("/admin/update", Some(&admin), "")).await;
    assert!(s.is_redirection());
    let (_, _, page) = call(
        &st,
        get(h[header::LOCATION].to_str().unwrap(), Some(&admin)),
    )
    .await;
    assert!(page.contains("Settings, Integrations"), "{page}");

    // Webhook set: the button posts; non-admins and cross-origin posts are refused.
    use_mock(&st, &base, true, Method::POST).await;
    let (_, _, page) = call(&st, get("/admin", Some(&admin))).await;
    assert!(page.contains(r#"action="/admin/update""#));
    let (s, _, _) = call(&st, post_form("/admin/update", Some(&bob), "")).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    let mut r = post_form("/admin/update", Some(&admin), "");
    r.headers_mut()
        .insert(header::ORIGIN, "https://evil.example".parse().unwrap());
    assert_eq!(call(&st, r).await.0, StatusCode::FORBIDDEN);
    assert!(deploys(&m).is_empty());
    // Image missing, then present.
    let (_, h, _) = call(&st, post_form("/admin/update", Some(&admin), "")).await;
    let (_, _, page) = call(
        &st,
        get(h[header::LOCATION].to_str().unwrap(), Some(&admin)),
    )
    .await;
    assert!(page.contains("still building"), "{page}");
    m.images.lock().unwrap().push(newer());
    let (_, h, _) = call(&st, post_form("/admin/update", Some(&admin), "")).await;
    let (_, _, page) = call(
        &st,
        get(h[header::LOCATION].to_str().unwrap(), Some(&admin)),
    )
    .await;
    assert!(page.contains("started"), "{page}");
    assert!(page.contains("Last update"), "{page}");
    assert_eq!(deploys(&m).len(), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn settings_toggles() {
    let (_d, st) = setup().await;
    let (admin, _, _) = users(&st).await;
    let (_, _, page) = call(&st, get("/admin/settings", Some(&admin))).await;
    assert!(
        page.contains(r#"name="update_check" value="1" checked"#),
        "{page}"
    );
    let form = "download_checkin_days=30&group_max_session_minutes=240&update_form=1&auto_update=1";
    let (s, _, _) = call(&st, post_form("/admin/settings", Some(&admin), form)).await;
    assert!(s.is_redirection());
    assert!(!crate::db::setting_bool(&st.db, "update_check", true).await);
    assert!(crate::db::setting_bool(&st.db, "auto_update", false).await);
    // An older form without the update fields keeps them.
    let form = "download_checkin_days=30&group_max_session_minutes=240";
    call(&st, post_form("/admin/settings", Some(&admin), form)).await;
    assert!(crate::db::setting_bool(&st.db, "auto_update", false).await);
}
