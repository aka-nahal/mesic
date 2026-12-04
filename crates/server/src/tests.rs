//! HTTP-level tests (auth, range streaming, scanner).
use crate::config::Config;
use crate::state::AppState;
use axum::body::Body;
use axum::http::{header, Request, StatusCode};
use mesic_core::{Role, Tier, TokenPair};
use std::path::Path;
use std::process::Command;
use tower::ServiceExt;

async fn setup() -> (tempfile::TempDir, AppState) {
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config::for_test(dir.path());
    std::fs::create_dir_all(&cfg.data_dir).unwrap();
    std::fs::create_dir_all(&cfg.music_dir).unwrap();
    let db = crate::db::open(&cfg.data_dir.join("t.db")).await.unwrap();
    (dir, AppState::new(db, cfg))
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

fn get(uri: &str, token: Option<&str>) -> Request<Body> {
    let mut r = Request::get(uri);
    if let Some(t) = token {
        r = r.header(header::AUTHORIZATION, format!("Bearer {t}"));
    }
    r.body(Body::empty()).unwrap()
}

async fn login(st: &AppState, user: &str, pw: &str) -> (StatusCode, Option<TokenPair>) {
    let body =
        serde_json::json!({ "username": user, "password": pw, "device_name": "test" }).to_string();
    let req = Request::post("/api/v1/auth/login")
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from(body))
        .unwrap();
    let (s, _, b) = call(st, req).await;
    (s, serde_json::from_slice(&b).ok())
}

fn have_ffmpeg() -> bool {
    Command::new("ffmpeg")
        .arg("-version")
        .output()
        .is_ok_and(|o| o.status.success())
}

#[tokio::test(flavor = "multi_thread")]
async fn auth_and_admin_guard() {
    let (_d, st) = setup().await;
    crate::auth::create_user(&st, "root", "secret1", Role::Admin)
        .await
        .unwrap();
    crate::auth::create_user(&st, "bob", "secret2", Role::User)
        .await
        .unwrap();
    assert_eq!(login(&st, "bob", "wrong").await.0, StatusCode::UNAUTHORIZED);
    assert_eq!(login(&st, "nobody", "x").await.0, StatusCode::UNAUTHORIZED);
    let (s, bob) = login(&st, "bob", "secret2").await;
    assert_eq!(s, StatusCode::OK);
    let bob = bob.unwrap();
    assert!(bob.device_id.is_some());
    let (_, root) = login(&st, "root", "secret1").await;
    let root = root.unwrap();

    assert_eq!(
        call(&st, get("/api/v1/admin/ping", None)).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        call(&st, get("/api/v1/admin/ping", Some(&bob.access_token)))
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        call(&st, get("/api/v1/admin/ping", Some(&root.access_token)))
            .await
            .0,
        StatusCode::OK
    );
    assert_eq!(
        call(&st, get("/api/v1/me", Some("garbage"))).await.0,
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        call(&st, get("/api/v1/me", Some(&bob.access_token)))
            .await
            .0,
        StatusCode::OK
    );

    // Refresh rotates: the old refresh token stops working.
    let r = crate::auth::refresh(&st, &bob.refresh_token).await.unwrap();
    assert!(crate::auth::refresh(&st, &bob.refresh_token).await.is_err());
    assert!(crate::auth::refresh(&st, &r.refresh_token).await.is_ok());

    // Revoked device: its access token stops working.
    sqlx::query("UPDATE devices SET revoked = 1")
        .execute(&st.db)
        .await
        .unwrap();
    assert_eq!(
        call(&st, get("/api/v1/me", Some(&bob.access_token)))
            .await
            .0,
        StatusCode::UNAUTHORIZED
    );

    // Rate limit: 10 attempts/min per username.
    for _ in 0..10 {
        crate::auth::rate_ok(&st, "u:carol", 10);
    }
    assert_eq!(
        login(&st, "carol", "x").await.0,
        StatusCode::TOO_MANY_REQUESTS
    );

    // Admin session cookie.
    let cookie = crate::auth::create_session(&st, 1).await.unwrap();
    let token = cookie
        .to_str()
        .unwrap()
        .split(';')
        .next()
        .unwrap()
        .to_string();
    let mut h = axum::http::HeaderMap::new();
    h.insert(header::COOKIE, token.parse().unwrap());
    assert!(crate::auth::session_token(&h).is_some());

    assert_eq!(call(&st, get("/health", None)).await.0, StatusCode::OK);
    let (s, _, spec) = call(&st, get("/api/docs/openapi.json", None)).await;
    assert_eq!(s, StatusCode::OK);
    assert!(String::from_utf8_lossy(&spec).contains("/api/v1/albums"));
}

#[tokio::test(flavor = "multi_thread")]
async fn openapi_lists_all_api_routes() {
    let (_d, st) = setup().await;
    let (s, _, spec) = call(&st, get("/api/docs/openapi.json", None)).await;
    assert_eq!(s, StatusCode::OK);
    let v: serde_json::Value = serde_json::from_slice(&spec).unwrap();
    let paths = v["paths"].as_object().unwrap();
    for (path, method) in [
        ("/api/v1/radio", "get"),
        ("/api/v1/autoplay", "get"),
        ("/api/v1/mixes", "get"),
        ("/api/v1/mixes/discover-weekly", "get"),
        ("/api/v1/mixes/{id}", "get"),
        ("/api/v1/playlists/{id}/smart-shuffle", "post"),
        ("/api/v1/recommend/settings", "get"),
        ("/api/v1/devices", "get"),
        ("/api/v1/group", "post"),
        ("/api/v1/group/{code}", "get"),
        ("/api/v1/group/{code}/join", "post"),
        ("/api/v1/group/{code}/guest", "post"),
        ("/api/v1/group/{code}/leave", "post"),
        ("/api/v1/group/{code}/end", "post"),
        ("/api/v1/group/{code}/recap", "get"),
        ("/api/v1/group/{code}/save-playlist", "post"),
        ("/api/v1/group/{code}/tracks/{track_id}", "get"),
        ("/api/v1/group/{code}/stream-url/{track_id}", "get"),
        ("/api/v1/shares", "get"),
        ("/api/v1/shares", "post"),
        ("/api/v1/me/wrapped", "get"),
        ("/api/v1/me/subsonic-password", "post"),
        ("/api/v1/me/subsonic-password", "delete"),
        ("/api/v1/playlists/{id}/cover", "get"),
        ("/api/v1/playlists/{id}/cover", "post"),
        ("/api/v1/playlists/{id}/cover", "delete"),
    ] {
        assert!(
            paths.get(path).and_then(|p| p.get(method)).is_some(),
            "{method} {path} missing from OpenAPI"
        );
    }
    let schemas = v["components"]["schemas"].as_object().unwrap();
    for s in [
        "GroupState",
        "GroupRecap",
        "Mix",
        "ShuffleItem",
        "AppPassword",
    ] {
        assert!(schemas.contains_key(s), "schema {s} missing");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn stream_range_and_signature() {
    let (_d, st) = setup().await;
    sqlx::query("INSERT INTO artists(id, name, created_at) VALUES (1, 'A', 0)")
        .execute(&st.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO albums(id, artist_id, title, added_at) VALUES (1, 1, 'B', 0)")
        .execute(&st.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO tracks(id, path, mtime, size, title, artist_id, album_id, added_at, updated_at) VALUES (7, '/x', 0, 0, 'T', 1, 1, 0, 0)")
        .execute(&st.db).await.unwrap();
    let file = crate::transcode::tier_path(&st, 7, Tier::Normal);
    std::fs::create_dir_all(file.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..5000u32).map(|i| (i % 251) as u8).collect();
    std::fs::write(&file, &data).unwrap();

    let url = crate::stream::signed_url(&st, 7, Tier::Normal).url;
    let ranged = |u: &str, range: &str| {
        Request::get(u)
            .header(header::RANGE, range)
            .body(Body::empty())
            .unwrap()
    };
    let (s, h, b) = call(&st, ranged(&url, "bytes=1000-")).await;
    assert_eq!(s, StatusCode::PARTIAL_CONTENT);
    assert_eq!(b, data[1000..]);
    assert_eq!(h[header::CONTENT_RANGE], "bytes 1000-4999/5000");
    assert_eq!(h[header::CONTENT_TYPE], "audio/mp4");
    assert!(h[header::CACHE_CONTROL]
        .to_str()
        .unwrap()
        .contains("immutable"));
    let etag = h[header::ETAG].clone();
    assert_eq!(
        call(&st, ranged(&url, "bytes=9000-")).await.0,
        StatusCode::RANGE_NOT_SATISFIABLE
    );
    let (s, _, b) = call(&st, get(&url, None)).await;
    assert_eq!((s, b.len()), (StatusCode::OK, 5000));
    let req = Request::get(&url)
        .header(header::IF_NONE_MATCH, etag)
        .body(Body::empty())
        .unwrap();
    assert_eq!(call(&st, req).await.0, StatusCode::NOT_MODIFIED);
    assert_eq!(
        st.active_streams.load(std::sync::atomic::Ordering::Relaxed),
        0
    );

    let tampered = url.replace("sig=", "sig=00");
    assert_eq!(
        call(&st, get(&tampered, None)).await.0,
        StatusCode::FORBIDDEN
    );
    let other_tier = url.replace("tier=normal", "tier=high");
    assert_eq!(
        call(&st, get(&other_tier, None)).await.0,
        StatusCode::FORBIDDEN
    );
    let exp = crate::db::now() - 1;
    let sig = crate::stream::sign(&st.config.stream_key, 7, Tier::Normal, exp);
    assert_eq!(
        call(
            &st,
            get(
                &format!("/api/v1/stream/7?tier=normal&exp={exp}&sig={sig}"),
                None
            )
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
    // Original tier is off by default.
    let o = crate::stream::sign(&st.config.stream_key, 7, Tier::Original, exp + 1000);
    assert_eq!(
        call(
            &st,
            get(
                &format!("/api/v1/stream/7?tier=original&exp={}&sig={o}", exp + 1000),
                None
            )
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
}

fn ffmpeg(args: &[&str]) {
    let ok = Command::new("ffmpeg")
        .args(["-hide_banner", "-loglevel", "error", "-y"])
        .args(args)
        .status()
        .unwrap()
        .success();
    assert!(ok, "ffmpeg {args:?}");
}

fn make_library(music: &Path) {
    let album = music.join("Artist X").join("Album Y");
    std::fs::create_dir_all(&album).unwrap();
    let cover = music.join("cover.png");
    ffmpeg(&[
        "-f",
        "lavfi",
        "-i",
        "color=c=red:s=300x300",
        "-frames:v",
        "1",
        cover.to_str().unwrap(),
    ]);
    ffmpeg(&[
        "-f",
        "lavfi",
        "-i",
        "sine=f=440:d=2",
        "-i",
        cover.to_str().unwrap(),
        "-map",
        "0",
        "-map",
        "1",
        "-c:a",
        "libmp3lame",
        "-c:v",
        "png",
        "-disposition:v",
        "attached_pic",
        "-id3v2_version",
        "3",
        "-metadata",
        "title=Song One",
        "-metadata",
        "artist=Artist X",
        "-metadata",
        "album=Album Y",
        "-metadata",
        "track=1",
        "-metadata",
        "date=2020",
        "-metadata",
        "genre=Rock",
        album.join("01.mp3").to_str().unwrap(),
    ]);
    ffmpeg(&[
        "-f",
        "lavfi",
        "-i",
        "sine=f=660:d=2",
        "-c:a",
        "flac",
        "-metadata",
        "title=Song Two",
        "-metadata",
        "artist=Artist X",
        "-metadata",
        "album=Album Y",
        "-metadata",
        "track=2",
        album.join("02.flac").to_str().unwrap(),
    ]);
    // Untagged file: fallbacks.
    ffmpeg(&[
        "-f",
        "lavfi",
        "-i",
        "sine=f=330:d=1",
        "-c:a",
        "libvorbis",
        music.join("loose.ogg").to_str().unwrap(),
    ]);
}

#[tokio::test(flavor = "multi_thread")]
async fn scanner_and_library_api() {
    if !have_ffmpeg() {
        eprintln!("ffmpeg missing; skipping");
        return;
    }
    let (_d, st) = setup().await;
    make_library(&st.config.music_dir);
    crate::scanner::run_scan(&st).await.unwrap();
    let s = st.scan_status();
    assert_eq!((s.total, s.added, s.running), (3, 3, false));

    let rows: Vec<(String, String, Option<String>, i64)> = sqlx::query_as(
        "SELECT t.title, ar.name, t.cover_id, t.duration_ms FROM tracks t JOIN artists ar ON ar.id = t.artist_id ORDER BY t.title")
        .fetch_all(&st.db).await.unwrap();
    assert_eq!(rows.len(), 3);
    assert_eq!(
        (rows[0].0.as_str(), rows[0].1.as_str()),
        ("Song One", "Artist X")
    );
    assert!(rows[0].2.is_some(), "embedded cover");
    assert!((1900..2200).contains(&rows[0].3), "duration {}", rows[0].3);
    assert_eq!(
        (rows[2].0.as_str(), rows[2].1.as_str()),
        ("loose", "Unknown Artist")
    );
    let album: (String, i64, Option<String>) =
        sqlx::query_as("SELECT title, year, cover_id FROM albums WHERE title = 'Album Y'")
            .fetch_one(&st.db)
            .await
            .unwrap();
    assert_eq!(album.1, 2020);
    assert!(album.2.is_some());

    // Thumbnail generation.
    let thumb = crate::scanner::cover_file(&st, album.2.as_ref().unwrap(), Some(100))
        .await
        .unwrap();
    assert_eq!(image::image_dimensions(&thumb).unwrap(), (128, 128));

    // Incremental: unchanged files are skipped; deleted ones removed.
    crate::scanner::run_scan(&st).await.unwrap();
    assert_eq!(st.scan_status().added, 0);
    std::fs::remove_file(st.config.music_dir.join("loose.ogg")).unwrap();
    crate::scanner::run_scan(&st).await.unwrap();
    assert_eq!(st.scan_status().removed, 1);

    // API: search (trigram + short prefix), albums, stream on the fly.
    crate::auth::create_user(&st, "u", "pass1", Role::User)
        .await
        .unwrap();
    let tok = login(&st, "u", "pass1").await.1.unwrap().access_token;
    let (s, _, b) = call(&st, get("/api/v1/search?q=ong%20tw", Some(&tok))).await;
    assert_eq!(s, StatusCode::OK);
    let r: mesic_core::SearchResults = serde_json::from_slice(&b).unwrap();
    assert_eq!(r.tracks.len(), 1);
    let r: mesic_core::SearchResults =
        serde_json::from_slice(&call(&st, get("/api/v1/search?q=Al", Some(&tok))).await.2).unwrap();
    assert_eq!(r.albums.len(), 1);
    let albums: Vec<mesic_core::Album> = serde_json::from_slice(
        &call(&st, get("/api/v1/albums?sort=newest", Some(&tok)))
            .await
            .2,
    )
    .unwrap();
    assert_eq!(albums[0].track_count, 2);
    let tid = r.albums[0].id;
    let d: mesic_core::AlbumDetail = serde_json::from_slice(
        &call(&st, get(&format!("/api/v1/albums/{tid}"), Some(&tok)))
            .await
            .2,
    )
    .unwrap();
    let track = d.tracks[0].id;
    let su: mesic_core::StreamUrl = serde_json::from_slice(
        &call(
            &st,
            get(&format!("/api/v1/tracks/{track}/stream-url"), Some(&tok)),
        )
        .await
        .2,
    )
    .unwrap();
    let req = Request::get(&su.url)
        .header(header::RANGE, "bytes=100-")
        .body(Body::empty())
        .unwrap();
    let (s, _, _) = call(&st, req).await;
    assert_eq!(s, StatusCode::PARTIAL_CONTENT);
    assert!(crate::transcode::tier_path(&st, track, Tier::Normal).exists());
    let (s, _, _) = call(&st, get("/api/v1/home", Some(&tok))).await;
    assert_eq!(s, StatusCode::OK);
}
