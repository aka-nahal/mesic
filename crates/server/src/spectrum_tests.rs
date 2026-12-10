//! HTTP tests of the visualizer spectrum endpoints (WAV fixtures written here, analysis in
//! process).
use crate::config::Config;
use crate::spectrum::{builds_of, parse_header};
use crate::state::AppState;
use axum::body::Body;
use axum::http::{header, Request, StatusCode};
use futures_util::{SinkExt, StreamExt};
use mesic_core::*;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;
use std::time::Duration;
use tokio_tungstenite::tungstenite::Message as WsMessage;
use tower::ServiceExt;

/// 16-bit mono PCM WAV.
fn write_wav(path: &Path, rate: u32, samples: &[f32]) {
    let data_len = (samples.len() * 2) as u32;
    let mut b = Vec::with_capacity(44 + data_len as usize);
    b.extend_from_slice(b"RIFF");
    b.extend_from_slice(&(36 + data_len).to_le_bytes());
    b.extend_from_slice(b"WAVEfmt ");
    b.extend_from_slice(&16u32.to_le_bytes());
    b.extend_from_slice(&1u16.to_le_bytes()); // PCM
    b.extend_from_slice(&1u16.to_le_bytes()); // mono
    b.extend_from_slice(&rate.to_le_bytes());
    b.extend_from_slice(&(rate * 2).to_le_bytes());
    b.extend_from_slice(&2u16.to_le_bytes());
    b.extend_from_slice(&16u16.to_le_bytes());
    b.extend_from_slice(b"data");
    b.extend_from_slice(&data_len.to_le_bytes());
    for s in samples {
        b.extend_from_slice(&((s.clamp(-1.0, 1.0) * 32767.0) as i16).to_le_bytes());
    }
    std::fs::write(path, b).unwrap();
}

fn tone(freq: f32, secs: f32) -> Vec<f32> {
    let rate = 22_050.0;
    (0..(rate * secs) as usize)
        .map(|i| 0.5 * (2.0 * std::f32::consts::PI * freq * i as f32 / rate).sin())
        .collect()
}

struct Fixture {
    _dir: tempfile::TempDir,
    st: AppState,
}

impl Fixture {
    async fn new() -> Fixture {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config::for_test(dir.path());
        std::fs::create_dir_all(&cfg.data_dir).unwrap();
        std::fs::create_dir_all(&cfg.music_dir).unwrap();
        let db = crate::db::open(&cfg.data_dir.join("t.db")).await.unwrap();
        let st = AppState::new(db, cfg);
        st.analysis.in_process.store(true, Ordering::Relaxed);
        sqlx::query("INSERT INTO artists(id, name, created_at) VALUES (1, 'A', 0)")
            .execute(&st.db)
            .await
            .unwrap();
        sqlx::query("INSERT INTO albums(id, artist_id, title, added_at) VALUES (1, 1, 'B', 0)")
            .execute(&st.db)
            .await
            .unwrap();
        Fixture { _dir: dir, st }
    }

    fn path(&self, name: &str) -> PathBuf {
        self.st.config.music_dir.join(name)
    }

    /// Writes a WAV of `freq` for `secs` and adds it as track `id`; returns its path.
    async fn track(&self, id: Id, freq: f32, secs: f32) -> String {
        let p = self.path(&format!("{id}.wav"));
        write_wav(&p, 22_050, &tone(freq, secs));
        self.insert(id, &p).await;
        p.to_string_lossy().into_owned()
    }

    async fn insert(&self, id: Id, p: &Path) {
        let size = std::fs::metadata(p).unwrap().len() as i64;
        sqlx::query("INSERT INTO tracks(id, path, mtime, size, title, artist_id, album_id, duration_ms, added_at, updated_at) \
                     VALUES (?, ?, 100, ?, ?, 1, 1, 1000, 0, 0)")
            .bind(id)
            .bind(p.to_string_lossy().to_string())
            .bind(size)
            .bind(format!("Song {id}"))
            .execute(&self.st.db)
            .await
            .unwrap();
    }

    async fn token(&self, name: &str) -> String {
        crate::auth::create_user(&self.st, name, "secret12", Role::User)
            .await
            .unwrap();
        let body =
            serde_json::json!({ "username": name, "password": "secret12", "device_name": "t" })
                .to_string();
        let req = Request::post("/api/v1/auth/login")
            .header(header::CONTENT_TYPE, "application/json")
            .body(Body::from(body))
            .unwrap();
        let (s, _, b) = self.call(req).await;
        assert_eq!(s, StatusCode::OK);
        serde_json::from_slice::<TokenPair>(&b)
            .unwrap()
            .access_token
    }

    async fn call(&self, req: Request<Body>) -> (StatusCode, axum::http::HeaderMap, Vec<u8>) {
        let res = crate::app(self.st.clone()).oneshot(req).await.unwrap();
        let (p, b) = res.into_parts();
        (
            p.status,
            p.headers,
            axum::body::to_bytes(b, usize::MAX).await.unwrap().to_vec(),
        )
    }

    async fn get(
        &self,
        id: Id,
        token: Option<&str>,
        etag: Option<&str>,
    ) -> (StatusCode, axum::http::HeaderMap, Vec<u8>) {
        let mut r = Request::get(format!("/api/v1/tracks/{id}/spectrum"));
        if let Some(t) = token {
            r = r.header(header::AUTHORIZATION, format!("Bearer {t}"));
        }
        if let Some(e) = etag {
            r = r.header(header::IF_NONE_MATCH, e);
        }
        self.call(r.body(Body::empty()).unwrap()).await
    }

    async fn rows(&self) -> i64 {
        sqlx::query_scalar("SELECT COUNT(*) FROM track_spectra")
            .fetch_one(&self.st.db)
            .await
            .unwrap()
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn get_builds_then_caches() {
    let f = Fixture::new().await;
    let tok = f.token("ann").await;
    let path = f.track(1, 440.0, 2.0).await;
    let (s, h, b) = f.get(1, Some(&tok), None).await;
    assert_eq!(s, StatusCode::OK, "{}", String::from_utf8_lossy(&b));
    assert_eq!(h[header::CONTENT_TYPE], "application/octet-stream");
    assert_eq!(h[header::CACHE_CONTROL], "private, max-age=604800");
    let (rate, hop, frames, _) = parse_header(&b).expect("valid MSPC body");
    assert_eq!((rate, hop, frames), (22_050, 882, 50));
    assert_eq!(b.len(), 24 + 50 * 34);
    let etag = h[header::ETAG].to_str().unwrap().to_string();
    assert!(etag.starts_with("\"spc1-1-"), "{etag}");
    let (s, h, empty) = f.get(1, Some(&tok), Some(&etag)).await;
    assert_eq!(s, StatusCode::NOT_MODIFIED);
    assert!(empty.is_empty());
    assert_eq!(h[header::ETAG].to_str().unwrap(), etag);
    // Served from the cache: no second build.
    let (s, _, b2) = f.get(1, Some(&tok), None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(b2, b);
    assert_eq!(builds_of(&path), 1);
    let (bytes, data_len): (i64, i64) =
        sqlx::query_as("SELECT bytes, length(data) FROM track_spectra WHERE track_id = 1")
            .fetch_one(&f.st.db)
            .await
            .unwrap();
    assert_eq!((bytes, data_len), (24 + 50 * 34, 24 + 50 * 34));
}

#[tokio::test(flavor = "multi_thread")]
async fn concurrent_requests_share_one_build() {
    let f = Fixture::new().await;
    let tok = f.token("ann").await;
    let path = f.track(1, 440.0, 3.0).await;
    let reqs = (0..4).map(|_| f.get(1, Some(&tok), None));
    let res = futures_util::future::join_all(reqs).await;
    for (s, _, _) in &res {
        assert_eq!(*s, StatusCode::OK);
    }
    assert!(res.windows(2).all(|w| w[0].2 == w[1].2));
    assert_eq!(builds_of(&path), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn requires_auth_and_known_track() {
    let f = Fixture::new().await;
    let tok = f.token("ann").await;
    f.track(1, 440.0, 1.0).await;
    assert_eq!(f.get(1, None, None).await.0, StatusCode::UNAUTHORIZED);
    assert_eq!(
        f.get(1, Some("garbage"), None).await.0,
        StatusCode::UNAUTHORIZED
    );
    let (s, _, b) = f.get(99, Some(&tok), None).await;
    assert_eq!(s, StatusCode::NOT_FOUND);
    let v: serde_json::Value = serde_json::from_slice(&b).unwrap();
    assert_eq!(v["error"], "No spectrum for this track");
    assert_eq!(f.rows().await, 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn rebuilds_when_file_changes() {
    let f = Fixture::new().await;
    let tok = f.token("ann").await;
    let path = f.track(1, 440.0, 1.0).await;
    let (_, h1, b1) = f.get(1, Some(&tok), None).await;
    let e1 = h1[header::ETAG].to_str().unwrap().to_string();
    write_wav(Path::new(&path), 22_050, &tone(3000.0, 1.5));
    let size = std::fs::metadata(&path).unwrap().len() as i64;
    sqlx::query("UPDATE tracks SET mtime = 200, size = ? WHERE id = 1")
        .bind(size)
        .execute(&f.st.db)
        .await
        .unwrap();
    // The old ETag no longer matches: a fresh body, not a 304.
    let (s, h2, b2) = f.get(1, Some(&tok), Some(&e1)).await;
    assert_eq!(s, StatusCode::OK);
    let e2 = h2[header::ETAG].to_str().unwrap().to_string();
    assert_ne!(e1, e2);
    assert_ne!(b1, b2);
    assert_eq!(parse_header(&b2).unwrap().2, 38);
    assert_eq!(builds_of(&path), 2);
    // The version is part of freshness too.
    sqlx::query("UPDATE track_spectra SET version = 0")
        .execute(&f.st.db)
        .await
        .unwrap();
    let (s, h3, _) = f.get(1, Some(&tok), None).await;
    assert_eq!(s, StatusCode::OK);
    assert_ne!(h3[header::ETAG].to_str().unwrap(), e2);
    assert_eq!(builds_of(&path), 3);
}

#[tokio::test(flavor = "multi_thread")]
async fn failed_build_is_404_and_not_retried() {
    let f = Fixture::new().await;
    let tok = f.token("ann").await;
    let p = f.path("junk.wav");
    std::fs::write(&p, b"this is not audio at all, just some text").unwrap();
    f.insert(1, &p).await;
    let path = p.to_string_lossy().into_owned();
    let (s, _, b) = f.get(1, Some(&tok), None).await;
    assert_eq!(s, StatusCode::NOT_FOUND, "{}", String::from_utf8_lossy(&b));
    let (data_null, error): (bool, Option<String>) =
        sqlx::query_as("SELECT data IS NULL, error FROM track_spectra WHERE track_id = 1")
            .fetch_one(&f.st.db)
            .await
            .unwrap();
    assert!(data_null);
    assert!(error.is_some_and(|e| !e.is_empty()));
    assert_eq!(f.get(1, Some(&tok), None).await.0, StatusCode::NOT_FOUND);
    assert_eq!(builds_of(&path), 1, "a failed build is not retried");
}

#[tokio::test(flavor = "multi_thread")]
async fn transient_failure_is_retried_later() {
    let f = Fixture::new().await;
    let tok = f.token("ann").await;
    // Indexed, then gone (a network mount away): a passing failure, not a broken file.
    let p = f.path("away.wav");
    write_wav(&p, 22_050, &tone(440.0, 1.0));
    f.insert(1, &p).await;
    std::fs::remove_file(&p).unwrap();
    let path = p.to_string_lossy().into_owned();
    assert_eq!(f.get(1, Some(&tok), None).await.0, StatusCode::NOT_FOUND);
    let error: Option<String> =
        sqlx::query_scalar("SELECT error FROM track_spectra WHERE track_id = 1")
            .fetch_one(&f.st.db)
            .await
            .unwrap();
    assert!(error.is_some_and(|e| e.starts_with("transient: ")));
    // Not right away...
    assert_eq!(f.get(1, Some(&tok), None).await.0, StatusCode::NOT_FOUND);
    assert_eq!(builds_of(&path), 1);
    // ...but once the retry time has passed, and the file is back.
    write_wav(&p, 22_050, &tone(440.0, 1.0));
    sqlx::query("UPDATE track_spectra SET built_at = built_at - ? WHERE track_id = 1")
        .bind(crate::spectrum::RETRY_TRANSIENT_AFTER + 1)
        .execute(&f.st.db)
        .await
        .unwrap();
    let (s, _, b) = f.get(1, Some(&tok), None).await;
    assert_eq!(s, StatusCode::OK, "{}", String::from_utf8_lossy(&b));
    assert_eq!(builds_of(&path), 2);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_dropped_request_does_not_cancel_the_build() {
    let f = Fixture::new().await;
    let path = f.track(1, 440.0, 2.0).await;
    let st = f.st.clone();
    let req = tokio::spawn(async move { crate::spectrum::get_or_build(&st, 1).await });
    // Drop the request (a client timing out) once its build has started.
    for _ in 0..500 {
        if builds_of(&path) > 0 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(2)).await;
    }
    req.abort();
    for _ in 0..500 {
        if f.rows().await == 1 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    let has_data: bool =
        sqlx::query_scalar("SELECT data IS NOT NULL FROM track_spectra WHERE track_id = 1")
            .fetch_one(&f.st.db)
            .await
            .unwrap();
    assert!(has_data, "the build finished and was stored");
    assert_eq!(builds_of(&path), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn eviction_respects_cap() {
    let f = Fixture::new().await;
    let tok = f.token("ann").await;
    // One second is 24 + 25 * 34 = 874 bytes; the cap holds two.
    let cap = 2000i64;
    crate::db::set_setting(
        &f.st.db,
        "spectrum_cache_mb",
        &(cap as f64 / (1024.0 * 1024.0)).to_string(),
    )
    .await
    .unwrap();
    for id in 1..=3 {
        f.track(id, 200.0 * id as f32, 1.0).await;
    }
    for id in 1..=3i64 {
        assert_eq!(f.get(id, Some(&tok), None).await.0, StatusCode::OK);
        // Make each earlier row clearly older than the next.
        sqlx::query("UPDATE track_spectra SET used_at = used_at - 1000 * (4 - track_id)")
            .execute(&f.st.db)
            .await
            .unwrap();
    }
    let total: i64 = sqlx::query_scalar("SELECT SUM(bytes) FROM track_spectra")
        .fetch_one(&f.st.db)
        .await
        .unwrap();
    assert!(total <= cap, "{total}");
    let ids: Vec<i64> = sqlx::query_scalar("SELECT track_id FROM track_spectra ORDER BY track_id")
        .fetch_all(&f.st.db)
        .await
        .unwrap();
    assert_eq!(ids, vec![2, 3], "the least recently used row is gone");
}

#[tokio::test(flavor = "multi_thread")]
async fn track_delete_cascades() {
    let f = Fixture::new().await;
    let tok = f.token("ann").await;
    f.track(1, 440.0, 1.0).await;
    assert_eq!(f.get(1, Some(&tok), None).await.0, StatusCode::OK);
    assert_eq!(f.rows().await, 1);
    sqlx::query("DELETE FROM tracks WHERE id = 1")
        .execute(&f.st.db)
        .await
        .unwrap();
    assert_eq!(f.rows().await, 0);
}

/// Minimal WebSocket client: hello, then join `code`.
async fn ws_join(
    addr: SocketAddr,
    token: &str,
    code: &str,
) -> tokio_tungstenite::WebSocketStream<tokio_tungstenite::MaybeTlsStream<tokio::net::TcpStream>> {
    let (mut ws, _) =
        tokio_tungstenite::connect_async(format!("ws://{addr}/api/v1/ws?token={token}"))
            .await
            .unwrap();
    let send = |m: ClientMsg| WsMessage::text(serde_json::to_string(&m).unwrap());
    ws.send(send(ClientMsg::Hello {
        version: WS_PROTOCOL_VERSION,
        device_name: "test".into(),
        platform: "linux".into(),
    }))
    .await
    .unwrap();
    ws.send(send(ClientMsg::GroupJoin { code: code.into() }))
        .await
        .unwrap();
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    loop {
        let left = deadline.saturating_duration_since(tokio::time::Instant::now());
        let msg = tokio::time::timeout(left, ws.next())
            .await
            .expect("no GroupJoined")
            .expect("socket closed")
            .unwrap();
        if let WsMessage::Text(t) = msg {
            match serde_json::from_str::<ServerMsg>(t.as_str()).unwrap() {
                ServerMsg::GroupJoined { .. } => break,
                ServerMsg::Error { code, message } => panic!("join failed: {code} {message}"),
                _ => {}
            }
        }
    }
    ws
}

#[tokio::test(flavor = "multi_thread")]
async fn group_spectrum_guest_access() {
    let f = Fixture::new().await;
    for id in 1..=3 {
        f.track(id, 300.0 * id as f32, 1.0).await;
    }
    let host = f.token("host").await;
    crate::db::set_setting(&f.st.db, "guest_join_enabled", "true")
        .await
        .unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let app = crate::app(f.st.clone()).into_make_service_with_connect_info::<SocketAddr>();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let http = reqwest::Client::new();
    let url = |p: &str| format!("http://{addr}{p}");
    let r = http
        .post(url("/api/v1/group"))
        .bearer_auth(&host)
        .json(&serde_json::json!({ "mode": "listen_together", "track_ids": [1, 2] }))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status().as_u16(), 200);
    let code = r.json::<serde_json::Value>().await.unwrap()["code"]
        .as_str()
        .unwrap()
        .to_string();
    let r = http
        .post(url(&format!("/api/v1/group/{code}/guest")))
        .json(&serde_json::json!({ "name": "Gus" }))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status().as_u16(), 200);
    let guest = r.json::<serde_json::Value>().await.unwrap()["token"]
        .as_str()
        .unwrap()
        .to_string();
    let _socket = ws_join(addr, &guest, &code).await;
    let get = |path: String, token: Option<String>| {
        let http = http.clone();
        let u = url(&path);
        async move {
            let mut r = http.get(u);
            if let Some(t) = token {
                r = r.bearer_auth(t);
            }
            let r = r.send().await.unwrap();
            let s = r.status().as_u16();
            let ct = r
                .headers()
                .get(header::CONTENT_TYPE)
                .map(|v| v.to_str().unwrap().to_string());
            (s, ct, r.bytes().await.unwrap().to_vec())
        }
    };
    // Playing (1) and queued (2): the guest gets the body.
    for id in [1, 2] {
        let (s, ct, b) = get(
            format!("/api/v1/group/{code}/spectrum/{id}"),
            Some(guest.clone()),
        )
        .await;
        assert_eq!(s, 200, "{}", String::from_utf8_lossy(&b));
        assert_eq!(ct.as_deref(), Some("application/octet-stream"));
        assert!(parse_header(&b).is_some());
    }
    // Neither playing nor queued.
    let (s, _, _) = get(
        format!("/api/v1/group/{code}/spectrum/3"),
        Some(guest.clone()),
    )
    .await;
    assert_eq!(s, 403);
    // A guest token is not an account token.
    let (s, _, _) = get("/api/v1/tracks/1/spectrum".into(), Some(guest.clone())).await;
    assert_eq!(s, 401);
    // No token; unknown session.
    let (s, _, _) = get(format!("/api/v1/group/{code}/spectrum/1"), None).await;
    assert_eq!(s, 401);
    let (s, _, _) = get("/api/v1/group/ZZZZZZ/spectrum/1".into(), Some(host.clone())).await;
    assert_eq!(s, 404);
}
