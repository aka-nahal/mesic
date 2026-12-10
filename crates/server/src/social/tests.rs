//! HTTP-level tests for library extras, shares, stats and social features.
use crate::config::Config;
use crate::state::AppState;
use axum::body::Body;
use axum::http::{header, Request, StatusCode};
use mesic_core::*;
use serde_json::{json, Value};
use std::sync::{Arc, Mutex};
use tower::ServiceExt;

struct Ctx {
    _dir: tempfile::TempDir,
    st: AppState,
}

async fn setup() -> Ctx {
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config::for_test(dir.path());
    std::fs::create_dir_all(&cfg.data_dir).unwrap();
    std::fs::create_dir_all(cfg.covers_dir()).unwrap();
    let db = crate::db::open(&cfg.data_dir.join("t.db")).await.unwrap();
    Ctx {
        _dir: dir,
        st: AppState::new(db, cfg),
    }
}

async fn call(st: &AppState, req: Request<Body>) -> (StatusCode, axum::http::HeaderMap, Vec<u8>) {
    let res = crate::app(st.clone()).oneshot(req).await.unwrap();
    let (p, b) = res.into_parts();
    (
        p.status,
        p.headers,
        axum::body::to_bytes(b, usize::MAX).await.unwrap().to_vec(),
    )
}

fn req(method: &str, uri: &str, token: Option<&str>, body: Option<Value>) -> Request<Body> {
    let mut r = Request::builder().method(method).uri(uri);
    if let Some(t) = token {
        r = r.header(header::AUTHORIZATION, format!("Bearer {t}"));
    }
    match body {
        Some(b) => r
            .header(header::CONTENT_TYPE, "application/json")
            .body(Body::from(b.to_string()))
            .unwrap(),
        None => r.body(Body::empty()).unwrap(),
    }
}

async fn status(
    st: &AppState,
    method: &str,
    uri: &str,
    token: &str,
    body: Option<Value>,
) -> StatusCode {
    call(st, req(method, uri, Some(token), body)).await.0
}

async fn json_ok(
    st: &AppState,
    method: &str,
    uri: &str,
    token: &str,
    body: Option<Value>,
) -> Value {
    let (s, _, b) = call(st, req(method, uri, Some(token), body)).await;
    assert!(
        s.is_success(),
        "{method} {uri}: {s} {}",
        String::from_utf8_lossy(&b)
    );
    serde_json::from_slice(&b).unwrap()
}

async fn user(st: &AppState, name: &str) -> (Id, String) {
    let id = crate::auth::create_user(st, name, "password1", Role::User)
        .await
        .unwrap();
    let body = json!({ "username": name, "password": "password1", "device_name": format!("{name}-phone") });
    let (s, _, b) = call(st, req("POST", "/api/v1/auth/login", None, Some(body))).await;
    assert_eq!(s, StatusCode::OK);
    let t: TokenPair = serde_json::from_slice(&b).unwrap();
    (id, t.access_token)
}

fn png(color: [u8; 3], w: u32, h: u32) -> Vec<u8> {
    let img = image::RgbImage::from_pixel(w, h, image::Rgb(color));
    let mut out = std::io::Cursor::new(Vec::new());
    img.write_to(&mut out, image::ImageFormat::Png).unwrap();
    out.into_inner()
}

/// 2 artists, 4 albums (each with its own cover), 8 tracks.
/// Track n: album (n+1)/2, genre Rock for odd ids else Jazz, year 1990 + n, duration 200 s.
async fn library(st: &AppState) {
    let db = &st.db;
    for (id, name) in [(1, "Alpha"), (2, "Beta")] {
        sqlx::query("INSERT INTO artists(id, name, created_at) VALUES (?, ?, 0)")
            .bind(id)
            .bind(name)
            .execute(db)
            .await
            .unwrap();
    }
    let colors = [[200, 0, 0], [0, 200, 0], [0, 0, 200], [200, 200, 0]];
    for al in 1..=4i64 {
        let cover = crate::scanner::save_cover(
            &st.config.covers_dir(),
            &png(colors[al as usize - 1], 64, 64),
        )
        .unwrap();
        sqlx::query(
            "INSERT INTO albums(id, artist_id, title, cover_id, added_at) VALUES (?, ?, ?, ?, 0)",
        )
        .bind(al)
        .bind(if al <= 2 { 1 } else { 2 })
        .bind(format!("Album {al}"))
        .bind(cover)
        .execute(db)
        .await
        .unwrap();
    }
    // Track t was added t days and an hour ago: off the day boundary, so "in last N days"
    // rules don't depend on whether the clock ticks between insert and query.
    for t in 1..=8i64 {
        let al = (t + 1) / 2;
        sqlx::query("INSERT INTO tracks(id, path, mtime, size, title, artist_id, album_id, genre, year, duration_ms, added_at, updated_at) \
            VALUES (?, ?, 0, 0, ?, ?, ?, ?, ?, 200000, ?, 0)")
            .bind(t).bind(format!("/m/{t}.mp3")).bind(format!("Song {t}")).bind(if al <= 2 { 1 } else { 2 }).bind(al)
            .bind(if t % 2 == 1 { "Rock" } else { "Jazz" }).bind(1990 + t).bind(crate::db::now() - t * 86_400 - 3_600)
            .execute(db).await.unwrap();
    }
}

async fn play(st: &AppState, uid: Id, track: Id, at: i64, listened_ms: i64, skipped: bool) {
    sqlx::query("INSERT INTO plays(user_id, track_id, played_at, listened_ms, skipped) VALUES (?, ?, ?, ?, ?)")
        .bind(uid).bind(track).bind(at).bind(listened_ms).bind(skipped).execute(&st.db).await.unwrap();
}

fn ids(v: &Value) -> Vec<i64> {
    v["tracks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| t["id"].as_i64().unwrap())
        .collect()
}

#[tokio::test(flavor = "multi_thread")]
async fn smart_playlists_ratings_and_folders() {
    let c = setup().await;
    let st = &c.st;
    library(st).await;
    let (alice, a) = user(st, "alice").await;
    let now = crate::db::now();

    // Bad rules are rejected on create and update.
    let bad = json!({"name": "x", "smart_rules": {"rules": [{"field": "genre; --", "op": "eq", "value": "x"}]}});
    assert_eq!(
        status(st, "POST", "/api/v1/playlists", &a, Some(bad)).await,
        StatusCode::BAD_REQUEST
    );

    let rules = json!({"rules": [{"field": "genre", "op": "eq", "value": "rock"},
        {"field": "year", "op": "between", "value": [1992, 1999]}], "sort": "year", "order": "desc"});
    let p = json_ok(
        st,
        "POST",
        "/api/v1/playlists",
        &a,
        Some(json!({"name": "Rock 90s", "smart_rules": rules})),
    )
    .await;
    let pid = p["id"].as_i64().unwrap();
    let d = json_ok(st, "GET", &format!("/api/v1/playlists/{pid}"), &a, None).await;
    assert_eq!(ids(&d), vec![7, 5, 3]);
    assert_eq!(d["playlist"]["track_count"], 3);
    let bad = json!({"smart_rules": {"rules": [{"field": "year", "op": "contains", "value": 1}]}});
    assert_eq!(
        status(
            st,
            "PATCH",
            &format!("/api/v1/playlists/{pid}"),
            &a,
            Some(bad)
        )
        .await,
        StatusCode::BAD_REQUEST
    );
    // Smart playlists are not filled by hand.
    assert_eq!(
        status(
            st,
            "POST",
            &format!("/api/v1/playlists/{pid}/tracks"),
            &a,
            Some(json!({"track_ids": [1]}))
        )
        .await,
        StatusCode::BAD_REQUEST
    );

    // Play count, not played in X days, added in last days, rating, match any.
    for _ in 0..3 {
        play(st, alice, 2, now - 100, 200_000, false).await;
    }
    play(st, alice, 4, now - 40 * 86_400, 200_000, false).await;
    play(st, alice, 4, now - 50, 1_000, true).await; // skipped: not a play-count play
    let r = json!({"name": "most", "smart_rules": {"rules": [{"field": "play_count", "op": "gt", "value": 0}], "sort": "play_count", "order": "desc"}});
    let p = json_ok(st, "POST", "/api/v1/playlists", &a, Some(r)).await;
    let d = json_ok(
        st,
        "GET",
        &format!("/api/v1/playlists/{}", p["id"]),
        &a,
        None,
    )
    .await;
    assert_eq!(ids(&d), vec![2, 4]);

    let r = json!({"name": "forgotten", "smart_rules": {"rules": [{"field": "artist", "op": "eq", "value": "alpha"},
        {"field": "last_played", "op": "not_in_last_days", "value": 30}], "sort": "title"}});
    let p = json_ok(st, "POST", "/api/v1/playlists", &a, Some(r)).await;
    let d = json_ok(
        st,
        "GET",
        &format!("/api/v1/playlists/{}", p["id"]),
        &a,
        None,
    )
    .await;
    assert_eq!(
        ids(&d),
        vec![1, 3],
        "track 2 played recently, 4 played 50s ago (skipped)"
    );

    let r = json!({"name": "new", "smart_rules": {"rules": [{"field": "added_at", "op": "in_last_days", "value": 3}], "sort": "added_at", "order": "desc"}});
    let p = json_ok(st, "POST", "/api/v1/playlists", &a, Some(r)).await;
    let d = json_ok(
        st,
        "GET",
        &format!("/api/v1/playlists/{}", p["id"]),
        &a,
        None,
    )
    .await;
    assert_eq!(ids(&d), vec![1, 2]);

    assert_eq!(
        status(
            st,
            "PUT",
            "/api/v1/tracks/6/rating",
            &a,
            Some(json!({"rating": 5}))
        )
        .await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        status(
            st,
            "PUT",
            "/api/v1/tracks/8/rating",
            &a,
            Some(json!({"rating": 2}))
        )
        .await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        status(
            st,
            "PUT",
            "/api/v1/tracks/8/rating",
            &a,
            Some(json!({"rating": 6}))
        )
        .await,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        status(
            st,
            "PUT",
            "/api/v1/tracks/99/rating",
            &a,
            Some(json!({"rating": 3}))
        )
        .await,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        json_ok(st, "GET", "/api/v1/tracks/6/rating", &a, None).await["rating"],
        5
    );
    let r = json!({"name": "fav", "smart_rules": {"match": "any", "rules": [{"field": "rating", "op": "gt", "value": 3},
        {"field": "title", "op": "contains", "value": "song 1"}], "limit": 10, "sort": "title"}});
    let p = json_ok(st, "POST", "/api/v1/playlists", &a, Some(r)).await;
    let d = json_ok(
        st,
        "GET",
        &format!("/api/v1/playlists/{}", p["id"]),
        &a,
        None,
    )
    .await;
    assert_eq!(ids(&d), vec![1, 6]);
    assert_eq!(
        status(
            st,
            "PUT",
            "/api/v1/tracks/6/rating",
            &a,
            Some(json!({"rating": 0}))
        )
        .await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        json_ok(st, "GET", "/api/v1/tracks/6/rating", &a, None).await["rating"],
        0
    );

    // Folders.
    let f = json_ok(
        st,
        "POST",
        "/api/v1/playlist-folders",
        &a,
        Some(json!({"name": "Mood"})),
    )
    .await;
    let fid = f["id"].as_i64().unwrap();
    let sub = json_ok(
        st,
        "POST",
        "/api/v1/playlist-folders",
        &a,
        Some(json!({"name": "Calm", "parent_id": fid})),
    )
    .await;
    let sid = sub["id"].as_i64().unwrap();
    // A folder can't move into its own child.
    assert_eq!(
        status(
            st,
            "PATCH",
            &format!("/api/v1/playlist-folders/{fid}"),
            &a,
            Some(json!({"parent_id": sid, "move_to_parent": true}))
        )
        .await,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        status(
            st,
            "PUT",
            &format!("/api/v1/playlists/{pid}/folder"),
            &a,
            Some(json!({"folder_id": sid}))
        )
        .await,
        StatusCode::NO_CONTENT
    );
    let all = json_ok(st, "GET", "/api/v1/playlist-folders", &a, None).await;
    let calm = all
        .as_array()
        .unwrap()
        .iter()
        .find(|f| f["id"] == sid)
        .unwrap();
    assert_eq!(calm["playlist_ids"], json!([pid]));
    assert_eq!(calm["parent_id"], json!(fid));
    let (_, b) = user(st, "bob").await;
    assert_eq!(
        status(
            st,
            "DELETE",
            &format!("/api/v1/playlist-folders/{fid}"),
            &b,
            None
        )
        .await,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        status(
            st,
            "PUT",
            &format!("/api/v1/playlists/{pid}/folder"),
            &b,
            Some(json!({"folder_id": null}))
        )
        .await,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        status(
            st,
            "DELETE",
            &format!("/api/v1/playlist-folders/{fid}"),
            &a,
            None
        )
        .await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        json_ok(st, "GET", "/api/v1/playlist-folders", &a, None).await,
        json!([])
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn collaborators_and_covers() {
    let c = setup().await;
    let st = &c.st;
    library(st).await;
    let (_, a) = user(st, "alice").await;
    let (_, b) = user(st, "bob").await;
    let (_, carol) = user(st, "carol").await;
    let p = json_ok(
        st,
        "POST",
        "/api/v1/playlists",
        &a,
        Some(json!({"name": "Mix", "collaborative": true})),
    )
    .await;
    let pid = p["id"].as_i64().unwrap();
    let tracks = format!("/api/v1/playlists/{pid}/tracks");
    assert_eq!(
        status(
            st,
            "POST",
            &format!("/api/v1/playlists/{pid}/collaborators"),
            &a,
            Some(json!({"username": "bob"}))
        )
        .await,
        StatusCode::NO_CONTENT
    );

    // Collaborator adds; can't rename, delete or change the cover.
    assert_eq!(
        status(
            st,
            "POST",
            &tracks,
            &b,
            Some(json!({"track_ids": [1, 2, 3]}))
        )
        .await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        status(
            st,
            "POST",
            &tracks,
            &a,
            Some(json!({"track_ids": [5, 7, 8]}))
        )
        .await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        status(
            st,
            "PATCH",
            &format!("/api/v1/playlists/{pid}"),
            &b,
            Some(json!({"name": "Mine"}))
        )
        .await,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        status(st, "DELETE", &format!("/api/v1/playlists/{pid}"), &b, None).await,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        status(
            st,
            "DELETE",
            &format!("/api/v1/playlists/{pid}/cover"),
            &b,
            None
        )
        .await,
        StatusCode::FORBIDDEN
    );
    // Non-collaborator: private playlist is invisible (404); a public one is read-only (403).
    assert_eq!(
        status(st, "POST", &tracks, &carol, Some(json!({"track_ids": [4]}))).await,
        StatusCode::NOT_FOUND
    );
    sqlx::query("UPDATE playlists SET public = 1")
        .execute(&st.db)
        .await
        .unwrap();
    assert_eq!(
        status(st, "POST", &tracks, &carol, Some(json!({"track_ids": [4]}))).await,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        status(
            st,
            "DELETE",
            &format!("/api/v1/playlists/{pid}"),
            &carol,
            None
        )
        .await,
        StatusCode::FORBIDDEN
    );
    let d = json_ok(st, "GET", &format!("/api/v1/playlists/{pid}"), &a, None).await;
    assert_eq!(ids(&d), vec![1, 2, 3, 5, 7, 8]);

    // Mosaic of the first four distinct album covers (albums 1, 2, 3, 4).
    let cover = format!("/api/v1/playlists/{pid}/cover?size=256");
    let (s, h, body) = call(st, req("GET", &cover, Some(&b), None)).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(h[header::CONTENT_TYPE], "image/jpeg");
    let img = image::load_from_memory(&body).unwrap().to_rgb8();
    assert_eq!(img.dimensions(), (256, 256));
    let px = |x, y| img.get_pixel(x, y).0;
    assert!(px(10, 10)[0] > 150 && px(10, 10)[1] < 60, "top-left red");
    assert!(
        px(200, 10)[1] > 150 && px(200, 10)[0] < 60,
        "top-right green"
    );
    assert!(px(10, 200)[2] > 150, "bottom-left blue");
    assert!(
        px(200, 200)[0] > 150 && px(200, 200)[1] > 150,
        "bottom-right yellow"
    );
    // Cached on disk.
    assert_eq!(
        std::fs::read_dir(st.config.covers_dir().join("mosaic"))
            .unwrap()
            .count(),
        1
    );
    assert_eq!(
        call(st, req("GET", &cover, None, None)).await.0,
        StatusCode::UNAUTHORIZED
    );

    // Custom upload (owner only), validated and resized.
    let upload = |token: &str, data: Vec<u8>| {
        let mut body = b"--XB\r\nContent-Disposition: form-data; name=\"file\"; filename=\"c.png\"\r\nContent-Type: image/png\r\n\r\n".to_vec();
        body.extend(data);
        body.extend(b"\r\n--XB--\r\n");
        Request::post(format!("/api/v1/playlists/{pid}/cover"))
            .header(header::AUTHORIZATION, format!("Bearer {token}"))
            .header(header::CONTENT_TYPE, "multipart/form-data; boundary=XB")
            .body(Body::from(body))
            .unwrap()
    };
    assert_eq!(
        call(st, upload(&b, png([255, 255, 255], 32, 32))).await.0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        call(st, upload(&a, b"not an image".to_vec())).await.0,
        StatusCode::BAD_REQUEST
    );
    let big = vec![0u8; 6 * 1024 * 1024];
    assert!(call(st, upload(&a, big)).await.0.is_client_error());
    assert_eq!(
        call(st, upload(&a, png([255, 255, 255], 1500, 1200)))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    let d = json_ok(st, "GET", &format!("/api/v1/playlists/{pid}"), &a, None).await;
    let cid = d["playlist"]["cover_id"].as_str().unwrap().to_string();
    let orig = image::open(st.config.covers_dir().join(format!("{cid}.jpg"))).unwrap();
    assert_eq!((orig.width(), orig.height()), (1024, 819));
    let (s, _, body) = call(st, req("GET", &cover, Some(&a), None)).await;
    assert_eq!(s, StatusCode::OK);
    assert!(
        image::load_from_memory(&body)
            .unwrap()
            .to_rgb8()
            .get_pixel(5, 5)
            .0[2]
            > 200,
        "white custom cover"
    );
    assert_eq!(
        status(
            st,
            "DELETE",
            &format!("/api/v1/playlists/{pid}/cover"),
            &a,
            None
        )
        .await,
        StatusCode::NO_CONTENT
    );
    let d = json_ok(st, "GET", &format!("/api/v1/playlists/{pid}"), &a, None).await;
    assert!(d["playlist"]["cover_id"].is_null());

    // Fewer than 4 albums: the first album cover.
    let p2 = json_ok(
        st,
        "POST",
        "/api/v1/playlists",
        &a,
        Some(json!({"name": "One"})),
    )
    .await;
    let empty = format!("/api/v1/playlists/{}/cover", p2["id"]);
    assert_eq!(
        status(st, "GET", &empty, &a, None).await,
        StatusCode::NOT_FOUND
    );
    json_ok(st, "GET", "/api/v1/me", &a, None).await;
    assert_eq!(
        status(
            st,
            "POST",
            &format!("/api/v1/playlists/{}/tracks", p2["id"]),
            &a,
            Some(json!({"track_ids": [3]}))
        )
        .await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(status(st, "GET", &empty, &a, None).await, StatusCode::OK);
}

/// Multipart upload of `data` to a playlist's cover (`field` names the form field).
fn cover_upload(
    pid: i64,
    token: &str,
    field: &str,
    filename: Option<&str>,
    data: &[u8],
) -> Request<Body> {
    let disposition = match filename {
        Some(f) => format!("form-data; name=\"{field}\"; filename=\"{f}\""),
        None => format!("form-data; name=\"{field}\""),
    };
    let mut body = format!("--XB\r\nContent-Disposition: {disposition}\r\n\r\n").into_bytes();
    body.extend(data);
    body.extend(b"\r\n--XB--\r\n");
    Request::post(format!("/api/v1/playlists/{pid}/cover"))
        .header(header::AUTHORIZATION, format!("Bearer {token}"))
        .header(header::CONTENT_TYPE, "multipart/form-data; boundary=XB")
        .body(Body::from(body))
        .unwrap()
}

fn webp(color: [u8; 3], w: u32, h: u32) -> Vec<u8> {
    let img = image::RgbImage::from_pixel(w, h, image::Rgb(color));
    let mut out = std::io::Cursor::new(Vec::new());
    img.write_to(&mut out, image::ImageFormat::WebP).unwrap();
    out.into_inner()
}

#[tokio::test(flavor = "multi_thread")]
async fn playlist_description_is_owner_only() {
    let c = setup().await;
    let st = &c.st;
    let (_, a) = user(st, "alice").await;
    let (_, b) = user(st, "bob").await;
    let (_, carol) = user(st, "carol").await;

    // Trimmed on create, returned by create, list and get.
    let p = json_ok(
        st,
        "POST",
        "/api/v1/playlists",
        &a,
        Some(json!({"name": "Night", "description": "  Slow songs for late drives  "})),
    )
    .await;
    assert_eq!(p["description"], "Slow songs for late drives");
    let pid = p["id"].as_i64().unwrap();
    let url = format!("/api/v1/playlists/{pid}");
    let list = json_ok(st, "GET", "/api/v1/playlists", &a, None).await;
    assert_eq!(list[0]["description"], "Slow songs for late drives");
    let d = json_ok(st, "GET", &url, &a, None).await;
    assert_eq!(d["playlist"]["description"], "Slow songs for late drives");

    // No description: null. Blank on create is none too.
    let plain = json_ok(
        st,
        "POST",
        "/api/v1/playlists",
        &a,
        Some(json!({"name": "Plain", "description": "   "})),
    )
    .await;
    assert!(plain["description"].is_null());

    // 300 characters (not bytes) is the limit, on create and update.
    let long = "é".repeat(300);
    let p = json_ok(st, "PATCH", &url, &a, Some(json!({ "description": long }))).await;
    assert_eq!(p["description"].as_str().unwrap().chars().count(), 300);
    let too_long = "a".repeat(301);
    assert_eq!(
        status(
            st,
            "PATCH",
            &url,
            &a,
            Some(json!({ "description": too_long }))
        )
        .await,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        status(
            st,
            "POST",
            "/api/v1/playlists",
            &a,
            Some(json!({"name": "Long", "description": too_long}))
        )
        .await,
        StatusCode::BAD_REQUEST
    );

    // Other fields leave it alone; an empty string clears it.
    json_ok(
        st,
        "PATCH",
        &url,
        &a,
        Some(json!({"description": "Road trip"})),
    )
    .await;
    let p = json_ok(st, "PATCH", &url, &a, Some(json!({"name": "Night drive"}))).await;
    assert_eq!(p["description"], "Road trip");
    assert_eq!(p["name"], "Night drive");

    // Only the owner edits it: a collaborator gets 403, a stranger 404 (private) or 403 (public).
    json_ok(st, "PATCH", &url, &a, Some(json!({"collaborative": true}))).await;
    assert_eq!(
        status(
            st,
            "POST",
            &format!("{url}/collaborators"),
            &a,
            Some(json!({"username": "bob"}))
        )
        .await,
        StatusCode::NO_CONTENT
    );
    let hijack = Some(json!({"description": "mine now"}));
    assert_eq!(
        status(st, "PATCH", &url, &b, hijack.clone()).await,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        status(st, "PATCH", &url, &carol, hijack.clone()).await,
        StatusCode::NOT_FOUND
    );
    sqlx::query("UPDATE playlists SET public = 1")
        .execute(&st.db)
        .await
        .unwrap();
    assert_eq!(
        status(st, "PATCH", &url, &carol, hijack).await,
        StatusCode::FORBIDDEN
    );
    // The collaborator still reads it.
    let d = json_ok(st, "GET", &url, &b, None).await;
    assert_eq!(d["playlist"]["description"], "Road trip");

    let p = json_ok(st, "PATCH", &url, &a, Some(json!({"description": ""}))).await;
    assert!(p["description"].is_null());
}

#[tokio::test(flavor = "multi_thread")]
async fn playlist_cover_upload_rules() {
    let c = setup().await;
    let st = &c.st;
    let (_, a) = user(st, "alice").await;
    let (_, b) = user(st, "bob").await;
    let (_, carol) = user(st, "carol").await;
    let p = json_ok(
        st,
        "POST",
        "/api/v1/playlists",
        &a,
        Some(json!({"name": "Covers", "collaborative": true})),
    )
    .await;
    let pid = p["id"].as_i64().unwrap();
    let url = format!("/api/v1/playlists/{pid}");
    assert_eq!(
        status(
            st,
            "POST",
            &format!("{url}/collaborators"),
            &a,
            Some(json!({"username": "bob"}))
        )
        .await,
        StatusCode::NO_CONTENT
    );
    let cover_of = |v: &Value| v["playlist"]["cover_id"].as_str().map(str::to_string);

    // Only the owner: collaborator 403, stranger 404, no token 401.
    let red = png([220, 30, 30], 64, 64);
    assert_eq!(
        call(st, cover_upload(pid, &b, "file", Some("c.png"), &red))
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        call(st, cover_upload(pid, &carol, "file", Some("c.png"), &red))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    let mut anon = cover_upload(pid, &a, "file", Some("c.png"), &red);
    anon.headers_mut().remove(header::AUTHORIZATION);
    assert_eq!(call(st, anon).await.0, StatusCode::UNAUTHORIZED);

    // Bad uploads are refused and leave no cover behind.
    let gif = b"GIF89a\x10\x00\x10\x00\x80\x00\x00\xff\xff\xff\x00\x00\x00!\xf9\x04\x00\x00\x00\x00\x00,\x00\x00\x00\x00\x10\x00\x10\x00\x00\x02\x02D\x01\x00;";
    let mut truncated = png([10, 200, 10], 64, 64);
    truncated.truncate(truncated.len() / 2);
    let mut fake_webp = b"RIFF\x24\x00\x00\x00WEBPVP8 ".to_vec();
    fake_webp.extend([0u8; 32]);
    for (what, data) in [
        ("text", b"definitely not an image".to_vec()),
        ("gif", gif.to_vec()),
        ("truncated png", truncated),
        ("corrupt webp", fake_webp),
        ("too small", png([1, 2, 3], 8, 8)),
        ("empty", Vec::new()),
    ] {
        let (s, _, body) = call(st, cover_upload(pid, &a, "file", Some("c.bin"), &data)).await;
        assert_eq!(
            s,
            StatusCode::BAD_REQUEST,
            "{what}: {}",
            String::from_utf8_lossy(&body)
        );
    }
    // A form without a file.
    assert_eq!(
        call(st, cover_upload(pid, &a, "note", None, b"hello"))
            .await
            .0,
        StatusCode::BAD_REQUEST
    );
    // Over 5 MB (a real PNG padded past the limit).
    let mut huge = png([5, 5, 5], 64, 64);
    huge.resize(5 * 1024 * 1024 + 10, 0);
    assert!(
        call(st, cover_upload(pid, &a, "file", Some("c.png"), &huge))
            .await
            .0
            .is_client_error()
    );
    assert_eq!(cover_of(&json_ok(st, "GET", &url, &a, None).await), None);

    // WebP is accepted and stored as a JPEG; the id is a content hash, so a new image is a new URL.
    assert_eq!(
        call(
            st,
            cover_upload(
                pid,
                &a,
                "file",
                Some("c.webp"),
                &webp([30, 60, 220], 300, 200)
            )
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    let first = cover_of(&json_ok(st, "GET", &url, &a, None).await).expect("cover set");
    let stored = std::fs::read(st.config.covers_dir().join(format!("{first}.jpg"))).unwrap();
    assert_eq!(
        image::guess_format(&stored).unwrap(),
        image::ImageFormat::Jpeg
    );
    let (s, h, body) = call(
        st,
        req(
            "GET",
            &format!("/api/v1/covers/{first}?size=128"),
            None,
            None,
        ),
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(h[header::CONTENT_TYPE], "image/jpeg");
    let px = image::load_from_memory(&body)
        .unwrap()
        .to_rgb8()
        .get_pixel(4, 4)
        .0;
    assert!(px[2] > 180 && px[0] < 80, "blue cover, got {px:?}");
    // The playlist list carries it too (sidebar, library grid, home).
    let list = json_ok(st, "GET", "/api/v1/playlists", &a, None).await;
    assert_eq!(list[0]["cover_id"], first.as_str());

    assert_eq!(
        call(st, cover_upload(pid, &a, "file", Some("c.png"), &red))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    let second = cover_of(&json_ok(st, "GET", &url, &b, None).await).expect("cover set");
    assert_ne!(first, second);

    // Removing it: owner only, back to none.
    assert_eq!(
        status(st, "DELETE", &format!("{url}/cover"), &b, None).await,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        status(st, "DELETE", &format!("{url}/cover"), &carol, None).await,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        status(st, "DELETE", &format!("{url}/cover"), &a, None).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(cover_of(&json_ok(st, "GET", &url, &a, None).await), None);
}

#[tokio::test(flavor = "multi_thread")]
async fn share_links() {
    let c = setup().await;
    let st = &c.st;
    library(st).await;
    let (_, a) = user(st, "alice").await;
    let (_, b) = user(st, "bob").await;
    let p = json_ok(
        st,
        "POST",
        "/api/v1/playlists",
        &a,
        Some(json!({"name": "Road <trip>"})),
    )
    .await;
    let pid = p["id"].as_i64().unwrap();
    assert_eq!(
        status(
            st,
            "POST",
            &format!("/api/v1/playlists/{pid}/tracks"),
            &a,
            Some(json!({"track_ids": [2, 6]}))
        )
        .await,
        StatusCode::NO_CONTENT
    );

    // Can't share someone else's private playlist or a missing item.
    assert_eq!(
        status(
            st,
            "POST",
            "/api/v1/shares",
            &b,
            Some(json!({"kind": "playlist", "id": pid}))
        )
        .await,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        status(
            st,
            "POST",
            "/api/v1/shares",
            &a,
            Some(json!({"kind": "album", "id": 99}))
        )
        .await,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        status(
            st,
            "POST",
            "/api/v1/shares",
            &a,
            Some(json!({"kind": "track", "id": 1, "expires_in_days": 0}))
        )
        .await,
        StatusCode::BAD_REQUEST
    );

    let s = json_ok(
        st,
        "POST",
        "/api/v1/shares",
        &a,
        Some(json!({"kind": "playlist", "id": pid, "expires_in_days": 7})),
    )
    .await;
    let token = s["token"].as_str().unwrap().to_string();
    assert_eq!(s["url"], format!("/s/{token}"));
    assert_eq!(s["title"], "Road <trip>");
    assert!(s["expires_at"].as_i64().unwrap() > crate::db::now());

    // Public page, no auth.
    let page = format!("/s/{token}");
    let (st_code, h, body) = call(st, req("GET", &page, None, None)).await;
    assert_eq!(st_code, StatusCode::OK);
    assert!(h[header::CONTENT_TYPE]
        .to_str()
        .unwrap()
        .starts_with("text/html"));
    let html = String::from_utf8(body).unwrap();
    assert!(html.contains("Song 2") && html.contains("Song 6"));
    assert!(html.contains("Road &lt;trip&gt;") && !html.contains("<trip>"));
    assert!(html.contains(&format!("/s/{token}/stream/6")));
    assert!(!html.contains("Song 1<"));

    // Stream: redirect to a fresh signed URL for shared tracks only.
    let (sc, h, _) = call(st, req("GET", &format!("/s/{token}/stream/6"), None, None)).await;
    assert_eq!(sc, StatusCode::TEMPORARY_REDIRECT);
    let loc = h[header::LOCATION].to_str().unwrap().to_string();
    assert!(
        loc.starts_with("/api/v1/stream/6?tier=normal&exp="),
        "{loc}"
    );
    let q: std::collections::HashMap<String, String> =
        form_urlencoded::parse(loc.split_once('?').unwrap().1.as_bytes())
            .into_owned()
            .collect();
    assert!(crate::stream::verify(
        &st.config.stream_key,
        6,
        Tier::Normal,
        q["exp"].parse().unwrap(),
        &q["sig"],
        crate::db::now()
    ));
    assert_eq!(
        call(st, req("GET", &format!("/s/{token}/stream/1"), None, None))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    // Cover of the shared playlist (two albums: the first album's cover).
    assert_eq!(
        call(
            st,
            req("GET", &format!("/s/{token}/cover?size=128"), None, None)
        )
        .await
        .0,
        StatusCode::OK
    );

    // Album and track shares.
    let al = json_ok(
        st,
        "POST",
        "/api/v1/shares",
        &a,
        Some(json!({"kind": "album", "id": 2})),
    )
    .await;
    let at = al["token"].as_str().unwrap();
    assert_eq!(
        call(st, req("GET", &format!("/s/{at}/stream/4"), None, None))
            .await
            .0,
        StatusCode::TEMPORARY_REDIRECT
    );
    assert_eq!(
        call(st, req("GET", &format!("/s/{at}/stream/5"), None, None))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    let tr = json_ok(
        st,
        "POST",
        "/api/v1/shares",
        &b,
        Some(json!({"kind": "track", "id": 5})),
    )
    .await;
    let tt = tr["token"].as_str().unwrap().to_string();
    assert_eq!(
        call(st, req("GET", &format!("/s/{tt}"), None, None))
            .await
            .0,
        StatusCode::OK
    );

    // Listing: mine vs all (admin).
    let mine = json_ok(st, "GET", "/api/v1/shares", &a, None).await;
    assert_eq!(mine.as_array().unwrap().len(), 2);
    let all = crate::social::list_all_shares(st).await.unwrap();
    assert_eq!(all.len(), 3);
    let viewed = all.iter().find(|s| s.token == token).unwrap();
    assert_eq!(viewed.views, 1);

    // Expired → 410 (page and stream).
    sqlx::query("UPDATE share_links SET expires_at = ? WHERE token = ?")
        .bind(crate::db::now() - 1)
        .bind(&token)
        .execute(&st.db)
        .await
        .unwrap();
    let (sc, _, body) = call(st, req("GET", &page, None, None)).await;
    assert_eq!(sc, StatusCode::GONE);
    assert!(String::from_utf8(body).unwrap().contains("expired"));
    assert_eq!(
        call(st, req("GET", &format!("/s/{token}/stream/6"), None, None))
            .await
            .0,
        StatusCode::GONE
    );

    // Revoked → 404. Only the owner (or an admin) may revoke.
    assert_eq!(
        status(st, "DELETE", &format!("/api/v1/shares/{tt}"), &a, None).await,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        status(st, "DELETE", &format!("/api/v1/shares/{tt}"), &b, None).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        call(st, req("GET", &format!("/s/{tt}"), None, None))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        call(st, req("GET", &format!("/s/{tt}/stream/5"), None, None))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert!(crate::social::revoke_share(st, at).await.unwrap());
    assert!(!crate::social::revoke_share(st, at).await.unwrap());
    assert_eq!(
        call(st, req("GET", "/s/nope", None, None)).await.0,
        StatusCode::NOT_FOUND
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn history_wrapped_and_lyrics_search() {
    let c = setup().await;
    let st = &c.st;
    library(st).await;
    let (alice, a) = user(st, "alice").await;
    let (_, b) = user(st, "bob").await;

    // History through the normal play report (device recorded).
    for (t, at) in [(1, 1_000), (3, 2_000), (5, 3_000)] {
        let r = json!({"track_id": t, "listened_ms": 150_000, "skipped": false, "played_at": at});
        assert_eq!(
            status(st, "POST", "/api/v1/plays", &a, Some(r)).await,
            StatusCode::NO_CONTENT
        );
    }
    let h = json_ok(st, "GET", "/api/v1/me/history?limit=2", &a, None).await;
    let h = h.as_array().unwrap();
    assert_eq!(h.len(), 2);
    assert_eq!(h[0]["track"]["id"], 5);
    assert_eq!(h[0]["device_name"], "alice-phone");
    assert_eq!(h[0]["listened_ms"], 150_000);
    let more = json_ok(
        st,
        "GET",
        &format!("/api/v1/me/history?before={}", h[1]["played_at"]),
        &a,
        None,
    )
    .await;
    assert_eq!(more.as_array().unwrap().len(), 1);
    assert_eq!(
        json_ok(st, "GET", "/api/v1/me/history", &b, None).await,
        json!([])
    );

    // Wrapped on fixture plays in March 2025 and one in April.
    let (mar, apr) = (
        crate::social::stats::period(2025, Some(3)).0,
        crate::social::stats::period(2025, Some(4)).0,
    );
    let day = 86_400;
    for (t, at, ms, skip) in [
        (2, mar + 10, 200_000, false),
        (2, mar + day + 10, 200_000, false),
        (2, mar + day + 20, 100_000, false),
        (4, mar + 5 * day, 120_000, false),
        (6, mar + 5 * day + 5, 10_000, true),
        (8, mar + 6 * day, 200_000, false),
        (8, apr + 10, 200_000, false),
    ] {
        play(st, alice, t, at, ms, skip).await;
    }
    let w = json_ok(st, "GET", "/api/v1/me/wrapped?year=2025&month=3", &a, None).await;
    let w: Wrapped = serde_json::from_value(w).unwrap();
    assert_eq!(w.total_plays, 5);
    assert_eq!(w.minutes_listened, 830_000 / 60_000);
    assert_eq!(w.days_active, 4);
    assert_eq!(w.distinct_tracks, 3);
    assert_eq!(w.distinct_artists, 2);
    assert_eq!(w.top_tracks[0].track.id, 2);
    assert_eq!(w.top_tracks[0].plays, 3);
    assert_eq!(w.top_tracks.len(), 3, "skipped-only track excluded");
    assert_eq!(w.top_artists[0].name, "Alpha");
    assert_eq!(w.top_artists[0].plays, 4);
    assert_eq!(w.top_artists[1].plays, 1);
    assert_eq!(w.top_genres[0].genre, "Jazz");
    assert_eq!(w.top_genres[0].plays, 5);
    let y = json_ok(st, "GET", "/api/v1/me/wrapped?year=2025", &a, None).await;
    assert_eq!(y["total_plays"], 6);
    assert_eq!(y["top_tracks"][0]["track"]["id"], 2);
    assert_eq!(y["top_tracks"][1]["track"]["id"], 8);
    assert_eq!(
        status(st, "GET", "/api/v1/me/wrapped?year=2025&month=13", &a, None).await,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        json_ok(st, "GET", "/api/v1/me/wrapped?year=2025", &b, None).await["total_plays"],
        0
    );

    // Search inside lyrics: embedded and cached (LRCLIB / sidecar) lyrics.
    sqlx::query("UPDATE tracks SET lyrics = '[00:01.00]walking on sunshine' WHERE id = 1")
        .execute(&st.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO lyrics_cache(track_id, lyrics, source, fetched_at) VALUES (4, '[00:05.00]dancing in the moonlight', 'lrclib', 0)")
        .execute(&st.db).await.unwrap();
    let r = json_ok(st, "GET", "/api/v1/search/lyrics?q=moonlig", &a, None).await;
    assert_eq!(r[0]["track"]["id"], 4);
    assert!(
        r[0]["snippet"].as_str().unwrap().contains("[moonlig]"),
        "{r}"
    );
    assert!(!r[0]["snippet"].as_str().unwrap().contains("00:05"));
    let r = json_ok(st, "GET", "/api/v1/search/lyrics?q=sunshine", &a, None).await;
    assert_eq!(r[0]["track"]["id"], 1);
    // Title matches don't count as lyrics hits; the grouped search still finds lyrics.
    assert_eq!(
        json_ok(st, "GET", "/api/v1/search/lyrics?q=Song", &a, None).await,
        json!([])
    );
    let s = json_ok(st, "GET", "/api/v1/search?q=moonlight", &a, None).await;
    assert_eq!(s["tracks"][0]["id"], 4);
    // A track update keeps the cached lyrics indexed.
    sqlx::query("UPDATE tracks SET title = 'Renamed' WHERE id = 4")
        .execute(&st.db)
        .await
        .unwrap();
    assert_eq!(
        json_ok(st, "GET", "/api/v1/search/lyrics?q=moonlight", &a, None).await[0]["track"]["id"],
        4
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn friend_activity_privacy() {
    let c = setup().await;
    let st = &c.st;
    library(st).await;
    let (_, a) = user(st, "alice").await;
    let (bob, b) = user(st, "bob").await;
    let (carol, c_tok) = user(st, "carol").await;
    let now = crate::db::now();
    play(st, bob, 3, now - 60, 100_000, false).await;
    play(st, carol, 5, now - 30, 100_000, false).await;
    // Alice and Bob are friends; Carol shares too but isn't a friend of Alice's.
    befriend(st, &a, &b, "bob").await;
    json_ok(
        st,
        "PUT",
        "/api/v1/me/privacy",
        &c_tok,
        Some(json!({"share_activity": true})),
    )
    .await;

    // Not opted in → 403, default off.
    assert_eq!(
        json_ok(st, "GET", "/api/v1/me/privacy", &a, None).await["share_activity"],
        false
    );
    assert_eq!(
        status(st, "GET", "/api/v1/friends/activity", &a, None).await,
        StatusCode::FORBIDDEN
    );
    json_ok(
        st,
        "PUT",
        "/api/v1/me/privacy",
        &a,
        Some(json!({"share_activity": true})),
    )
    .await;
    // Bob hasn't opted in; Carol has but isn't Alice's friend: nothing visible.
    assert_eq!(
        json_ok(st, "GET", "/api/v1/friends/activity", &a, None).await,
        json!([])
    );
    json_ok(
        st,
        "PUT",
        "/api/v1/me/privacy",
        &b,
        Some(json!({"share_activity": true})),
    )
    .await;
    let act = json_ok(st, "GET", "/api/v1/friends/activity", &a, None).await;
    assert_eq!(act.as_array().unwrap().len(), 1);
    assert_eq!(act[0]["username"], "bob");
    assert_eq!(act[0]["track"]["id"], 3);
    assert_eq!(act[0]["playing_now"], false);
    // Bob sees nothing (Alice has no recent plays); old plays are not "activity".
    assert_eq!(
        json_ok(st, "GET", "/api/v1/friends/activity", &b, None).await,
        json!([])
    );
    sqlx::query("UPDATE plays SET played_at = ? WHERE user_id = ?")
        .bind(now - 3600)
        .bind(bob)
        .execute(&st.db)
        .await
        .unwrap();
    assert_eq!(
        json_ok(st, "GET", "/api/v1/friends/activity", &a, None).await,
        json!([])
    );
    // Opting out hides again.
    sqlx::query("UPDATE plays SET played_at = ? WHERE user_id = ?")
        .bind(now - 10)
        .bind(bob)
        .execute(&st.db)
        .await
        .unwrap();
    json_ok(
        st,
        "PUT",
        "/api/v1/me/privacy",
        &b,
        Some(json!({"share_activity": false})),
    )
    .await;
    assert_eq!(
        json_ok(st, "GET", "/api/v1/friends/activity", &a, None).await,
        json!([])
    );
    assert_eq!(
        status(st, "GET", "/api/v1/friends/activity", &b, None).await,
        StatusCode::FORBIDDEN
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn friend_requests() {
    use axum::extract::ws::Message;
    let c = setup().await;
    let st = &c.st;
    library(st).await;
    let (alice, a) = user(st, "alice").await;
    let (bob, b) = user(st, "bob").await;
    let (carol, cc) = user(st, "carol").await;
    let send = |tok: &str, name: &str| {
        let tok = tok.to_string();
        let body = json!({ "username": name });
        async move {
            call(
                st,
                req("POST", "/api/v1/friends/requests", Some(&tok), Some(body)),
            )
            .await
        }
    };
    // Bob's device listens for pushes.
    let (tx, mut rx) = tokio::sync::mpsc::channel::<Message>(16);
    st.hub
        .device_hello(bob, "bob-dev", "Bob", "linux", 1, tx)
        .await;
    while rx.try_recv().is_ok() {}
    let next_push = |rx: &mut tokio::sync::mpsc::Receiver<Message>| match rx.try_recv() {
        Ok(Message::Text(t)) => serde_json::from_str::<Value>(&t).unwrap(),
        other => panic!("no push: {other:?}"),
    };

    // Unknown names get the same answer as an unknown playlist collaborator; yourself is refused.
    let (s, _, body) = send(&a, "nobody").await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    assert_eq!(
        serde_json::from_slice::<Value>(&body).unwrap()["error"],
        "unknown user"
    );
    assert_eq!(send(&a, "ALICE").await.0, StatusCode::BAD_REQUEST);

    // Alice asks Bob (case-insensitive name): pending on both sides, Bob gets a push.
    let (s, _, body) = send(&a, "Bob").await;
    assert_eq!(s, StatusCode::OK);
    let r: Value = serde_json::from_slice(&body).unwrap();
    assert_eq!(r["status"], "pending");
    assert_eq!(r["user"]["user_id"], bob);
    let p = next_push(&mut rx);
    assert_eq!(p["type"], "friend_update");
    assert_eq!(p["event"], "request");
    assert_eq!(p["user_id"], alice);
    assert_eq!(p["username"], "alice");
    let ov = json_ok(st, "GET", "/api/v1/friends", &a, None).await;
    assert_eq!(ov["outgoing"][0]["username"], "bob");
    assert_eq!(ov["friends"], json!([]));
    let ov = json_ok(st, "GET", "/api/v1/friends", &b, None).await;
    assert_eq!(ov["incoming"][0]["user_id"], alice);
    assert_eq!(ov["outgoing"], json!([]));
    // Asking again changes nothing.
    assert_eq!(send(&a, "bob").await.0, StatusCode::OK);
    assert_eq!(
        json_ok(st, "GET", "/api/v1/friends", &b, None).await["incoming"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    while rx.try_recv().is_ok() {}

    // Not friends yet: no activity either way, even with sharing on.
    for t in [&a, &b] {
        json_ok(
            st,
            "PUT",
            "/api/v1/me/privacy",
            t,
            Some(json!({"share_activity": true})),
        )
        .await;
    }
    play(st, alice, 2, crate::db::now() - 10, 100_000, false).await;
    assert_eq!(
        json_ok(st, "GET", "/api/v1/friends/activity", &b, None).await,
        json!([])
    );

    // Only the addressee can accept; accepting makes them friends both ways.
    let accept = format!("/api/v1/friends/requests/{alice}/accept");
    assert_eq!(
        status(
            st,
            "POST",
            &format!("/api/v1/friends/requests/{bob}/accept"),
            &a,
            None
        )
        .await,
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        status(st, "POST", &accept, &b, None).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        status(st, "POST", &accept, &b, None).await,
        StatusCode::NOT_FOUND
    );
    assert_eq!(next_push(&mut rx)["event"], "changed");
    let ov = json_ok(st, "GET", "/api/v1/friends", &a, None).await;
    assert_eq!(ov["friends"][0]["username"], "bob");
    assert_eq!(ov["outgoing"], json!([]));
    assert_eq!(
        json_ok(st, "GET", "/api/v1/friends", &b, None).await["friends"][0]["user_id"],
        alice
    );
    let act = json_ok(st, "GET", "/api/v1/friends/activity", &b, None).await;
    assert_eq!(act[0]["username"], "alice");

    // Unfriend (either side): activity is gone again; Bob gets a push.
    assert_eq!(
        status(st, "DELETE", &format!("/api/v1/friends/{bob}"), &a, None).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(next_push(&mut rx)["event"], "changed");
    assert_eq!(
        json_ok(st, "GET", "/api/v1/friends/activity", &b, None).await,
        json!([])
    );
    assert_eq!(
        status(st, "DELETE", &format!("/api/v1/friends/{bob}"), &a, None).await,
        StatusCode::NOT_FOUND
    );

    // Cancel: the request disappears for Bob too.
    send(&a, "bob").await;
    let _ = next_push(&mut rx);
    assert_eq!(
        status(
            st,
            "DELETE",
            &format!("/api/v1/friends/requests/{bob}"),
            &a,
            None
        )
        .await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(next_push(&mut rx)["event"], "changed");
    assert_eq!(
        json_ok(st, "GET", "/api/v1/friends", &b, None).await["incoming"],
        json!([])
    );

    // Decline: Alice's request goes away and can't be sent again for a while; Bob can still ask her.
    send(&a, "bob").await;
    assert_eq!(
        status(
            st,
            "POST",
            &format!("/api/v1/friends/requests/{alice}/decline"),
            &b,
            None
        )
        .await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        json_ok(st, "GET", "/api/v1/friends", &a, None).await["outgoing"],
        json!([])
    );
    assert_eq!(send(&a, "bob").await.0, StatusCode::BAD_REQUEST);
    sqlx::query("UPDATE friendships SET updated_at = updated_at - ?")
        .bind(super::friends::DECLINE_COOLDOWN + 1)
        .execute(&st.db)
        .await
        .unwrap();
    let (s, _, body) = send(&a, "bob").await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(
        serde_json::from_slice::<Value>(&body).unwrap()["status"],
        "pending"
    );

    // Asking someone who already asked you accepts their request.
    let (s, _, body) = send(&b, "alice").await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(
        serde_json::from_slice::<Value>(&body).unwrap()["status"],
        "accepted"
    );
    assert_eq!(
        json_ok(st, "GET", "/api/v1/friends", &a, None).await["friends"][0]["username"],
        "bob"
    );

    // Pending requests are capped per sender.
    sqlx::query("DELETE FROM friendships")
        .execute(&st.db)
        .await
        .unwrap();
    let mut ids = Vec::new();
    for i in 0..super::friends::MAX_PENDING_OUT {
        let id = crate::auth::create_user(st, &format!("fan{i}"), "password1", Role::User)
            .await
            .unwrap();
        ids.push(id);
    }
    for id in &ids {
        sqlx::query(
            "INSERT INTO friendships(requester_id, addressee_id, status, created_at, updated_at) VALUES (?, ?, 'pending', 1, 1)",
        )
        .bind(carol)
        .bind(id)
        .execute(&st.db)
        .await
        .unwrap();
    }
    assert_eq!(send(&cc, "alice").await.0, StatusCode::BAD_REQUEST);

    // And rate-limited: ten new requests a minute.
    sqlx::query("DELETE FROM friendships")
        .execute(&st.db)
        .await
        .unwrap();
    let mut codes = Vec::new();
    for i in 0..12 {
        codes.push(send(&cc, &format!("fan{i}")).await.0);
    }
    assert!(codes.contains(&StatusCode::TOO_MANY_REQUESTS), "{codes:?}");
}

/// `from` asks `to_name` to be friends and `to` accepts.
async fn befriend(st: &AppState, from: &str, to: &str, to_name: &str) {
    let r = json_ok(
        st,
        "POST",
        "/api/v1/friends/requests",
        from,
        Some(json!({ "username": to_name })),
    )
    .await;
    assert_eq!(r["status"], "pending");
    let incoming = json_ok(st, "GET", "/api/v1/friends", to, None).await;
    let uri = format!(
        "/api/v1/friends/requests/{}/accept",
        incoming["incoming"][0]["user_id"]
    );
    assert_eq!(
        status(st, "POST", &uri, to, None).await,
        StatusCode::NO_CONTENT
    );
}

/// Mock ListenBrainz / Last.fm on 127.0.0.1:0: records (path, authorization, body); fails the
/// first `fail` requests with 503.
#[derive(Clone, Default)]
struct Mock {
    seen: Arc<Mutex<Vec<(String, String, String)>>>,
    fail: Arc<std::sync::atomic::AtomicUsize>,
}

async fn mock_server() -> (Mock, String) {
    use axum::response::IntoResponse;
    let m = Mock::default();
    let mm = m.clone();
    let app = axum::Router::new().fallback(move |r: Request<Body>| {
        let m = mm.clone();
        async move {
            let path = r.uri().path().to_string();
            let auth = r
                .headers()
                .get(header::AUTHORIZATION)
                .map(|v| v.to_str().unwrap().to_string())
                .unwrap_or_default();
            let body = String::from_utf8(
                axum::body::to_bytes(r.into_body(), usize::MAX)
                    .await
                    .unwrap()
                    .to_vec(),
            )
            .unwrap();
            m.seen.lock().unwrap().push((path, auth, body.clone()));
            let f = &m.fail;
            if f.load(std::sync::atomic::Ordering::SeqCst) > 0 {
                f.fetch_sub(1, std::sync::atomic::Ordering::SeqCst);
                return (StatusCode::SERVICE_UNAVAILABLE, "down").into_response();
            }
            if body.contains("method=auth.getSession") {
                return axum::Json(
                    json!({"session": {"name": "lfuser", "key": "SESSIONKEY", "subscriber": 0}}),
                )
                .into_response();
            }
            axum::Json(json!({"status": "ok"})).into_response()
        }
    });
    let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = l.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(l, app).await.unwrap() });
    (m, format!("http://{addr}"))
}

async fn wait_for(m: &Mock, n: usize) -> Vec<(String, String, String)> {
    for _ in 0..100 {
        if m.seen.lock().unwrap().len() >= n {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    m.seen.lock().unwrap().clone()
}

#[tokio::test(flavor = "multi_thread")]
async fn scrobbling_with_retries() {
    let c = setup().await;
    let st = &c.st;
    library(st).await;
    let (mock, base) = mock_server().await;
    st.social
        .set_config(crate::social::scrobble::ScrobbleConfig {
            listenbrainz_url: base.clone(),
            lastfm_url: format!("{base}/2.0/"),
            lastfm_auth_url: "https://last.example/auth/".into(),
        });
    let (alice, a) = user(st, "alice").await;

    let s = json_ok(
        st,
        "PUT",
        "/api/v1/me/scrobble",
        &a,
        Some(json!({"listenbrainz_token": "lb-tok"})),
    )
    .await;
    assert_eq!(
        s,
        json!({"listenbrainz": true, "lastfm": false, "lastfm_available": false, "pending": 0})
    );
    assert_eq!(
        status(
            st,
            "PUT",
            "/api/v1/me/scrobble",
            &a,
            Some(json!({"lastfm_session_key": "x"}))
        )
        .await,
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        status(st, "GET", "/api/v1/me/lastfm/auth-url", &a, None).await,
        StatusCode::BAD_REQUEST
    );

    // Too short a listen: nothing queued.
    let r = json!({"track_id": 1, "listened_ms": 60_000, "skipped": true, "played_at": 0});
    assert_eq!(
        status(st, "POST", "/api/v1/plays", &a, Some(r)).await,
        StatusCode::NO_CONTENT
    );
    // Qualifying listen → ListenBrainz submit-listens.
    let r = json!({"track_id": 3, "listened_ms": 120_000, "skipped": false, "played_at": 1_700_000_000});
    assert_eq!(
        status(st, "POST", "/api/v1/plays", &a, Some(r)).await,
        StatusCode::NO_CONTENT
    );
    let seen = wait_for(&mock, 1).await;
    assert_eq!(seen.len(), 1);
    let (path, auth, body) = &seen[0];
    assert_eq!(path, "/1/submit-listens");
    assert_eq!(auth, "Token lb-tok");
    let v: Value = serde_json::from_str(body).unwrap();
    assert_eq!(v["listen_type"], "single");
    assert_eq!(v["payload"][0]["listened_at"], 1_700_000_000);
    assert_eq!(v["payload"][0]["track_metadata"]["track_name"], "Song 3");
    assert_eq!(v["payload"][0]["track_metadata"]["artist_name"], "Alpha");
    for _ in 0..50 {
        let n: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM plays WHERE scrobbled = 1")
            .fetch_one(&st.db)
            .await
            .unwrap();
        if n == 1 {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    let n: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM plays WHERE scrobbled = 1")
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(n, 1);

    // Service down: kept in the queue with backoff, sent on a later pass.
    mock.fail.store(1, std::sync::atomic::Ordering::SeqCst);
    let r = json!({"track_id": 5, "listened_ms": 200_000, "skipped": false, "played_at": 1_700_000_500});
    assert_eq!(
        status(st, "POST", "/api/v1/plays", &a, Some(r)).await,
        StatusCode::NO_CONTENT
    );
    wait_for(&mock, 2).await;
    let mut row: Option<(i64, i64)> = None;
    for _ in 0..50 {
        row = sqlx::query_as("SELECT attempts, next_try_at FROM scrobble_queue WHERE user_id = ?")
            .bind(alice)
            .fetch_optional(&st.db)
            .await
            .unwrap();
        if row.is_some_and(|r| r.0 == 1) {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    let (attempts, next) = row.unwrap();
    assert_eq!(attempts, 1);
    assert!(next > crate::db::now() + 60);
    assert_eq!(
        json_ok(st, "GET", "/api/v1/me/scrobble", &a, None).await["pending"],
        1
    );
    sqlx::query("UPDATE scrobble_queue SET next_try_at = 0")
        .execute(&st.db)
        .await
        .unwrap();
    crate::social::scrobble::process_due(st).await.unwrap();
    let seen = wait_for(&mock, 3).await;
    assert_eq!(seen.len(), 3);
    assert!(seen[2].2.contains("Song 5"));
    let left: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM scrobble_queue")
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(left, 0);

    // Last.fm: keys set in the admin settings (read at use time, no restart), then the auth
    // flow (auth.getSession signed) and track.scrobble with the session key.
    crate::db::set_setting(&st.db, crate::integrations::KEY_LASTFM_KEY, "KEY")
        .await
        .unwrap();
    crate::db::set_setting(&st.db, crate::integrations::KEY_LASTFM_SECRET, "SECRET")
        .await
        .unwrap();
    let u = json_ok(
        st,
        "GET",
        "/api/v1/me/lastfm/auth-url?cb=mesic%3A%2F%2Flastfm",
        &a,
        None,
    )
    .await;
    assert_eq!(
        u["url"],
        "https://last.example/auth/?api_key=KEY&cb=mesic%3A%2F%2Flastfm"
    );
    let l = json_ok(st, "GET", "/api/v1/me/lastfm/callback?token=TOK", &a, None).await;
    assert_eq!(l["name"], "lfuser");
    let seen = wait_for(&mock, 4).await;
    let form: std::collections::HashMap<String, String> =
        form_urlencoded::parse(seen[3].2.as_bytes())
            .into_owned()
            .collect();
    assert_eq!(form["method"], "auth.getSession");
    assert_eq!(form["format"], "json");
    assert_eq!(
        form["api_sig"],
        crate::social::scrobble::lastfm_sig(
            &[
                ("api_key", "KEY"),
                ("method", "auth.getSession"),
                ("token", "TOK")
            ],
            "SECRET"
        )
    );
    let s = json_ok(st, "GET", "/api/v1/me/scrobble", &a, None).await;
    assert_eq!(s["lastfm"], true);
    // Unlinking ListenBrainz: only Last.fm gets the next scrobble.
    json_ok(
        st,
        "PUT",
        "/api/v1/me/scrobble",
        &a,
        Some(json!({"listenbrainz_token": ""})),
    )
    .await;
    let r = json!({"track_id": 7, "listened_ms": 250_000, "skipped": false, "played_at": crate::db::now() - 300});
    assert_eq!(
        status(st, "POST", "/api/v1/plays", &a, Some(r)).await,
        StatusCode::NO_CONTENT
    );
    let seen = wait_for(&mock, 5).await;
    assert_eq!(seen.len(), 5);
    let form: std::collections::HashMap<String, String> =
        form_urlencoded::parse(seen[4].2.as_bytes())
            .into_owned()
            .collect();
    assert_eq!(seen[4].0, "/2.0/");
    assert_eq!(form["method"], "track.scrobble");
    assert_eq!(form["sk"], "SESSIONKEY");
    assert_eq!(form["track"], "Song 7");
    assert_eq!(form["duration"], "200");
    let pairs: Vec<(&str, &str)> = form
        .iter()
        .filter(|(k, _)| *k != "api_sig")
        .map(|(k, v)| (k.as_str(), v.as_str()))
        .collect();
    assert_eq!(
        form["api_sig"],
        crate::social::scrobble::lastfm_sig(&pairs, "SECRET")
    );
}

// A Subsonic client's scrobble goes to the user's linked services too.
#[tokio::test(flavor = "multi_thread")]
async fn subsonic_scrobble_is_forwarded() {
    let c = setup().await;
    let st = &c.st;
    library(st).await;
    let (mock, base) = mock_server().await;
    st.social
        .set_config(crate::social::scrobble::ScrobbleConfig {
            listenbrainz_url: base.clone(),
            lastfm_url: format!("{base}/2.0/"),
            lastfm_auth_url: "https://last.example/auth/".into(),
        });
    let (alice, a) = user(st, "alice").await;
    let rest = |q: String| async move {
        let (s, _, b) = call(
            st,
            Request::get(format!("/rest/scrobble?u=alice&p=password1&f=json&{q}"))
                .body(Body::empty())
                .unwrap(),
        )
        .await;
        assert_eq!(s, StatusCode::OK);
        let v: Value = serde_json::from_slice(&b).unwrap();
        assert_eq!(v["subsonic-response"]["status"], "ok", "{v}");
    };
    // No token linked yet: the play is recorded, nothing queued.
    rest("id=tr-2".into()).await;
    let queued: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM scrobble_queue")
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(queued, 0);

    json_ok(
        st,
        "PUT",
        "/api/v1/me/scrobble",
        &a,
        Some(json!({"listenbrainz_token": "lb-tok"})),
    )
    .await;
    // "Now playing" notifications are not scrobbles.
    rest("id=tr-3&submission=false".into()).await;
    rest("id=tr-3&time=1700000000000".into()).await;
    let seen = wait_for(&mock, 1).await;
    assert_eq!(seen.len(), 1, "{seen:?}");
    let (path, auth, body) = &seen[0];
    assert_eq!(path, "/1/submit-listens");
    assert_eq!(auth, "Token lb-tok");
    let v: Value = serde_json::from_str(body).unwrap();
    assert_eq!(v["payload"][0]["listened_at"], 1_700_000_000);
    assert_eq!(v["payload"][0]["track_metadata"]["track_name"], "Song 3");
    let plays: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM plays WHERE user_id = ?")
        .bind(alice)
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(plays, 2);
}

/// A collaborator's playlist link dies when they lose access; the playlist owner sees and
/// revokes links to their playlist.
#[tokio::test(flavor = "multi_thread")]
async fn collaborator_share_follows_access_and_owner_can_revoke() {
    let c = setup().await;
    let st = &c.st;
    library(st).await;
    let (_, a) = user(st, "alice").await;
    let (bob_id, b) = user(st, "bob").await;
    let p = json_ok(
        st,
        "POST",
        "/api/v1/playlists",
        &a,
        Some(json!({"name": "Mix", "collaborative": true})),
    )
    .await;
    let pid = p["id"].as_i64().unwrap();
    let collab = format!("/api/v1/playlists/{pid}/collaborators");
    assert_eq!(
        status(st, "POST", &collab, &a, Some(json!({"username": "bob"}))).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        status(
            st,
            "POST",
            &format!("/api/v1/playlists/{pid}/tracks"),
            &b,
            Some(json!({"track_ids": [1, 2]}))
        )
        .await,
        StatusCode::NO_CONTENT
    );
    let link = |who: &str| {
        let who = who.to_string();
        async move {
            json_ok(
                st,
                "POST",
                "/api/v1/shares",
                &who,
                Some(json!({"kind": "playlist", "id": pid})),
            )
            .await["token"]
                .as_str()
                .unwrap()
                .to_string()
        }
    };
    let t1 = link(&b).await;
    let t2 = link(&b).await;
    let page = |t: &str| call(st, req("GET", &format!("/s/{t}"), None, None));
    assert_eq!(page(&t1).await.0, StatusCode::OK);

    // The owner lists bob's links to her playlist and revokes one.
    let mine = json_ok(st, "GET", "/api/v1/shares", &a, None).await;
    let toks: Vec<&str> = mine
        .as_array()
        .unwrap()
        .iter()
        .map(|s| s["token"].as_str().unwrap())
        .collect();
    assert!(toks.contains(&t1.as_str()) && toks.contains(&t2.as_str()));
    assert_eq!(
        status(st, "DELETE", &format!("/api/v1/shares/{t1}"), &a, None).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(page(&t1).await.0, StatusCode::NOT_FOUND);

    // Removing bob ends his remaining link (page and streams).
    assert_eq!(page(&t2).await.0, StatusCode::OK);
    assert_eq!(
        status(st, "DELETE", &format!("{collab}/{bob_id}"), &a, None).await,
        StatusCode::NO_CONTENT
    );
    assert_eq!(page(&t2).await.0, StatusCode::NOT_FOUND);
    assert_eq!(
        call(st, req("GET", &format!("/s/{t2}/stream/1"), None, None))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
}

/// A shared smart playlist with random order: any track matching the rules streams, even when
/// this request's random sample differs from the page's.
#[tokio::test(flavor = "multi_thread")]
async fn shared_random_smart_playlist_streams_matching_tracks() {
    let c = setup().await;
    let st = &c.st;
    library(st).await;
    let (_, a) = user(st, "alice").await;
    let rules = json!({"sort": "random", "limit": 1, "rules": [{"field": "genre", "op": "eq", "value": "Rock"}]});
    let p = json_ok(
        st,
        "POST",
        "/api/v1/playlists",
        &a,
        Some(json!({"name": "Shuffle", "smart_rules": rules})),
    )
    .await;
    let pid = p["id"].as_i64().unwrap();
    let t = json_ok(
        st,
        "POST",
        "/api/v1/shares",
        &a,
        Some(json!({"kind": "playlist", "id": pid})),
    )
    .await["token"]
        .as_str()
        .unwrap()
        .to_string();
    // Odd ids are Rock: all stream; even ids don't match the rules.
    for id in [1, 3, 5, 7] {
        let (s, _, _) = call(st, req("GET", &format!("/s/{t}/stream/{id}"), None, None)).await;
        assert_eq!(s, StatusCode::TEMPORARY_REDIRECT, "track {id}");
    }
    for id in [2, 4] {
        let (s, _, _) = call(st, req("GET", &format!("/s/{t}/stream/{id}"), None, None)).await;
        assert_eq!(s, StatusCode::NOT_FOUND, "track {id}");
    }
}
