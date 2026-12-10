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

    // Refresh rotates: the old refresh token stops working, and presenting a rotated token
    // again revokes its whole family (one of the two holders stole it).
    let r = crate::auth::refresh(&st, &bob.refresh_token).await.unwrap();
    let r2 = crate::auth::refresh(&st, &r.refresh_token).await.unwrap();
    assert!(crate::auth::refresh(&st, &bob.refresh_token).await.is_err());
    assert!(
        crate::auth::refresh(&st, &r2.refresh_token).await.is_err(),
        "reuse of a rotated token revokes the family"
    );
    // Other logins (families) are untouched.
    let (_, bob2) = login(&st, "bob", "secret2").await;
    assert!(crate::auth::refresh(&st, &bob2.unwrap().refresh_token)
        .await
        .is_ok());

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
    let cookie = crate::auth::create_session(&st, 1, &Default::default())
        .await
        .unwrap();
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
        ("/api/v1/group/{code}/spectrum/{track_id}", "get"),
        ("/api/v1/tracks/{id}/spectrum", "get"),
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

/// Access JWTs die at once after a password reset or a logout (token generation), not after
/// their 15 minutes.
#[tokio::test(flavor = "multi_thread")]
async fn access_token_revoked_by_password_reset_and_logout() {
    let (_d, st) = setup().await;
    let bob = crate::auth::create_user(&st, "bob", "secret2", Role::User)
        .await
        .unwrap();
    let t1 = login(&st, "bob", "secret2").await.1.unwrap();
    assert_eq!(
        call(&st, get("/api/v1/me", Some(&t1.access_token))).await.0,
        StatusCode::OK
    );
    crate::auth::set_password(&st, bob, "secret3")
        .await
        .unwrap();
    assert_eq!(
        call(&st, get("/api/v1/me", Some(&t1.access_token))).await.0,
        StatusCode::UNAUTHORIZED
    );
    let t2 = login(&st, "bob", "secret3").await.1.unwrap();
    assert_eq!(
        call(&st, get("/api/v1/me", Some(&t2.access_token))).await.0,
        StatusCode::OK
    );
    let req = Request::post("/api/v1/auth/logout")
        .header(header::AUTHORIZATION, format!("Bearer {}", t2.access_token))
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from(
            serde_json::json!({ "refresh_token": t2.refresh_token }).to_string(),
        ))
        .unwrap();
    assert_eq!(call(&st, req).await.0, StatusCode::NO_CONTENT);
    assert_eq!(
        call(&st, get("/api/v1/me", Some(&t2.access_token))).await.0,
        StatusCode::UNAUTHORIZED
    );
}

/// Admin panel pages: a logged-in non-admin (bearer token) gets 403, not a login redirect;
/// the session cookie is Secure when the proxy says the request came over HTTPS.
#[tokio::test(flavor = "multi_thread")]
async fn admin_pages_forbid_bearer_and_secure_cookie_behind_proxy() {
    let (_d, st) = setup().await;
    crate::auth::create_user(&st, "bob", "secret2", Role::User)
        .await
        .unwrap();
    let bob = login(&st, "bob", "secret2").await.1.unwrap();
    for page in ["/admin/users", "/admin/settings", "/admin/logs"] {
        assert_eq!(
            call(&st, get(page, Some(&bob.access_token))).await.0,
            StatusCode::FORBIDDEN,
            "{page}"
        );
        assert_eq!(call(&st, get(page, None)).await.0, StatusCode::SEE_OTHER);
    }
    let mut h = axum::http::HeaderMap::new();
    let plain = crate::auth::create_session(&st, 1, &h).await.unwrap();
    assert!(!plain.to_str().unwrap().contains("Secure"));
    h.insert("x-forwarded-proto", "https".parse().unwrap());
    let secure = crate::auth::create_session(&st, 1, &h).await.unwrap();
    assert!(secure.to_str().unwrap().contains("; Secure"));
}

/// First play of an unbuilt tier streams while ffmpeg encodes (fragmented MP4, 200, no
/// Range); concurrent requests wait for that build instead of getting 503; later plays get the
/// cached faststart file with Range and If-Range; failed builds are remembered.
#[tokio::test(flavor = "multi_thread")]
async fn first_play_streams_while_encoding() {
    use futures_util::StreamExt;
    if !have_ffmpeg() {
        eprintln!("ffmpeg not found; skipping");
        return;
    }
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = Config::for_test(dir.path());
    std::fs::create_dir_all(&cfg.data_dir).unwrap();
    std::fs::create_dir_all(&cfg.music_dir).unwrap();
    // A real-time ffmpeg (-re): encoding a 4 s file takes ~4 s.
    let wrapper = dir.path().join("ffmpeg-rt");
    std::fs::write(&wrapper, "#!/bin/sh\nexec ffmpeg -re \"$@\"\n").unwrap();
    std::fs::set_permissions(
        &wrapper,
        std::os::unix::fs::PermissionsExt::from_mode(0o755),
    )
    .unwrap();
    cfg.ffmpeg = wrapper.to_string_lossy().into_owned();
    let src = cfg.music_dir.join("tone.flac");
    let src2 = cfg.music_dir.join("tone2.flac");
    ffmpeg(&["-f", "lavfi", "-i", "sine=f=440:d=4", src.to_str().unwrap()]);
    std::fs::copy(&src, &src2).unwrap();
    let db = crate::db::open(&cfg.data_dir.join("t.db")).await.unwrap();
    let st = AppState::new(db, cfg);
    for q in [
        "INSERT INTO artists(id, name, created_at) VALUES (1, 'A', 0)",
        "INSERT INTO albums(id, artist_id, title, added_at) VALUES (1, 1, 'B', 0)",
    ] {
        sqlx::query(q).execute(&st.db).await.unwrap();
    }
    for (id, path) in [
        (1, src.to_str().unwrap()),
        (2, src2.to_str().unwrap()),
        (3, "/nonexistent/broken.flac"),
    ] {
        sqlx::query("INSERT INTO tracks(id, path, mtime, size, title, artist_id, album_id, sample_rate, added_at, updated_at) \
                     VALUES (?, ?, 0, 0, 'T', 1, 1, 44100, 0, 0)")
            .bind(id).bind(path).execute(&st.db).await.unwrap();
    }
    let url = |id| crate::stream::signed_url(&st, id, Tier::Normal).url;
    let built = crate::transcode::tier_path(&st, 1, Tier::Normal);

    let started = std::time::Instant::now();
    let res = crate::app(st.clone())
        .oneshot(get(&url(1), None))
        .await
        .unwrap();
    assert_eq!(res.status(), StatusCode::OK);
    assert_eq!(res.headers()[header::CACHE_CONTROL], "no-store");
    assert!(res.headers().get(header::CONTENT_LENGTH).is_none());
    let mut body = res.into_body().into_data_stream();
    let first = body.next().await.unwrap().unwrap();
    assert!(!first.is_empty());
    assert!(
        !built.exists(),
        "first bytes arrived before ffmpeg finished ({:?})",
        started.elapsed()
    );
    // A second request meanwhile (a range) waits for this build: no 503, no second ffmpeg.
    let waiter = {
        let st = st.clone();
        let u = url(1);
        tokio::spawn(async move {
            let r = Request::get(u)
                .header(header::RANGE, "bytes=100-")
                .body(Body::empty())
                .unwrap();
            call(&st, r).await
        })
    };
    let mut live = first.to_vec();
    while let Some(c) = body.next().await {
        live.extend_from_slice(&c.unwrap());
    }
    let (s, h, _) = waiter.await.unwrap();
    assert_eq!(s, StatusCode::PARTIAL_CONTENT);
    assert!(h[header::CACHE_CONTROL]
        .to_str()
        .unwrap()
        .contains("immutable"));
    assert!(built.exists());
    // The streamed bytes are a playable m4a of the whole track.
    let out = dir.path().join("live.m4a");
    std::fs::write(&out, &live).unwrap();
    let probe = Command::new("ffprobe")
        .args([
            "-v",
            "error",
            "-show_entries",
            "format=duration",
            "-of",
            "csv=p=0",
        ])
        .arg(&out)
        .output()
        .unwrap();
    let dur: f64 = String::from_utf8_lossy(&probe.stdout)
        .trim()
        .parse()
        .unwrap();
    assert!((3.5..4.5).contains(&dur), "duration {dur}");

    // If-Range: a stale validator gets the full file, the current one gets the range.
    let (_, h, full) = call(&st, get(&url(1), None)).await;
    let etag = h[header::ETAG].to_str().unwrap().to_string();
    for (validator, want) in [
        ("\"stale\"", StatusCode::OK),
        (etag.as_str(), StatusCode::PARTIAL_CONTENT),
    ] {
        let r = Request::get(url(1))
            .header(header::RANGE, "bytes=0-1")
            .header(header::IF_RANGE, validator)
            .body(Body::empty())
            .unwrap();
        let (s, _, b) = call(&st, r).await;
        assert_eq!(s, want, "{validator}");
        assert_eq!(
            b.len(),
            if want == StatusCode::OK {
                full.len()
            } else {
                2
            }
        );
    }

    // Five concurrent first requests for another track: one build, nobody gets 503.
    let mut reqs = vec![];
    for _ in 0..5 {
        let st = st.clone();
        let u = url(2);
        reqs.push(tokio::spawn(async move {
            let r = Request::get(u)
                .header(header::RANGE, "bytes=0-99")
                .body(Body::empty())
                .unwrap();
            call(&st, r).await.0
        }));
    }
    for r in reqs {
        assert_eq!(r.await.unwrap(), StatusCode::PARTIAL_CONTENT);
    }

    // A broken source fails once and is remembered (no new ffmpeg per request).
    assert_eq!(
        call(&st, get(&url(3), None)).await.0,
        StatusCode::INTERNAL_SERVER_ERROR
    );
    assert!(crate::transcode::has_failed(&st, 3, Tier::Normal));
    assert_eq!(
        call(&st, get(&url(3), None)).await.0,
        StatusCode::INTERNAL_SERVER_ERROR
    );
    assert_eq!(
        st.transcode.live.available_permits(),
        crate::transcode::LIVE_TRANSCODES,
        "permits released"
    );
}

/// Scanner safety: an emptied (unmounted) MUSIC_DIR keeps its tracks; a rename keeps the
/// track id (and its likes); files without audio aren't indexed until they change; non-UTF-8
/// names are skipped; broken covers aren't stored; loudness marks tracks checked even when
/// the measurement fails.
#[tokio::test(flavor = "multi_thread")]
async fn scanner_keeps_tracks_and_ids_safely() {
    if !have_ffmpeg() {
        eprintln!("ffmpeg missing; skipping");
        return;
    }
    let (_d, st) = setup().await;
    let music = st.config.music_dir.clone();
    make_library(&music);
    crate::scanner::run_scan(&st).await.unwrap();
    assert_eq!(st.scan_status().added, 3);
    let uid = crate::auth::create_user(&st, "u", "pass1", Role::User)
        .await
        .unwrap();
    let one: i64 = sqlx::query_scalar("SELECT id FROM tracks WHERE title = 'Song One'")
        .fetch_one(&st.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO likes(user_id, track_id, created_at) VALUES (?, ?, 0)")
        .bind(uid)
        .bind(one)
        .execute(&st.db)
        .await
        .unwrap();

    // Rename: same id, like kept.
    let album = music.join("Artist X").join("Album Y");
    std::fs::rename(album.join("01.mp3"), album.join("01 renamed.mp3")).unwrap();
    crate::scanner::run_scan(&st).await.unwrap();
    let s = st.scan_status();
    assert_eq!((s.added, s.removed), (0, 0));
    let (id, path): (i64, String) =
        sqlx::query_as("SELECT id, path FROM tracks WHERE title = 'Song One'")
            .fetch_one(&st.db)
            .await
            .unwrap();
    assert_eq!(id, one);
    assert!(path.ends_with("01 renamed.mp3"));
    let liked: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM likes WHERE track_id = ?")
        .bind(one)
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(liked, 1);

    // Zero-byte and non-UTF-8 files: not indexed; the empty one is indexed once it has audio.
    std::fs::write(music.join("zero.mp3"), b"").unwrap();
    let bad: &std::ffi::OsStr = std::os::unix::ffi::OsStrExt::from_bytes(b"caf\xe9.mp3");
    std::fs::copy(album.join("02.flac"), music.join(bad)).unwrap();
    crate::scanner::run_scan(&st).await.unwrap();
    let n: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM tracks")
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(n, 3);
    std::fs::remove_file(music.join(bad)).unwrap();
    std::thread::sleep(std::time::Duration::from_millis(1100));
    std::fs::copy(album.join("01 renamed.mp3"), music.join("zero.mp3")).unwrap();
    crate::scanner::run_scan(&st).await.unwrap();
    assert_eq!(st.scan_status().added, 1);
    std::fs::remove_file(music.join("zero.mp3")).unwrap();
    crate::scanner::run_scan(&st).await.unwrap();

    // Loudness on a corrupt file: marked checked, no gain.
    let corrupt = music.join("corrupt.flac");
    let mut junk = b"fLaC".to_vec();
    junk.extend((0..4096u32).map(|i| (i * 7 % 256) as u8));
    std::fs::write(&corrupt, &junk).unwrap();
    sqlx::query(
        "INSERT INTO tracks(path, mtime, size, title, artist_id, album_id, added_at, updated_at) \
                 SELECT ?, 0, 0, 'c', artist_id, album_id, 0, 0 FROM tracks LIMIT 1",
    )
    .bind(corrupt.to_str().unwrap())
    .execute(&st.db)
    .await
    .unwrap();
    crate::scanner::spawn_loudness(&st);
    for _ in 0..100 {
        let left: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM tracks WHERE gain_checked = 0")
            .fetch_one(&st.db)
            .await
            .unwrap();
        if left == 0 {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    }
    let (checked, gain): (bool, Option<f64>) =
        sqlx::query_as("SELECT gain_checked, gain_db FROM tracks WHERE title = 'c'")
            .fetch_one(&st.db)
            .await
            .unwrap();
    assert!(checked && gain.is_none());
    sqlx::query("DELETE FROM tracks WHERE title = 'c'")
        .execute(&st.db)
        .await
        .unwrap();

    // MUSIC_DIR emptied (share not mounted): nothing is deleted.
    let away = st.config.data_dir.join("away");
    std::fs::rename(&music, &away).unwrap();
    std::fs::create_dir_all(&music).unwrap();
    crate::scanner::run_scan(&st).await.unwrap();
    assert_eq!(st.scan_status().removed, 0);
    let n: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM tracks")
        .fetch_one(&st.db)
        .await
        .unwrap();
    assert_eq!(n, 3);

    // A cover with JPEG magic but garbage after it is not stored.
    let mut fake = vec![0xFF, 0xD8, 0xFF, 0xE0];
    fake.extend(std::iter::repeat_n(0x42u8, 2000));
    assert!(crate::scanner::save_cover(&st.config.covers_dir(), &fake).is_err());
}

/// `me` says whether originals may be streamed, and stream URLs describe what they serve
/// (codec, bitrate, sample rate) for every tier, so clients don't have to probe for a 403.
#[tokio::test(flavor = "multi_thread")]
async fn me_and_stream_url_describe_quality() {
    let (_d, st) = setup().await;
    crate::auth::create_user(&st, "bob", "secret2", Role::User)
        .await
        .unwrap();
    let tok = login(&st, "bob", "secret2").await.1.unwrap().access_token;
    for q in [
        "INSERT INTO artists(id, name, created_at) VALUES (1, 'A', 0)",
        "INSERT INTO albums(id, artist_id, title, added_at) VALUES (1, 1, 'B', 0)",
        "INSERT INTO tracks(id, path, mtime, size, title, artist_id, album_id, sample_rate, bitrate, format, added_at, updated_at) \
         VALUES (1, '/m/a.flac', 0, 0, 'T', 1, 1, 96000, 2116, 'flac', 0, 0)",
        "INSERT INTO tracks(id, path, mtime, size, title, artist_id, album_id, added_at, updated_at) \
         VALUES (2, '/m/b', 0, 0, 'U', 1, 1, 0, 0)",
    ] {
        sqlx::query(q).execute(&st.db).await.unwrap();
    }
    let me = |st: AppState, tok: String| async move {
        let (s, _, b) = call(&st, get("/api/v1/me", Some(&tok))).await;
        assert_eq!(s, StatusCode::OK);
        serde_json::from_slice::<mesic_core::Me>(&b).unwrap()
    };
    let m = me(st.clone(), tok.clone()).await;
    assert_eq!(m.user.username, "bob");
    assert!(!m.allow_original);
    // Old clients reading `User` still work (flattened).
    let (_, _, b) = call(&st, get("/api/v1/me", Some(&tok))).await;
    let u: mesic_core::User = serde_json::from_slice(&b).unwrap();
    assert_eq!(u.username, "bob");

    let url = |st: AppState, tok: String, id: i64, tier: &'static str| async move {
        let (s, _, b) = call(
            &st,
            get(
                &format!("/api/v1/tracks/{id}/stream-url?tier={tier}"),
                Some(&tok),
            ),
        )
        .await;
        (s, serde_json::from_slice::<mesic_core::StreamUrl>(&b).ok())
    };
    for (tier, kbps) in [("low", 96), ("normal", 160), ("high", 256)] {
        let (s, u) = url(st.clone(), tok.clone(), 1, tier).await;
        assert_eq!(s, StatusCode::OK);
        let u = u.unwrap();
        assert_eq!(u.tier.map(Tier::as_str), Some(tier));
        assert_eq!(u.codec.as_deref(), Some("AAC"));
        assert_eq!(u.bitrate_kbps, Some(kbps));
        assert_eq!(u.sample_rate, Some(48000), "96 kHz source → 48 kHz AAC");
        assert!(!u.lossless);
    }
    let (_, u) = url(st.clone(), tok.clone(), 2, "high").await;
    assert_eq!(
        u.unwrap().sample_rate,
        Some(44100),
        "unknown rate → 44.1 kHz"
    );
    assert_eq!(
        url(st.clone(), tok.clone(), 1, "original").await.0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        url(st.clone(), tok.clone(), 99, "high").await.0,
        StatusCode::NOT_FOUND
    );

    crate::db::set_setting(&st.db, "allow_original", "true")
        .await
        .unwrap();
    assert!(me(st.clone(), tok.clone()).await.allow_original);
    let (s, u) = url(st.clone(), tok.clone(), 1, "original").await;
    assert_eq!(s, StatusCode::OK);
    let u = u.unwrap();
    assert_eq!(u.tier, Some(Tier::Original));
    assert_eq!(u.codec.as_deref(), Some("FLAC"));
    assert_eq!(u.bitrate_kbps, Some(2116));
    assert_eq!(u.sample_rate, Some(96000));
    assert!(u.lossless);
    let (_, u) = url(st.clone(), tok.clone(), 2, "original").await;
    let u = u.unwrap();
    assert_eq!(u.codec.as_deref(), Some("Original"));
    assert_eq!(
        (u.bitrate_kbps, u.sample_rate, u.lossless),
        (None, None, false)
    );

    // Older payloads without the new fields still parse.
    let old: mesic_core::StreamUrl =
        serde_json::from_str(r#"{"url":"/x","expires_at":5}"#).unwrap();
    assert_eq!((old.codec, old.tier, old.lossless), (None, None, false));
}

#[tokio::test(flavor = "multi_thread")]
async fn original_codec_comes_from_the_file_not_its_extension() {
    if !have_ffmpeg() {
        eprintln!("ffmpeg missing; skipping");
        return;
    }
    let (d, st) = setup().await;
    let dir = d.path().join("codecs");
    std::fs::create_dir_all(&dir).unwrap();
    let make = |name: &str, codec: &str| {
        let p = dir.join(name);
        ffmpeg(&[
            "-f",
            "lavfi",
            "-i",
            "sine=f=440:d=1",
            "-c:a",
            codec,
            p.to_str().unwrap(),
        ]);
        p
    };
    let opus_in_ogg = make("opus.ogg", "libopus");
    let alac = make("lossless.m4a", "alac");
    let aac = make("lossy.m4a", "aac");
    let vorbis = make("vorbis.ogg", "libvorbis");
    use crate::stream::probe_codec;
    assert_eq!(probe_codec(&opus_in_ogg), Some("Opus"), ".ogg holding Opus");
    assert_eq!(
        probe_codec(&alac),
        Some("ALAC"),
        "ALAC whatever its bitrate"
    );
    assert_eq!(probe_codec(&aac), Some("AAC"));
    assert_eq!(probe_codec(&vorbis), Some("Vorbis"));
    assert_eq!(probe_codec(&dir.join("missing.flac")), None);

    // Through the API: an .m4a at a low bitrate is still reported as lossless ALAC.
    crate::auth::create_user(&st, "eve", "secret3", Role::User)
        .await
        .unwrap();
    let tok = login(&st, "eve", "secret3").await.1.unwrap().access_token;
    crate::db::set_setting(&st.db, "allow_original", "true")
        .await
        .unwrap();
    for q in [
        "INSERT INTO artists(id, name, created_at) VALUES (1, 'A', 0)",
        "INSERT INTO albums(id, artist_id, title, added_at) VALUES (1, 1, 'B', 0)",
    ] {
        sqlx::query(q).execute(&st.db).await.unwrap();
    }
    for (id, p, fmt) in [(1, &alac, "m4a"), (2, &opus_in_ogg, "ogg")] {
        sqlx::query(
            "INSERT INTO tracks(id, path, mtime, size, title, artist_id, album_id, bitrate, format, added_at, updated_at) \
             VALUES (?, ?, 0, 0, 'T', 1, 1, 120, ?, 0, 0)",
        )
        .bind(id)
        .bind(p.to_str().unwrap())
        .bind(fmt)
        .execute(&st.db)
        .await
        .unwrap();
    }
    for (id, codec, lossless) in [(1, "ALAC", true), (2, "Opus", false)] {
        let (s, _, b) = call(
            &st,
            get(
                &format!("/api/v1/tracks/{id}/stream-url?tier=original"),
                Some(&tok),
            ),
        )
        .await;
        assert_eq!(s, StatusCode::OK);
        let u: mesic_core::StreamUrl = serde_json::from_slice(&b).unwrap();
        assert_eq!((u.codec.as_deref(), u.lossless), (Some(codec), lossless));
    }
}
