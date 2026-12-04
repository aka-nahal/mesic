//! HTTP-level tests for the Subsonic API.
use crate::config::Config;
use crate::state::AppState;
use axum::body::Body;
use axum::http::{header, Request, StatusCode};
use mesic_core::{Role, Tier};
use serde_json::Value;
use tower::ServiceExt;

async fn setup() -> (tempfile::TempDir, AppState) {
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config::for_test(dir.path());
    std::fs::create_dir_all(&cfg.data_dir).unwrap();
    std::fs::create_dir_all(&cfg.music_dir).unwrap();
    let db = crate::db::open(&cfg.data_dir.join("t.db")).await.unwrap();
    let st = AppState::new(db, cfg);
    crate::auth::create_user(&st, "alice", "account-pw", Role::User)
        .await
        .unwrap();
    for q in [
        "INSERT INTO artists(id, name, created_at) VALUES (1, 'The Band', 0), (2, 'Guest', 0)",
        "INSERT INTO albums(id, artist_id, title, year, genre, cover_id, added_at) VALUES (3, 1, 'First & Best', 2001, 'Rock', '0123456789abcdef0123456789abcdef', 0)",
        "INSERT INTO tracks(id, path, mtime, size, title, artist_id, album_id, track_no, disc_no, duration_ms, bitrate, format, added_at, updated_at) \
         VALUES (7, '/x/one.flac', 0, 5000, 'Song <One>', 2, 3, 1, 1, 61500, 900, 'flac', 0, 0), \
                (8, '/x/two.flac', 0, 5000, 'Song Two', 1, 3, 2, 1, 1000, 900, 'flac', 0, 0)",
    ] {
        sqlx::query(q).execute(&st.db).await.unwrap();
    }
    (dir, st)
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

const AUTH: &str = "u=alice&p=account-pw&c=test&v=1.16.1";

/// GET /rest/<method> with f=json; returns the `subsonic-response` object.
async fn rest(st: &AppState, method: &str, query: &str) -> Value {
    let uri = format!("/rest/{method}?{query}&f=json");
    let (s, h, b) = call(st, Request::get(uri).body(Body::empty()).unwrap()).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(h[header::CONTENT_TYPE], "application/json");
    let v: Value = serde_json::from_slice(&b).unwrap();
    v["subsonic-response"].clone()
}

fn md5(s: &str) -> String {
    super::auth::md5_hex(s)
}

#[tokio::test(flavor = "multi_thread")]
async fn auth_modes() {
    let (_d, st) = setup().await;
    // Plain and hex-encoded account password.
    let r = rest(&st, "ping", AUTH).await;
    assert_eq!(r["status"], "ok");
    assert_eq!(r["version"], "1.16.1");
    assert_eq!(r["type"], "mesic");
    assert_eq!(r["openSubsonic"], true);
    let enc = hex::encode("account-pw");
    assert_eq!(
        rest(&st, "ping.view", &format!("u=alice&p=enc:{enc}")).await["status"],
        "ok"
    );

    // Bad credentials → 40; missing → 10; unknown user → 40.
    let r = rest(&st, "ping", "u=alice&p=nope").await;
    assert_eq!(
        (r["status"].as_str(), r["error"]["code"].as_i64()),
        (Some("failed"), Some(40))
    );
    assert_eq!(rest(&st, "ping", "u=alice").await["error"]["code"], 10);
    assert_eq!(rest(&st, "ping", "p=x").await["error"]["code"], 10);
    assert_eq!(rest(&st, "ping", "u=bob&p=x").await["error"]["code"], 40);

    // Token auth needs the app password; without it → 40.
    let salt = "c19b2d";
    let t = md5(&format!("account-pw{salt}"));
    assert_eq!(
        rest(&st, "ping", &format!("u=alice&t={t}&s={salt}")).await["error"]["code"],
        40
    );

    // Set the app password through the JSON API (Bearer JWT).
    let body =
        serde_json::json!({ "username": "alice", "password": "account-pw", "device_name": "t" });
    let req = Request::post("/api/v1/auth/login")
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from(body.to_string()))
        .unwrap();
    let tok: mesic_core::TokenPair = serde_json::from_slice(&call(&st, req).await.2).unwrap();
    let req = Request::post("/api/v1/me/subsonic-password")
        .header(
            header::AUTHORIZATION,
            format!("Bearer {}", tok.access_token),
        )
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from(r#"{"password":"app-secret-1"}"#))
        .unwrap();
    let (s, _, b) = call(&st, req).await;
    assert_eq!(s, StatusCode::OK, "{}", String::from_utf8_lossy(&b));
    let stored: String =
        sqlx::query_scalar("SELECT subsonic_password FROM users WHERE username = 'alice'")
            .fetch_one(&st.db)
            .await
            .unwrap();
    assert!(!stored.contains("app-secret-1"), "encrypted at rest");

    let t = md5(&format!("app-secret-1{salt}"));
    assert_eq!(
        rest(&st, "ping", &format!("u=alice&t={t}&s={salt}")).await["status"],
        "ok"
    );
    assert_eq!(
        rest(
            &st,
            "ping",
            &format!("u=alice&t={}&s={salt}", t.to_uppercase())
        )
        .await["status"],
        "ok"
    );
    assert_eq!(
        rest(&st, "ping", &format!("u=alice&t={t}&s=other")).await["error"]["code"],
        40
    );
    // App password also works as `p` and as an OpenSubsonic apiKey.
    assert_eq!(
        rest(&st, "ping", "u=alice&p=app-secret-1").await["status"],
        "ok"
    );
    assert_eq!(
        rest(&st, "ping", "apiKey=app-secret-1").await["status"],
        "ok"
    );
    assert_eq!(rest(&st, "ping", "apiKey=wrong").await["error"]["code"], 44);

    // POST form parameters.
    let req = Request::post("/rest/ping.view")
        .header(header::CONTENT_TYPE, "application/x-www-form-urlencoded")
        .body(Body::from(format!("{AUTH}&f=json")))
        .unwrap();
    let v: Value = serde_json::from_slice(&call(&st, req).await.2).unwrap();
    assert_eq!(v["subsonic-response"]["status"], "ok");

    // Extensions need no auth; admin-only endpoints → 50.
    let r = rest(&st, "getOpenSubsonicExtensions", "").await;
    assert!(r["openSubsonicExtensions"].as_array().unwrap().len() >= 2);
    assert_eq!(rest(&st, "startScan", AUTH).await["error"]["code"], 50);
}

#[tokio::test(flavor = "multi_thread")]
async fn browse_shapes() {
    let (_d, st) = setup().await;
    let r = rest(&st, "getAlbum", &format!("{AUTH}&id=al-3")).await;
    let a = &r["album"];
    assert_eq!(a["id"], "al-3");
    assert_eq!(a["name"], "First & Best");
    assert_eq!(a["artist"], "The Band");
    assert_eq!(a["artistId"], "ar-1");
    assert_eq!(a["songCount"], 2);
    assert_eq!(a["duration"], 63);
    assert_eq!(a["year"], 2001);
    assert_eq!(a["coverArt"], "0123456789abcdef0123456789abcdef");
    let songs = a["song"].as_array().unwrap();
    assert_eq!(songs.len(), 2);
    let s = &songs[0];
    assert_eq!(s["id"], "tr-7");
    assert_eq!(s["parent"], "al-3");
    assert_eq!(s["isDir"], false);
    assert_eq!(s["title"], "Song <One>");
    assert_eq!(s["artist"], "Guest");
    assert_eq!(s["albumId"], "al-3");
    assert_eq!(s["duration"], 62);
    assert_eq!(s["suffix"], "flac");
    assert_eq!(s["contentType"], "audio/flac");
    assert_eq!(s["transcodedSuffix"], "m4a");
    assert_eq!(s["genre"], "Rock");
    assert_eq!(s["coverArt"], a["coverArt"]);
    assert_eq!(s["created"], "1970-01-01T00:00:00Z");
    assert!(s.get("starred").is_none());

    assert_eq!(
        rest(&st, "getAlbum", &format!("{AUTH}&id=al-99")).await["error"]["code"],
        70
    );
    assert_eq!(
        rest(&st, "getAlbum", &format!("{AUTH}&id=ar-1")).await["error"]["code"],
        70
    );
    assert_eq!(rest(&st, "getAlbum", AUTH).await["error"]["code"], 10);

    let r = rest(&st, "getArtists", AUTH).await;
    let idx = r["artists"]["index"].as_array().unwrap();
    assert_eq!(idx.len(), 1, "only artists with albums");
    assert_eq!(idx[0]["name"], "B", "'The' is ignored");
    assert_eq!(idx[0]["artist"][0]["albumCount"], 1);
    let r = rest(&st, "getArtist", &format!("{AUTH}&id=ar-1")).await;
    assert_eq!(r["artist"]["album"][0]["id"], "al-3");
    assert_eq!(
        rest(&st, "getSong", &format!("{AUTH}&id=tr-8")).await["song"]["title"],
        "Song Two"
    );
    let r = rest(
        &st,
        "getAlbumList2",
        &format!("{AUTH}&type=byYear&fromYear=2010&toYear=1990"),
    )
    .await;
    assert_eq!(r["albumList2"]["album"].as_array().unwrap().len(), 1);
    let r = rest(
        &st,
        "getAlbumList2",
        &format!("{AUTH}&type=byGenre&genre=rock"),
    )
    .await;
    assert_eq!(r["albumList2"]["album"].as_array().unwrap().len(), 1);
    let r = rest(&st, "getGenres", AUTH).await;
    assert_eq!(r["genres"]["genre"][0]["value"], "Rock");
    assert_eq!(r["genres"]["genre"][0]["songCount"], 2);

    let r = rest(&st, "search3", &format!("{AUTH}&query=song%20tw")).await;
    assert_eq!(r["searchResult3"]["song"][0]["id"], "tr-8");
    let r = rest(
        &st,
        "search3",
        &format!("{AUTH}&query=%22%22&songCount=1&songOffset=1"),
    )
    .await;
    assert_eq!(
        r["searchResult3"]["song"][0]["id"], "tr-8",
        "empty query pages everything"
    );
    assert_eq!(r["searchResult3"]["album"].as_array().unwrap().len(), 1);

    // Star, scrobble, playlists.
    assert_eq!(
        rest(&st, "star", &format!("{AUTH}&id=tr-7&albumId=al-3")).await["status"],
        "ok"
    );
    let r = rest(&st, "getStarred2", AUTH).await;
    assert_eq!(r["starred2"]["song"][0]["id"], "tr-7");
    assert!(r["starred2"]["song"][0]["starred"].is_string());
    assert_eq!(r["starred2"]["album"][0]["id"], "al-3");
    rest(&st, "unstar", &format!("{AUTH}&id=tr-7")).await;
    assert!(rest(&st, "getStarred2", AUTH).await["starred2"]["song"]
        .as_array()
        .unwrap()
        .is_empty());
    assert_eq!(
        rest(&st, "star", &format!("{AUTH}&id=tr-99")).await["error"]["code"],
        70
    );

    rest(&st, "scrobble", &format!("{AUTH}&id=tr-8&submission=true")).await;
    rest(&st, "scrobble", &format!("{AUTH}&id=tr-8&submission=false")).await;
    assert_eq!(
        rest(&st, "getSong", &format!("{AUTH}&id=tr-8")).await["song"]["playCount"],
        1
    );

    let r = rest(
        &st,
        "createPlaylist",
        &format!("{AUTH}&name=Mix&songId=tr-8&songId=tr-7"),
    )
    .await;
    let pl = &r["playlist"];
    assert_eq!(
        (pl["songCount"].as_i64(), pl["owner"].as_str()),
        (Some(2), Some("alice"))
    );
    let pid = pl["id"].as_str().unwrap().to_string();
    rest(
        &st,
        "updatePlaylist",
        &format!("{AUTH}&playlistId={pid}&name=Mix2&songIndexToRemove=0&songIdToAdd=tr-8&songIdToAdd=tr-8"),
    )
    .await;
    let r = rest(&st, "getPlaylist", &format!("{AUTH}&id={pid}")).await;
    let ids: Vec<_> = r["playlist"]["entry"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| e["id"].as_str().unwrap())
        .collect();
    assert_eq!(ids, ["tr-7", "tr-8", "tr-8"]);
    assert_eq!(r["playlist"]["name"], "Mix2");
    assert_eq!(
        rest(&st, "getPlaylists", AUTH).await["playlists"]["playlist"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
    crate::auth::create_user(&st, "eve", "eve-pw", Role::User)
        .await
        .unwrap();
    assert_eq!(
        rest(&st, "deletePlaylist", &format!("u=eve&p=eve-pw&id={pid}")).await["error"]["code"],
        70,
        "private playlist is invisible to others"
    );
    rest(&st, "deletePlaylist", &format!("{AUTH}&id={pid}")).await;
    assert!(
        rest(&st, "getPlaylists", AUTH).await["playlists"]["playlist"]
            .as_array()
            .unwrap()
            .is_empty()
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn xml_is_well_formed() {
    let (_d, st) = setup().await;
    for (method, extra) in [
        ("getAlbum", "&id=al-3"),
        ("getArtists", ""),
        ("getGenres", ""),
        ("getUser", "&username=alice"),
        ("getAlbum", "&id=al-404"),
    ] {
        let uri = format!("/rest/{method}?{AUTH}{extra}");
        let (s, h, b) = call(&st, Request::get(uri).body(Body::empty()).unwrap()).await;
        assert_eq!(s, StatusCode::OK);
        assert!(h[header::CONTENT_TYPE].to_str().unwrap().contains("xml"));
        let text = String::from_utf8(b).unwrap();
        let doc = roxmltree::Document::parse(&text).unwrap_or_else(|e| panic!("{e}: {text}"));
        let root = doc.root_element();
        assert_eq!(root.tag_name().name(), "subsonic-response");
        assert_eq!(
            root.tag_name().namespace(),
            Some("http://subsonic.org/restapi")
        );
        assert_eq!(root.attribute("version"), Some("1.16.1"));
        if method == "getAlbum" && extra == "&id=al-3" {
            let album = root.first_element_child().unwrap();
            assert_eq!(album.tag_name().name(), "album");
            assert_eq!(album.attribute("name"), Some("First & Best"));
            let songs: Vec<_> = album
                .children()
                .filter(|n| n.has_tag_name("song"))
                .collect();
            assert_eq!(songs.len(), 2);
            assert_eq!(songs[0].attribute("title"), Some("Song <One>"));
        }
        if method == "getGenres" {
            let g = root
                .descendants()
                .find(|n| n.has_tag_name("genre"))
                .unwrap();
            assert_eq!(
                (g.text(), g.attribute("songCount")),
                (Some("Rock"), Some("2"))
            );
        }
        if extra == "&id=al-404" {
            assert_eq!(root.attribute("status"), Some("failed"));
            let e = root.first_element_child().unwrap();
            assert_eq!(
                (e.tag_name().name(), e.attribute("code")),
                ("error", Some("70"))
            );
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn stream_tiers_and_range() {
    let (_d, st) = setup().await;
    let data: Vec<u8> = (0..5000u32).map(|i| (i % 251) as u8).collect();
    for (tier, fill) in [
        (Tier::Normal, None),
        (Tier::Low, Some(1u8)),
        (Tier::High, Some(2u8)),
    ] {
        let f = crate::transcode::tier_path(&st, 7, tier);
        std::fs::create_dir_all(f.parent().unwrap()).unwrap();
        match fill {
            None => std::fs::write(&f, &data).unwrap(),
            Some(b) => std::fs::write(&f, [b; 10]).unwrap(),
        }
    }
    let req = |q: &str, range: Option<&str>| {
        let mut r = Request::get(format!("/rest/stream.view?{AUTH}&id=tr-7{q}"));
        if let Some(rg) = range {
            r = r.header(header::RANGE, rg);
        }
        r.body(Body::empty()).unwrap()
    };
    let (s, h, b) = call(&st, req("", Some("bytes=1000-"))).await;
    assert_eq!(s, StatusCode::PARTIAL_CONTENT);
    assert_eq!(b, data[1000..]);
    assert_eq!(h[header::CONTENT_RANGE], "bytes 1000-4999/5000");
    assert_eq!(h[header::CONTENT_TYPE], "audio/mp4");
    let (s, _, b) = call(&st, req("&maxBitRate=128", None)).await;
    assert_eq!((s, b.len()), (StatusCode::OK, 5000));
    assert_eq!(call(&st, req("&maxBitRate=96", None)).await.2, [1u8; 10]);
    assert_eq!(call(&st, req("&maxBitRate=320", None)).await.2, [2u8; 10]);
    // format=raw falls back to a tier while originals are off.
    assert_eq!(call(&st, req("&format=raw", None)).await.2.len(), 5000);
    // Errors use the Subsonic envelope.
    let (s, _, b) = call(
        &st,
        Request::get(format!("/rest/stream?{AUTH}&id=tr-404&f=json"))
            .body(Body::empty())
            .unwrap(),
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    let v: Value = serde_json::from_slice(&b).unwrap();
    assert_eq!(v["subsonic-response"]["error"]["code"], 70);
    // download = normal tier with attachment header.
    let (s, h, b) = call(
        &st,
        Request::get(format!("/rest/download?{AUTH}&id=tr-7"))
            .body(Body::empty())
            .unwrap(),
    )
    .await;
    assert_eq!((s, b.len()), (StatusCode::OK, 5000));
    assert!(h[header::CONTENT_DISPOSITION]
        .to_str()
        .unwrap()
        .contains(".m4a"));
    assert_eq!(
        st.active_streams.load(std::sync::atomic::Ordering::Relaxed),
        0
    );
}

/// Wrong apiKeys are throttled like wrong passwords (per client IP), so app passwords can't be
/// guessed without limit.
#[tokio::test(flavor = "multi_thread")]
async fn api_key_guessing_is_rate_limited() {
    let (_d, st) = setup().await;
    let alice: mesic_core::Id = sqlx::query_scalar("SELECT id FROM users WHERE username = 'alice'")
        .fetch_one(&st.db)
        .await
        .unwrap();
    super::auth::set_subsonic_password(&st, alice, Some("right-key-1"))
        .await
        .unwrap();
    for i in 0..10 {
        let r = rest(&st, "ping", &format!("apiKey=guess{i}")).await;
        assert_eq!(r["error"]["code"], 44, "attempt {i}");
    }
    // Over the limit even the right key is refused for this client for a minute.
    let r = rest(&st, "ping", "apiKey=right-key-1").await;
    assert_eq!(r["status"], "failed");
    assert!(r["error"]["message"]
        .as_str()
        .unwrap()
        .contains("Too many attempts"));
}

/// Two users may pick the same app password: setting it never fails (no 500, no oracle),
/// and the ambiguous key is not accepted as an apiKey for either.
#[tokio::test(flavor = "multi_thread")]
async fn duplicate_app_password_is_no_oracle() {
    let (_d, st) = setup().await;
    let bob = crate::auth::create_user(&st, "bob", "bob-pw-1", Role::User)
        .await
        .unwrap();
    let alice: mesic_core::Id = sqlx::query_scalar("SELECT id FROM users WHERE username = 'alice'")
        .fetch_one(&st.db)
        .await
        .unwrap();
    super::auth::set_subsonic_password(&st, alice, Some("password1"))
        .await
        .unwrap();
    super::auth::set_subsonic_password(&st, bob, Some("password1"))
        .await
        .unwrap();
    assert_eq!(
        rest(&st, "ping", "apiKey=password1").await["error"]["code"],
        44
    );
    // Username-based mechanisms still work for both.
    assert_eq!(rest(&st, "ping", "u=bob&p=password1").await["status"], "ok");
    assert_eq!(
        rest(&st, "ping", "u=alice&p=password1").await["status"],
        "ok"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn search_ignores_control_chars_and_ids_are_trimmed() {
    let (_d, st) = setup().await;
    let r = rest(&st, "search3", &format!("{AUTH}&query=Song%00Two")).await;
    assert_eq!(r["status"], "ok", "{r}");
    assert!(super::want(" tr-1", super::Kind::Playlist).is_err());
    assert_eq!(super::want(" pl-4", super::Kind::Playlist).unwrap(), 4);
}
