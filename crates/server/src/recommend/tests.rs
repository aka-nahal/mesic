use super::engine::{self, Rng, DIM};
use super::*;
use crate::config::Config;
use axum::body::Body;
use axum::http::{header, Request, StatusCode};
use mesic_core::{Role, User};
use std::process::Command;
use tower::ServiceExt;

const GENRES: [&str; 10] = [
    "Rock",
    "Electronic",
    "Jazz",
    "Ambient",
    "Pop",
    "Folk",
    "Hip-Hop",
    "Classical",
    "Indie",
    "Metal",
];

async fn setup() -> (tempfile::TempDir, AppState) {
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config::for_test(dir.path());
    std::fs::create_dir_all(&cfg.data_dir).unwrap();
    std::fs::create_dir_all(&cfg.music_dir).unwrap();
    let db = crate::db::open(&cfg.data_dir.join("t.db")).await.unwrap();
    (dir, AppState::new(db, cfg))
}

async fn user(st: &AppState, name: &str) -> (Id, String) {
    let id = crate::auth::create_user(st, name, "secret123", Role::User)
        .await
        .unwrap();
    let u = User {
        id,
        username: name.into(),
        role: Role::User,
    };
    (
        id,
        crate::auth::issue_access_token(st, &u, None, 0).unwrap(),
    )
}

/// 100 tracks: 10 genres x 2 artists x 1 album x 5 tracks. Track `id` has genre `(id-1)/10`;
/// vectors are a per-genre centre plus small noise (when `vectors`).
async fn fixture(st: &AppState, vectors: bool) {
    let mut rng = Rng::new(42);
    let centres: Vec<Vec<f32>> = (0..10)
        .map(|_| (0..DIM).map(|_| rng.f32() * 2.0 - 1.0).collect())
        .collect();
    let t = now();
    for a in 0..20i64 {
        sqlx::query("INSERT INTO artists(id, name, created_at) VALUES (?, ?, ?)")
            .bind(a + 1)
            .bind(format!("Artist {a}"))
            .bind(t)
            .execute(&st.db)
            .await
            .unwrap();
        sqlx::query("INSERT INTO albums(id, artist_id, title, year, genre, cover_id, added_at) VALUES (?, ?, ?, ?, ?, ?, ?)")
            .bind(a + 1).bind(a + 1).bind(format!("Album {a}")).bind(1980 + a).bind(GENRES[a as usize / 2])
            .bind(format!("cover{a}")).bind(t).execute(&st.db).await.unwrap();
    }
    for id in 1..=100i64 {
        let g = (id - 1) / 10;
        let artist = g * 2 + ((id - 1) % 10) / 5 + 1;
        sqlx::query("INSERT INTO tracks(id, path, mtime, size, title, artist_id, album_id, year, genre, duration_ms, cover_id, added_at, updated_at) \
            VALUES (?, ?, 0, 0, ?, ?, ?, ?, ?, 180000, ?, ?, ?)")
            .bind(id).bind(format!("/nonexistent/{id}.mp3")).bind(format!("Track {id}")).bind(artist).bind(artist)
            .bind(1980 + artist).bind(GENRES[g as usize]).bind(format!("cover{}", artist - 1)).bind(t).bind(t)
            .execute(&st.db).await.unwrap();
        if vectors {
            let v: Vec<f32> = centres[g as usize]
                .iter()
                .map(|c| c + (rng.f32() - 0.5) * 0.3)
                .collect();
            sqlx::query("INSERT INTO analysis(track_id, vector, analyzed_at) VALUES (?, ?, ?)")
                .bind(id)
                .bind(engine::encode(&v))
                .bind(t)
                .execute(&st.db)
                .await
                .unwrap();
        }
    }
}

fn genre_of(id: Id) -> i64 {
    (id - 1) / 10
}

async fn play(st: &AppState, user: Id, track: Id, skipped: bool, listened_ms: i64, at: i64) {
    sqlx::query("INSERT INTO plays(user_id, track_id, played_at, listened_ms, skipped) VALUES (?, ?, ?, ?, ?)")
        .bind(user).bind(track).bind(at).bind(listened_ms).bind(skipped).execute(&st.db).await.unwrap();
}

async fn call(st: &AppState, req: Request<Body>) -> (StatusCode, Vec<u8>) {
    let res = crate::app(st.clone()).oneshot(req).await.unwrap();
    let (p, b) = res.into_parts();
    (
        p.status,
        axum::body::to_bytes(b, usize::MAX).await.unwrap().to_vec(),
    )
}

fn req(method: &str, uri: &str, token: &str) -> Request<Body> {
    Request::builder()
        .method(method)
        .uri(uri)
        .header(header::AUTHORIZATION, format!("Bearer {token}"))
        .body(Body::empty())
        .unwrap()
}

fn assert_unique(ids: &[Id]) {
    let set: HashSet<_> = ids.iter().collect();
    assert_eq!(set.len(), ids.len(), "repeats in {ids:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn song_radio_unique_similar_and_respects_skips() {
    let (_d, st) = setup().await;
    fixture(&st, true).await;
    let (alice, token) = user(&st, "alice").await;
    let (bob, _) = user(&st, "bob").await;

    let ids = radio_ids(&st, alice, Seed::Track(1), 50, &[])
        .await
        .unwrap();
    assert!(ids.len() >= 25, "{}", ids.len());
    assert_unique(&ids);
    assert!(!ids.contains(&1));
    let same = ids[..10].iter().filter(|&&i| genre_of(i) == 0).count();
    assert!(same >= 8, "first 10 should be the seed's genre: {ids:?}");

    // HTTP, with exclude for endless paging.
    let (s, body) = call(
        &st,
        req(
            "GET",
            "/api/v1/radio?seed_track=1&limit=30&exclude=2,3",
            &token,
        ),
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    let tracks: Vec<Track> = serde_json::from_slice(&body).unwrap();
    assert_eq!(tracks.len(), 30);
    assert!(tracks.iter().all(|t| ![1, 2, 3].contains(&t.id)));
    let (s, _) = call(&st, req("GET", "/api/v1/radio?seed_track=9999", &token)).await;
    assert_eq!(s, StatusCode::NOT_FOUND);
    let (s, _) = call(&st, req("GET", "/api/v1/radio", &token)).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);

    // Alice skips three of the suggestions within 30 s: they disappear from her radio only.
    let skipped: Vec<Id> = ids[..3].to_vec();
    for &t in &skipped {
        play(&st, alice, t, true, 4000, now()).await;
    }
    for _ in 0..5 {
        let again = radio_ids(&st, alice, Seed::Track(1), 60, &[])
            .await
            .unwrap();
        assert!(again.len() >= 25);
        assert!(again.iter().all(|i| !skipped.contains(i)), "{again:?}");
    }
    let other = radio_ids(&st, bob, Seed::Track(1), 99, &[]).await.unwrap();
    assert!(skipped.iter().all(|i| other.contains(i)));

    // Artist and album radio.
    let ar = radio_ids(&st, alice, Seed::Artist(3), 40, &[])
        .await
        .unwrap();
    assert!(ar.len() >= 25);
    assert_unique(&ar);
    let al = radio_ids(&st, alice, Seed::Album(3), 40, &[])
        .await
        .unwrap();
    assert_unique(&al);
    assert!(
        al.iter().all(|&i| !(11..=15).contains(&i)),
        "album tracks excluded"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn radio_works_without_vectors_and_uses_colisten() {
    let (_d, st) = setup().await;
    fixture(&st, false).await;
    let (alice, _) = user(&st, "alice").await;
    let ids = radio_ids(&st, alice, Seed::Track(1), 50, &[])
        .await
        .unwrap();
    assert!(ids.len() >= 25);
    assert_unique(&ids);
    assert!(
        ids[..10].iter().filter(|&&i| genre_of(i) == 0).count() >= 8,
        "{ids:?}"
    );

    // Someone keeps playing track 77 right after track 1: co-listen lifts it in the radio.
    let (carol, _) = user(&st, "carol").await;
    for k in 0..6 {
        let t = now() - 86400 * k;
        play(&st, carol, 1, false, 180000, t).await;
        play(&st, carol, 77, false, 180000, t + 200).await;
    }
    let ids = radio_ids(&st, alice, Seed::Track(1), 50, &[])
        .await
        .unwrap();
    let pos = ids.iter().position(|&i| i == 77).unwrap();
    assert!(pos < 15, "co-listened track at {pos}: {ids:?}");
}

#[test]
fn kmeans_is_deterministic_and_separates_blobs() {
    let mut rng = Rng::new(7);
    let pts: Vec<Vec<f32>> = (0..60)
        .map(|i| {
            let c = (i % 3) as f32 * 10.0;
            (0..4).map(|_| c + rng.f32()).collect()
        })
        .collect();
    let refs: Vec<&[f32]> = pts.iter().map(|p| p.as_slice()).collect();
    let a = engine::kmeans(&refs, 3, 20, 99);
    let b = engine::kmeans(&refs, 3, 20, 99);
    assert_eq!(a, b);
    for i in 0..60 {
        for j in 0..60 {
            assert_eq!(a[i] == a[j], i % 3 == j % 3);
        }
    }
    assert_eq!(engine::kmeans(&refs[..2], 6, 5, 1).len(), 2);
    assert!(engine::kmeans(&[], 3, 5, 1).is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn mixes_discover_and_home() {
    let (_d, st) = setup().await;
    fixture(&st, true).await;
    let (alice, token) = user(&st, "alice").await;
    // Alice loves genres 0, 3 and 6 (first 4 tracks of each).
    let mut played = HashSet::new();
    for g in [0i64, 3, 6] {
        for k in 1..=4 {
            let id = g * 10 + k;
            played.insert(id);
            for r in 0..(5 - k) {
                play(&st, alice, id, false, 180000, now() - 3600 * (r + 1)).await;
            }
        }
    }
    let mixes = daily_mixes(&st, alice).await.unwrap();
    assert!(!mixes.is_empty() && mixes.len() <= 6, "{}", mixes.len());
    let mut all = vec![];
    for m in &mixes {
        let ids: Vec<Id> = m.tracks.iter().map(|t| t.id).collect();
        assert_unique(&ids);
        assert!(ids.len() >= 10, "{}: {ids:?}", m.title);
        assert!(!m.cover_ids.is_empty() && m.cover_ids.len() <= 4);
        // Fresh (unplayed) songs come from the cluster's genres.
        let genres: HashSet<i64> = ids
            .iter()
            .filter(|i| played.contains(i))
            .map(|&i| genre_of(i))
            .collect();
        let fresh: Vec<Id> = ids
            .iter()
            .copied()
            .filter(|i| !played.contains(i))
            .collect();
        assert!(!fresh.is_empty());
        let in_genre = fresh
            .iter()
            .filter(|&&i| genres.contains(&genre_of(i)))
            .count();
        assert!(in_genre >= 4, "{}: {ids:?}", m.title);
        all.extend(fresh);
    }
    assert_unique(&all);
    // Stable within the day.
    let again = daily_mixes(&st, alice).await.unwrap();
    assert_eq!(again, mixes);

    let dw = discover_weekly(&st, alice).await.unwrap().unwrap();
    assert_eq!(dw.tracks.len(), DISCOVER_TRACKS);
    let ids: Vec<Id> = dw.tracks.iter().map(|t| t.id).collect();
    assert_unique(&ids);
    assert!(ids.iter().all(|i| !played.contains(i)));
    let near = ids[..10]
        .iter()
        .filter(|&&i| [0, 3, 6].contains(&genre_of(i)))
        .count();
    assert!(near >= 7, "{ids:?}");

    let (s, body) = call(&st, req("GET", "/api/v1/home", &token)).await;
    assert_eq!(s, StatusCode::OK);
    let home: serde_json::Value = serde_json::from_slice(&body).unwrap();
    let mfy = home
        .as_array()
        .unwrap()
        .iter()
        .find(|s| s["id"] == "made_for_you")
        .unwrap();
    let items = mfy["items"].as_array().unwrap();
    assert_eq!(items.len(), mixes.len() + 1);
    assert_eq!(items[0]["kind"], "mix");
    let (s, body) = call(&st, req("GET", "/api/v1/mixes/daily-1", &token)).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(serde_json::from_slice::<Mix>(&body).unwrap(), mixes[0]);
    let (s, _) = call(&st, req("GET", "/api/v1/mixes/discover-weekly", &token)).await;
    assert_eq!(s, StatusCode::OK);

    // A new user without history gets no mixes.
    let (bob, _) = user(&st, "bob").await;
    assert!(daily_mixes(&st, bob).await.unwrap().is_empty());
    assert!(discover_weekly(&st, bob).await.unwrap().is_none());
}

#[test]
fn week_and_day_boundaries() {
    // 2026-12-07 is a Monday.
    let monday = 1_796_601_600; // 2026-12-07T00:00:00Z
    assert_eq!(week_start(monday), monday);
    assert_eq!(week_start(monday + 6 * 86400 + 86399), monday);
    assert_eq!(week_start(monday - 1), monday - 7 * 86400);
    assert_eq!(day_start(monday + 5000), monday);
}

#[tokio::test(flavor = "multi_thread")]
async fn smart_shuffle_marks_recommendations() {
    let (_d, st) = setup().await;
    fixture(&st, true).await;
    let (alice, token) = user(&st, "alice").await;
    let (_, bob_token) = user(&st, "bob").await;
    let t = now();
    sqlx::query("INSERT INTO playlists(id, owner_id, name, created_at, updated_at) VALUES (1, ?, 'p', ?, ?)")
        .bind(alice).bind(t).bind(t).execute(&st.db).await.unwrap();
    let list: Vec<Id> = (31..=42).collect();
    for (pos, id) in list.iter().enumerate() {
        sqlx::query("INSERT INTO playlist_tracks(playlist_id, position, track_id, added_at) VALUES (1, ?, ?, ?)")
            .bind(pos as i64).bind(id).bind(t).execute(&st.db).await.unwrap();
    }
    let (s, body) = call(
        &st,
        req("POST", "/api/v1/playlists/1/smart-shuffle", &token),
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    let items: Vec<ShuffleItem> = serde_json::from_slice(&body).unwrap();
    let recs: Vec<Id> = items
        .iter()
        .filter(|i| i.recommended)
        .map(|i| i.track.id)
        .collect();
    let own: Vec<Id> = items
        .iter()
        .filter(|i| !i.recommended)
        .map(|i| i.track.id)
        .collect();
    assert_eq!(recs.len(), 3);
    assert!(recs.iter().all(|r| !list.contains(r)));
    let mut sorted = own.clone();
    sorted.sort();
    assert_eq!(sorted, list);
    assert!(!items[0].recommended);
    let v: serde_json::Value = serde_json::from_slice(&body).unwrap();
    assert!(v[0]["title"].is_string() && v[0]["recommended"].is_boolean());
    // Private playlist of someone else.
    let (s, _) = call(
        &st,
        req("POST", "/api/v1/playlists/1/smart-shuffle", &bob_token),
    )
    .await;
    assert_eq!(s, StatusCode::NOT_FOUND);
}

#[tokio::test(flavor = "multi_thread")]
async fn autoplay_continues_from_recent() {
    let (_d, st) = setup().await;
    fixture(&st, true).await;
    let (alice, token) = user(&st, "alice").await;
    let (s, body) = call(
        &st,
        req("GET", "/api/v1/autoplay?after=51,52,53&limit=20", &token),
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    let tracks: Vec<Track> = serde_json::from_slice(&body).unwrap();
    assert_eq!(tracks.len(), 20);
    assert!(tracks.iter().all(|t| ![51, 52, 53].contains(&t.id)));
    let ids: Vec<Id> = tracks.iter().map(|t| t.id).collect();
    assert!(
        ids[..5].iter().filter(|&&i| genre_of(i) == 5).count() >= 4,
        "{ids:?}"
    );
    assert!(autoplay_ids(&st, alice, &[], 10, &[])
        .await
        .unwrap()
        .is_empty());
}

fn have_ffmpeg() -> bool {
    Command::new("ffmpeg")
        .arg("-version")
        .output()
        .is_ok_and(|o| o.status.success())
}

fn gen(out: &std::path::Path, src: &str, codec: &[&str]) {
    let ok = Command::new("ffmpeg")
        .args([
            "-nostdin",
            "-hide_banner",
            "-loglevel",
            "error",
            "-y",
            "-f",
            "lavfi",
            "-i",
            src,
        ])
        .args(codec)
        .arg(out)
        .status()
        .unwrap()
        .success();
    assert!(ok);
}

#[test]
fn analyze_real_files() {
    if !have_ffmpeg() {
        eprintln!("ffmpeg missing, skipping");
        return;
    }
    let dir = tempfile::tempdir().unwrap();
    let a = dir.path().join("a.flac");
    let b = dir.path().join("b.mp3");
    let c = dir.path().join("c.opus");
    gen(&a, "sine=frequency=220:duration=6", &["-c:a", "flac"]);
    gen(
        &b,
        "anoisesrc=color=pink:duration=6:amplitude=0.4",
        &["-c:a", "libmp3lame"],
    );
    gen(&c, "sine=frequency=1760:duration=6", &["-c:a", "libopus"]);
    let va = analyze_file(&a, "ffmpeg").unwrap();
    let vb = analyze_file(&b, "ffmpeg").unwrap();
    // Opus is not decodable by symphonia: decoded by the ffmpeg fallback.
    let vc = analyze_file(&c, "ffmpeg").unwrap();
    for v in [&va, &vb, &vc] {
        assert_eq!(v.len(), DIM);
    }
    assert!(engine::dist(&va, &vb) > 0.1);
    assert!(engine::dist(&va, &vc) > 0.01);
    assert!(analyze_file(&dir.path().join("missing.mp3"), "ffmpeg").is_err());
}

#[tokio::test(flavor = "multi_thread")]
async fn analysis_job_pause_resume_and_failures() {
    if !have_ffmpeg() {
        eprintln!("ffmpeg missing, skipping");
        return;
    }
    let (d, st) = setup().await;
    fixture(&st, false).await;
    sqlx::query("DELETE FROM tracks WHERE id > 3")
        .execute(&st.db)
        .await
        .unwrap();
    let a = d.path().join("a.flac");
    let b = d.path().join("b.ogg");
    gen(&a, "sine=frequency=330:duration=5", &["-c:a", "flac"]);
    gen(&b, "sine=frequency=660:duration=5", &["-c:a", "libvorbis"]);
    for (id, p) in [(1, &a), (2, &b)] {
        sqlx::query("UPDATE tracks SET path = ? WHERE id = ?")
            .bind(p.to_string_lossy().to_string())
            .bind(id)
            .execute(&st.db)
            .await
            .unwrap();
    }
    st.analysis.in_process.store(true, Ordering::Relaxed);
    pause(&st).await.unwrap();
    set_workers(&st, 2).await.unwrap();
    spawn(&st);
    tokio::time::sleep(Duration::from_millis(800)).await;
    let s = status(&st);
    assert!(s.paused && !s.running);
    assert_eq!((s.analyzed, s.failed, s.total, s.workers), (0, 0, 3, 2));

    resume(&st).await.unwrap();
    let t = Instant::now();
    loop {
        let s = status(&st);
        if s.analyzed + s.failed == 3 && !s.running {
            assert_eq!((s.analyzed, s.failed), (2, 1));
            assert!(!s.paused);
            break;
        }
        assert!(t.elapsed() < Duration::from_secs(60), "{s:?}");
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    let failed: Option<String> =
        sqlx::query_scalar("SELECT error FROM analysis WHERE track_id = 3")
            .fetch_one(&st.db)
            .await
            .unwrap();
    assert!(failed.is_some());
    // Persisted settings survive a restart.
    assert_eq!(
        crate::db::setting(&st.db, "analysis_paused")
            .await
            .as_deref(),
        Some("false")
    );
    assert_eq!(
        crate::db::setting(&st.db, "analysis_workers")
            .await
            .as_deref(),
        Some("2")
    );
    // The analysed tracks now drive the radio.
    let ix = index(&st).await.unwrap();
    assert_eq!(ix.analyzed(), 2);
}
