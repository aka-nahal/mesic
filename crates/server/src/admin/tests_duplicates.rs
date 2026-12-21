//! Duplicate finder tests.
use super::duplicates::{find_groups, norm, title_key, Cand};
use super::tests::{call, get, post_form, setup, users, wav};
use crate::state::AppState;
use axum::http::{header, StatusCode};
use mesic_core::Id;

fn cand(id: Id, artist: &str, title: &str, album_id: Id, ms: i64, fmt: &str, br: i64) -> Cand {
    Cand {
        id,
        title: title.into(),
        artist: artist.into(),
        album: format!("Album {album_id}"),
        album_id,
        path: format!("/m/{id}.{fmt}"),
        format: fmt.into(),
        duration_ms: ms,
        bitrate: br,
        sample_rate: 44100,
        size: br * ms / 8,
    }
}

#[test]
fn normalizing() {
    assert_eq!(norm("  Rock & Roll!! "), "rock and roll");
    assert_eq!(norm("Don't Stop"), "don t stop");
    assert_eq!(title_key("Song (feat. Someone)"), "song");
    assert_eq!(title_key("Song ft. X"), "song");
    assert_eq!(title_key("Feat"), "feat");
    assert_eq!(title_key("Song (Live)"), "song live");
}

#[test]
fn grouping_and_best_copy() {
    let tracks = vec![
        cand(1, "Band", "Song", 10, 200_000, "mp3", 320),
        cand(2, "band", "song (feat. Guest)", 11, 201_500, "flac", 900),
        cand(3, "Band", "Song", 12, 260_000, "mp3", 320), // another recording
        cand(4, "Band", "Song (Live)", 10, 200_000, "mp3", 320),
        cand(5, "Other", "Song", 10, 200_000, "mp3", 320),
        cand(6, "Band", "Song", 10, 202_000, "mp3", 128),
    ];
    let g = find_groups(&tracks, false);
    assert_eq!(g.len(), 1);
    let ids: Vec<Id> = g[0].iter().map(|c| c.id).collect();
    assert_eq!(ids, vec![2, 1, 6], "lossless first, then by bitrate");
    // Same album only: 1 and 6 share album 10.
    let g = find_groups(&tracks, true);
    assert_eq!(g.len(), 1);
    let ids: Vec<Id> = g[0].iter().map(|c| c.id).collect();
    assert_eq!(ids, vec![1, 6]);
}

async fn settle(st: &AppState) {
    drop(st.scan_lock.lock().await);
    crate::scanner::run_scan(st).await.unwrap();
    drop(st.scan_lock.lock().await);
}

async fn ids(st: &AppState) -> Vec<(Id, String)> {
    sqlx::query_as("SELECT id, path FROM tracks ORDER BY id")
        .fetch_all(&st.db)
        .await
        .unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn page_and_remove() {
    let (_d, st) = setup().await;
    let (admin, _, user_id) = users(&st).await;
    let up = st.config.uploads_dir();
    std::fs::create_dir_all(up.join("a")).unwrap();
    std::fs::create_dir_all(up.join("b")).unwrap();
    std::fs::write(up.join("a/Song.wav"), wav(16000)).unwrap();
    std::fs::write(up.join("b/Song.wav"), wav(16000)).unwrap();
    std::fs::write(up.join("a/Other.wav"), wav(16000)).unwrap();
    settle(&st).await;
    let all = ids(&st).await;
    assert_eq!(all.len(), 3);

    let (s, _, body) = call(&st, get("/admin/duplicates", Some(&admin))).await;
    assert_eq!(s, StatusCode::OK);
    assert!(body.contains("Song"), "{body}");
    assert!(body.contains("2 copies"), "{body}");
    assert!(!body.contains(">Other<"));

    let song: Vec<Id> = all
        .iter()
        .filter(|(_, p)| p.ends_with("Song.wav"))
        .map(|(id, _)| *id)
        .collect();
    let (keep, gone) = (song[0], song[1]);
    let other = all
        .iter()
        .find(|(_, p)| p.ends_with("Other.wav"))
        .unwrap()
        .0;

    // User data on the copy that goes.
    sqlx::query("INSERT INTO likes (user_id, track_id, created_at) VALUES (?, ?, 0)")
        .bind(user_id)
        .bind(gone)
        .execute(&st.db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO plays (user_id, track_id, played_at) VALUES (?, ?, 0)")
        .bind(user_id)
        .bind(gone)
        .execute(&st.db)
        .await
        .unwrap();

    // Every copy, or a track that isn't a duplicate: refused, nothing changes.
    for form in [
        format!("id={keep}&id={gone}"),
        format!("id={gone}&id={other}"),
        String::new(),
    ] {
        let (s, h, _) = call(&st, post_form("/admin/duplicates", Some(&admin), &form)).await;
        assert_eq!(s, StatusCode::SEE_OTHER);
        let loc = h.get(header::LOCATION).unwrap().to_str().unwrap();
        assert!(loc.contains("msg=%21"), "{form}: {loc}");
        assert_eq!(ids(&st).await.len(), 3);
    }

    let (s, h, _) = call(
        &st,
        post_form("/admin/duplicates", Some(&admin), &format!("id={gone}")),
    )
    .await;
    assert_eq!(s, StatusCode::SEE_OTHER);
    let loc = h.get(header::LOCATION).unwrap().to_str().unwrap();
    assert!(!loc.contains("msg=%21"), "{loc}");
    let left: Vec<Id> = ids(&st).await.into_iter().map(|t| t.0).collect();
    assert_eq!(left, {
        let mut v = vec![keep, other];
        v.sort();
        v
    });
    let gone_path = all.iter().find(|t| t.0 == gone).unwrap().1.clone();
    assert!(!std::path::Path::new(&gone_path).exists());
    let in_trash = walk(&st.config.trash_dir());
    assert_eq!(in_trash.len(), 1, "{in_trash:?}");

    let liked: Vec<Id> = sqlx::query_scalar("SELECT track_id FROM likes WHERE user_id = ?")
        .bind(user_id)
        .fetch_all(&st.db)
        .await
        .unwrap();
    assert_eq!(liked, vec![keep]);
    let played: Vec<Id> = sqlx::query_scalar("SELECT track_id FROM plays WHERE user_id = ?")
        .bind(user_id)
        .fetch_all(&st.db)
        .await
        .unwrap();
    assert_eq!(played, vec![keep]);

    let (_, _, body) = call(&st, get("/admin/duplicates", Some(&admin))).await;
    assert!(body.contains("No duplicates"), "{body}");
}

#[tokio::test(flavor = "multi_thread")]
async fn admins_only() {
    let (_d, st) = setup().await;
    let (_, user, _) = users(&st).await;
    let (s, _, _) = call(&st, get("/admin/duplicates", Some(&user))).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    let (s, _, _) = call(&st, post_form("/admin/duplicates", Some(&user), "id=1")).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
}

fn walk(d: &std::path::Path) -> Vec<std::path::PathBuf> {
    let mut out = Vec::new();
    for e in std::fs::read_dir(d).into_iter().flatten().flatten() {
        let p = e.path();
        if p.is_dir() {
            out.extend(walk(&p));
        } else {
            out.push(p);
        }
    }
    out
}
