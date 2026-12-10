//! File manager and metadata lookup tests (tower oneshot, mock MusicBrainz server).
use super::files::{self, FsError, Root};
use super::tests::{call, get, post_form, req, setup, users, wav};
use crate::state::AppState;
use axum::body::Body;
use axum::http::{header, Method, StatusCode};
use mesic_core::Id;
use std::path::Path;

/// Waits for any running scan, scans once more, and waits again (deterministic DB state).
async fn settle(st: &AppState) {
    drop(st.scan_lock.lock().await);
    crate::scanner::run_scan(st).await.unwrap();
    drop(st.scan_lock.lock().await);
}

fn form(pairs: &[(&str, &str)]) -> String {
    let mut s = form_urlencoded::Serializer::new(String::new());
    for (k, v) in pairs {
        s.append_pair(k, v);
    }
    s.finish()
}

/// Runs a file action: (status, body), where a redirect's body is its decoded Location.
async fn op(st: &AppState, cookie: &str, pairs: &[(&str, &str)]) -> (StatusCode, String) {
    let (s, h, body) = call(st, post_form("/admin/files", Some(cookie), &form(pairs))).await;
    match h.get(header::LOCATION) {
        Some(l) => (
            s,
            form_urlencoded::parse(l.as_bytes())
                .map(|(k, v)| format!("{k}={v}"))
                .collect::<Vec<_>>()
                .join("&"),
        ),
        None => (s, body),
    }
}

/// A refused action: back to the folder with an error flash.
fn refused(r: &(StatusCode, String)) -> bool {
    r.0 == StatusCode::SEE_OTHER && r.1.contains("msg=!")
}

async fn tracks(st: &AppState) -> Vec<(Id, String)> {
    sqlx::query_as("SELECT id, path FROM tracks ORDER BY id")
        .fetch_all(&st.db)
        .await
        .unwrap()
}

fn s(p: &Path) -> String {
    p.to_str().unwrap().to_string()
}

#[tokio::test(flavor = "multi_thread")]
async fn path_confinement() {
    let (_d, st) = setup().await;
    let (admin, _, _) = users(&st).await;
    let cfg = &st.config;
    let up = cfg.uploads_dir();
    std::fs::create_dir_all(up.join("d")).unwrap();
    std::fs::write(up.join("d/a.wav"), wav(100)).unwrap();
    let outside = _d.path().join("outside");
    std::fs::create_dir_all(&outside).unwrap();
    std::fs::write(outside.join("secret.txt"), b"keep").unwrap();
    std::os::unix::fs::symlink(&outside, up.join("out")).unwrap();
    std::os::unix::fs::symlink(up.join("self"), up.join("self")).unwrap();
    std::os::unix::fs::symlink("..", up.join("d/back")).unwrap();

    for rel in [
        "..", "../data", "/etc", "d/../..", "d//a.wav", "a\0b", "./d", ".hidden",
    ] {
        assert!(
            matches!(
                files::resolve(cfg, Root::Uploads, rel),
                Err(FsError::Bad(_))
            ),
            "{rel:?}"
        );
    }
    assert!(matches!(
        files::resolve(cfg, Root::Uploads, "out"),
        Err(FsError::Bad(_))
    ));
    assert!(matches!(
        files::resolve(cfg, Root::Uploads, "out/secret.txt"),
        Err(FsError::Bad(_))
    ));
    assert!(matches!(
        files::resolve(cfg, Root::Uploads, "self"),
        Err(FsError::Bad(_))
    ));
    assert!(files::resolve(cfg, Root::Uploads, "d/a.wav").is_ok());

    // Over HTTP: every refused request leaves everything in place.
    let cases: Vec<Vec<(&str, &str)>> = vec![
        vec![
            ("root", "uploads"),
            ("path", ""),
            ("op", "delete"),
            ("item", "../data"),
        ],
        vec![
            ("root", "uploads"),
            ("path", "/etc"),
            ("op", "delete"),
            ("item", "passwd"),
        ],
        vec![
            ("root", "uploads"),
            ("path", ""),
            ("op", "delete"),
            ("item", "out"),
        ],
        vec![
            ("root", "uploads"),
            ("path", "out"),
            ("op", "delete"),
            ("item", "secret.txt"),
        ],
        vec![
            ("root", "uploads"),
            ("path", ""),
            ("op", "move"),
            ("item", "self"),
            ("dest", "uploads/d"),
        ],
        vec![
            ("root", "uploads"),
            ("path", ""),
            ("op", "rename"),
            ("item", "d"),
            ("name", "../x"),
        ],
        vec![
            ("root", "uploads"),
            ("path", ""),
            ("op", "mkdir"),
            ("name", "a/b"),
        ],
        vec![
            ("root", "uploads"),
            ("path", "d"),
            ("op", "copy"),
            ("item", "a.wav"),
            ("dest", "uploads/../.."),
        ],
        // A folder holding a link loop is not copied (links are never followed).
        vec![
            ("root", "uploads"),
            ("path", ""),
            ("op", "copy"),
            ("item", "d"),
            ("dest", "music"),
        ],
        vec![
            ("root", "uploads"),
            ("path", ""),
            ("op", "move"),
            ("item", "d"),
            ("dest", "uploads/d"),
        ],
    ];
    for c in &cases {
        let r = op(&st, &admin, c).await;
        assert!(refused(&r), "{c:?}: {r:?}");
    }
    let (status, _, _) = call(&st, get("/admin/files?root=uploads&path=out", Some(&admin))).await;
    assert_eq!(
        status,
        StatusCode::BAD_REQUEST,
        "refused; the root listing is shown instead"
    );
    let (_, _, body) = call(&st, get("/admin/files?root=uploads&path=out", Some(&admin))).await;
    assert!(body.contains("outside the folder"), "{body}");
    assert_eq!(std::fs::read(outside.join("secret.txt")).unwrap(), b"keep");
    assert!(up.join("d/a.wav").exists() && up.join("d/back").exists());
    assert_eq!(std::fs::read_dir(&cfg.music_dir).unwrap().count(), 0);
    assert!(!cfg.trash_dir().exists() || std::fs::read_dir(cfg.trash_dir()).unwrap().count() == 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn file_ops_keep_library_consistent() {
    let (_d, st) = setup().await;
    let (admin, _, _) = users(&st).await;
    let up = st.config.uploads_dir();
    std::fs::create_dir_all(up.join("Art/Alb")).unwrap();
    std::fs::write(up.join("Art/Alb/song.wav"), wav(8000)).unwrap();
    settle(&st).await;
    let id1 = tracks(&st).await[0].0;
    sqlx::query("INSERT INTO likes(user_id, track_id, created_at) VALUES (1, ?, 0)")
        .bind(id1)
        .execute(&st.db)
        .await
        .unwrap();
    let likes = || async {
        sqlx::query_scalar::<_, Id>("SELECT track_id FROM likes")
            .fetch_all(&st.db)
            .await
            .unwrap()
    };

    // The page lists the folder and links the library track.
    let (s0, _, body) = call(
        &st,
        get("/admin/files?root=uploads&path=Art/Alb", Some(&admin)),
    )
    .await;
    assert_eq!(s0, StatusCode::OK);
    assert!(
        body.contains("song.wav") && body.contains(&format!("/admin/library/track/{id1}")),
        "{body}"
    );

    // Rename: same id, same likes.
    let (s1, _) = op(
        &st,
        &admin,
        &[
            ("root", "uploads"),
            ("path", "Art/Alb"),
            ("op", "rename"),
            ("item", "song.wav"),
            ("name", "renamed.wav"),
        ],
    )
    .await;
    assert_eq!(s1, StatusCode::SEE_OTHER);
    settle(&st).await;
    assert_eq!(
        tracks(&st).await,
        vec![(id1, s(&up.join("Art/Alb/renamed.wav")))]
    );
    assert_eq!(likes().await, vec![id1]);

    // Move to the uploads root: same id.
    let (s2, _) = op(
        &st,
        &admin,
        &[
            ("root", "uploads"),
            ("path", "Art/Alb"),
            ("op", "move"),
            ("item", "renamed.wav"),
            ("dest", "uploads"),
        ],
    )
    .await;
    assert_eq!(s2, StatusCode::SEE_OTHER);
    settle(&st).await;
    assert_eq!(tracks(&st).await, vec![(id1, s(&up.join("renamed.wav")))]);
    assert_eq!(likes().await, vec![id1]);

    // Copy: a new track; the original keeps its id (no content-based "rename" match).
    let (s3, _) = op(
        &st,
        &admin,
        &[
            ("root", "uploads"),
            ("path", ""),
            ("op", "copy"),
            ("item", "renamed.wav"),
            ("dest", "uploads/Art"),
        ],
    )
    .await;
    assert_eq!(s3, StatusCode::SEE_OTHER);
    settle(&st).await;
    let t = tracks(&st).await;
    assert_eq!(t.len(), 2, "{t:?}");
    assert_eq!(t[0], (id1, s(&up.join("renamed.wav"))));
    let id2 = t[1].0;
    assert_ne!(id2, id1);
    assert_eq!(t[1].1, s(&up.join("Art/renamed.wav")));
    assert_eq!(likes().await, vec![id1]);

    // Never overwrite: 409 and nothing changed.
    let before = std::fs::read(up.join("Art/renamed.wav")).unwrap();
    std::fs::write(up.join("renamed.wav"), wav(9000)).unwrap();
    let (s4, body) = op(
        &st,
        &admin,
        &[
            ("root", "uploads"),
            ("path", ""),
            ("op", "copy"),
            ("item", "renamed.wav"),
            ("dest", "uploads/Art"),
        ],
    )
    .await;
    assert!(refused(&(s4, body.clone())), "{body}");
    assert!(body.contains("already exists"));
    let r4b = op(
        &st,
        &admin,
        &[
            ("root", "uploads"),
            ("path", ""),
            ("op", "rename"),
            ("item", "renamed.wav"),
            ("name", "Art"),
        ],
    )
    .await;
    assert!(refused(&r4b), "{r4b:?}");
    assert_eq!(std::fs::read(up.join("Art/renamed.wav")).unwrap(), before);
    settle(&st).await;
    let id1 = tracks(&st)
        .await
        .iter()
        .find(|t| t.1 == s(&up.join("renamed.wav")))
        .unwrap()
        .0;

    // Cross-root move of a folder (uploads -> MUSIC_DIR): the copy's id moves along.
    let (s5, _) = op(
        &st,
        &admin,
        &[
            ("root", "uploads"),
            ("path", ""),
            ("op", "move"),
            ("item", "Art"),
            ("dest", "music"),
        ],
    )
    .await;
    assert_eq!(s5, StatusCode::SEE_OTHER);
    settle(&st).await;
    let moved = st.config.music_dir.join("Art/renamed.wav");
    assert!(moved.exists());
    assert!(tracks(&st).await.contains(&(id2, s(&moved))));

    // Delete: into the trash, the track is gone (the trash is never scanned).
    let (s6, _) = op(
        &st,
        &admin,
        &[
            ("root", "uploads"),
            ("path", ""),
            ("op", "delete"),
            ("item", "renamed.wav"),
        ],
    )
    .await;
    assert_eq!(s6, StatusCode::SEE_OTHER);
    settle(&st).await;
    assert_eq!(tracks(&st).await, vec![(id2, s(&moved))]);
    let trash = st.config.trash_dir();
    let batch: Vec<String> = std::fs::read_dir(&trash)
        .unwrap()
        .map(|e| e.unwrap().file_name().into_string().unwrap())
        .collect();
    assert_eq!(batch.len(), 1);
    assert!(batch[0].ends_with("-uploads"), "{batch:?}");
    assert!(trash.join(&batch[0]).join("renamed.wav").exists());
    let (_, _, page) = call(
        &st,
        get(
            &format!("/admin/files?root=trash&path={}", batch[0]),
            Some(&admin),
        ),
    )
    .await;
    assert!(
        page.contains("renamed.wav") && page.contains("Restore to"),
        "{page}"
    );

    // Restore = move it back; it is a library track again.
    let (s7, _) = op(
        &st,
        &admin,
        &[
            ("root", "trash"),
            ("path", &batch[0]),
            ("op", "move"),
            ("item", "renamed.wav"),
            ("dest", "uploads"),
        ],
    )
    .await;
    assert_eq!(s7, StatusCode::SEE_OTHER);
    settle(&st).await;
    assert!(tracks(&st)
        .await
        .iter()
        .any(|t| t.1 == s(&up.join("renamed.wav"))));

    // Deleting inside the trash is permanent.
    let (s8, _) = op(
        &st,
        &admin,
        &[
            ("root", "trash"),
            ("path", ""),
            ("op", "delete"),
            ("item", &batch[0]),
        ],
    )
    .await;
    assert_eq!(s8, StatusCode::SEE_OTHER);
    assert_eq!(std::fs::read_dir(&trash).unwrap().count(), 0);

    // mkdir, and a second one with the same name conflicts.
    let mk = [
        ("root", "uploads"),
        ("path", ""),
        ("op", "mkdir"),
        ("name", "New Folder"),
    ];
    assert_eq!(op(&st, &admin, &mk).await.0, StatusCode::SEE_OTHER);
    assert!(up.join("New Folder").is_dir());
    let again = op(&st, &admin, &mk).await;
    assert!(
        refused(&again) && again.1.contains("already exists"),
        "{again:?}"
    );
    // A refused action in a subfolder goes back to that folder, not to the root.
    let sub = [
        ("root", "uploads"),
        ("path", "New Folder"),
        ("op", "mkdir"),
        ("name", "a/b"),
    ];
    let r = op(&st, &admin, &sub).await;
    assert!(
        refused(&r)
            && r.1
                .starts_with("/admin/files?root=uploads&path=New Folder&msg=!"),
        "{r:?}"
    );
    let _ = id1;
}

/// The EXDEV fallback (copy + fsync + remove), called directly.
#[test]
fn cross_device_fallback() {
    let a = tempfile::tempdir().unwrap();
    let b = tempfile::tempdir().unwrap();
    let src = a.path().join("Album");
    std::fs::create_dir_all(src.join("CD1")).unwrap();
    std::fs::write(src.join("CD1/01.flac"), b"audio").unwrap();
    std::fs::write(src.join("cover.jpg"), b"img").unwrap();
    let mtime = std::fs::metadata(src.join("CD1/01.flac"))
        .unwrap()
        .modified()
        .unwrap();
    let dst = b.path().join("Album");
    files::move_across(&src, &dst).unwrap();
    assert!(!src.exists());
    assert_eq!(std::fs::read(dst.join("CD1/01.flac")).unwrap(), b"audio");
    assert_eq!(
        std::fs::metadata(dst.join("CD1/01.flac"))
            .unwrap()
            .modified()
            .unwrap(),
        mtime
    );
    // Existing target: refused, source untouched.
    std::fs::create_dir_all(&src).unwrap();
    std::fs::write(src.join("x"), b"1").unwrap();
    assert!(files::move_across(&src, &dst).is_err());
    assert!(src.join("x").exists() && !dst.join("x").exists());
    // Links inside: refused before anything is copied.
    std::os::unix::fs::symlink("/etc", src.join("link")).unwrap();
    let dst2 = b.path().join("Other");
    assert!(files::move_across(&src, &dst2).is_err());
    assert!(!dst2.exists() && src.join("x").exists());
    // Renames never replace.
    std::fs::write(a.path().join("f1"), b"1").unwrap();
    std::fs::write(a.path().join("f2"), b"2").unwrap();
    assert!(files::rename_noreplace(&a.path().join("f1"), &a.path().join("f2")).is_err());
    assert_eq!(std::fs::read(a.path().join("f2")).unwrap(), b"2");
}

#[tokio::test(flavor = "multi_thread")]
async fn trash_is_never_scanned() {
    let (_d, st) = setup().await;
    let t = st.config.trash_dir().join("x-uploads");
    std::fs::create_dir_all(&t).unwrap();
    std::fs::write(t.join("a.wav"), wav(8000)).unwrap();
    // Even through a link inside a scanned root.
    std::os::unix::fs::symlink(st.config.trash_dir(), st.config.music_dir.join("t")).unwrap();
    std::fs::write(st.config.music_dir.join("b.wav"), wav(8000)).unwrap();
    settle(&st).await;
    let t = tracks(&st).await;
    assert_eq!(t.len(), 1, "{t:?}");
    assert!(t[0].1.ends_with("b.wav"));
}

// ---------- metadata ----------

const REC: &str = "aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa";
const REC_LONG: &str = "bbbbbbbb-1111-4111-8111-bbbbbbbbbbbb";
const REL: &str = "cccccccc-1111-4111-8111-cccccccccccc";
/// A release the Cover Art Archive has no cover for.
const REL_NOART: &str = "eeeeeeee-1111-4111-8111-eeeeeeeeeeee";

struct Mock {
    seen: std::sync::Mutex<Vec<(std::time::Instant, String)>>,
}

fn jpeg() -> Vec<u8> {
    let img = image::RgbImage::from_pixel(16, 16, image::Rgb([200, 40, 40]));
    let mut out = std::io::Cursor::new(Vec::new());
    image::DynamicImage::ImageRgb8(img)
        .write_to(&mut out, image::ImageFormat::Jpeg)
        .unwrap();
    out.into_inner()
}

async fn mock_mb() -> (std::sync::Arc<Mock>, String) {
    use axum::extract::{OriginalUri, State as S};
    use axum::response::IntoResponse;
    use serde_json::json;
    let m = std::sync::Arc::new(Mock {
        seen: Default::default(),
    });
    let app = axum::Router::new()
        .fallback(|S(m): S<std::sync::Arc<Mock>>, OriginalUri(uri): OriginalUri, h: axum::http::HeaderMap| async move {
            let ua = h.get(header::USER_AGENT).and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
            assert!(ua.starts_with("Mesic/") && ua.contains("github.com/aka-nahal/mesic"), "{ua}");
            let u = uri.to_string();
            m.seen.lock().unwrap().push((std::time::Instant::now(), u.clone()));
            let host = h.get(header::HOST).and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
            let itunes_song = json!({
                "wrapperType": "track", "kind": "song", "trackId": 1440818839u64,
                "collectionId": 1440818585u64, "artistName": "Daft Punk",
                "collectionName": "Discovery (Store Edition)",
                "trackName": "Harder, Better, Faster, Stronger", "trackTimeMillis": 224693,
                "releaseDate": "2001-03-07T08:00:00Z", "trackNumber": 4, "discNumber": 1,
                "primaryGenreName": "Electronic",
                "artworkUrl100": format!("http://{host}/img/art/100x100bb.jpg")
            });
            if u.starts_with("/itunes/search?") && u.contains("entity=album") {
                return axum::Json(json!({"resultCount": 1, "results": [{
                    "collectionId": 1440818585u64, "collectionName": "Discovery",
                    "artistName": "Daft Punk",
                    "artworkUrl100": format!("http://{host}/img/art/100x100bb.jpg")
                }]})).into_response();
            }
            if u.starts_with("/itunes/search?") || u.starts_with("/itunes/lookup?id=1440818839") {
                return axum::Json(json!({"resultCount": 1, "results": [itunes_song]})).into_response();
            }
            if u.starts_with("/deezer/search?") {
                return axum::Json(json!({"total": 1, "data": [{
                    "id": 3135556, "title": "Harder, Better, Faster, Stronger", "duration": 224,
                    "artist": {"name": "Daft Punk"},
                    "album": {"title": "Discovery", "cover_xl": format!("http://{host}/img/dz.jpg")}
                }]})).into_response();
            }
            if u == "/img/art/1200x1200bb.jpg" {
                return ([(header::CONTENT_TYPE, "image/jpeg")], jpeg()).into_response();
            }
            let rec = |id: &str, len: i64, score: i64| json!({
                "id": id, "score": score, "title": "Harder, Better, Faster, Stronger", "length": len,
                "artist-credit": [{"name": "Daft Punk", "joinphrase": "", "artist": {"name": "Daft Punk"}}],
                "tags": [{"name": "house", "count": 3}],
                "releases": [{"id": REL, "title": "Discovery", "status": "Official", "date": "2001-03-12",
                    "release-group": {"primary-type": "Album"},
                    "artist-credit": [{"name": "Daft Punk", "joinphrase": ""}],
                    "media": [{"position": 1, "track": [{"number": "4", "title": "Harder, Better, Faster, Stronger", "length": len}]}]}]
            });
            if u.starts_with("/ws/2/recording") {
                return axum::Json(json!({"recordings": [rec(REC_LONG, 600_000, 100), rec(REC, 1_000, 97)]})).into_response();
            }
            let rel_id = [REL, REL_NOART]
                .into_iter()
                .find(|r| u.starts_with(&format!("/ws/2/release/{r}")));
            if let Some(rel_id) = rel_id {
                return axum::Json(json!({
                    "id": rel_id, "title": "Discovery", "date": "2001-03-12",
                    "artist-credit": [{"name": "Daft Punk", "joinphrase": ""}],
                    "genres": [{"name": "french house", "count": 5}, {"name": "disco", "count": 1}],
                    "media": [{"position": 1, "tracks": [
                        {"position": 3, "title": "Digital Love", "length": 298_000, "recording": {"id": "dddddddd-1111-4111-8111-dddddddddddd"}},
                        {"position": 4, "title": "Harder, Better, Faster, Stronger", "length": 1_000, "recording": {"id": REC}}
                    ]}]
                })).into_response();
            }
            if u == format!("/release/{REL}/front-500") {
                return axum::response::Redirect::temporary("/img/front.jpg").into_response();
            }
            if u == "/img/front.jpg" {
                return ([(header::CONTENT_TYPE, "image/jpeg")], jpeg()).into_response();
            }
            (StatusCode::NOT_FOUND, "nope").into_response()
        })
        .with_state(m.clone());
    let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = l.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(l, app).await.unwrap() });
    (m, format!("http://{addr}"))
}

#[tokio::test(flavor = "multi_thread")]
async fn lookup_and_apply_on_untagged_upload() {
    let (_d, st) = setup().await;
    let (admin, bob, _) = users(&st).await;
    let (mock, base) = mock_mb().await;
    st.meta.set_config(crate::metadata::MetaConfig {
        musicbrainz_url: base.clone(),
        coverart_url: base.clone(),
        itunes_url: format!("{base}/itunes"),
        deezer_url: format!("{base}/deezer"),
    });
    let dir = st.config.uploads_dir().join("Unknown Artist/Unknown Album");
    std::fs::create_dir_all(&dir).unwrap();
    let file = dir.join("Daft_Punk - Harder, Better, Faster, Stronger.wav");
    std::fs::write(&file, wav(8000)).unwrap();
    settle(&st).await;
    let id = tracks(&st).await[0].0;

    // Shows up under "Missing metadata".
    let (_, _, lib) = call(&st, get("/admin/library?missing=1", Some(&admin))).await;
    assert!(
        lib.contains("Daft_Punk - Harder") && lib.contains("/admin/meta/tracks"),
        "{lib}"
    );

    let (s, _, page) = call(&st, get(&format!("/admin/meta/track/{id}"), Some(&admin))).await;
    assert_eq!(s, StatusCode::OK, "{page}");
    let all_seen = mock.seen.lock().unwrap().clone();
    let seen: Vec<_> = all_seen
        .iter()
        .filter(|s| s.1.starts_with("/ws/2/"))
        .cloned()
        .collect();
    assert_eq!(seen.len(), 2, "{all_seen:?}");
    let q = &seen[0].1;
    assert!(q.contains("Daft") && q.contains("Harder"), "{q}");
    // iTunes and Deezer were searched too (once each, with the cleaned terms).
    for svc in ["/itunes/search?", "/deezer/search?"] {
        let hits: Vec<_> = all_seen.iter().filter(|s| s.1.starts_with(svc)).collect();
        assert_eq!(hits.len(), 1, "{svc} {all_seen:?}");
        assert!(hits[0].1.contains("Daft+Punk+Harder"), "{hits:?}");
    }
    // Two MusicBrainz calls at least a second apart (shared limiter).
    assert!(
        seen[1].0 - seen[0].0 >= std::time::Duration::from_millis(990),
        "{seen:?}"
    );
    // Best candidate by duration (1 s file): REC, not the higher-scored 10 min one.
    assert!(
        page.contains(&format!("name=\"rec\" value=\"{REC}\"")),
        "{page}"
    );
    assert!(page.contains("Discovery") && page.contains("French House"));
    assert!(page.contains("Unknown Artist") && page.contains("→"));
    assert!(page.contains(&format!("/admin/meta/cover?key={REL}")));
    // Store candidates are listed (ranked below the exact-length MusicBrainz one).
    assert!(page.contains("iTunes") && page.contains("Deezer"), "{page}");
    assert!(page.contains("/admin/meta/cover?key=itunes-1440818839"));
    assert!(page.contains("/admin/meta/cover?key=deezer-3135556"));
    assert!(
        page.find(&format!("rec={REC}")) < page.find("rec=itunes-1440818839"),
        "{page}"
    );

    // Cover proxy (redirect followed on the server, cached).
    let (s, h, _) = call(
        &st,
        get(&format!("/admin/meta/cover?mbid={REL}"), Some(&admin)),
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(h[header::CONTENT_TYPE], "image/jpeg");
    assert_eq!(
        call(&st, get("/admin/meta/cover?mbid=../../x", Some(&admin)))
            .await
            .0,
        StatusCode::BAD_REQUEST
    );

    // Apply everything.
    let body = form(&[
        ("rec", REC),
        ("rel", REL),
        ("field", "title"),
        ("field", "artist"),
        ("field", "album"),
        ("field", "track_no"),
        ("field", "year"),
        ("field", "genre"),
        ("field", "cover"),
    ]);
    let (s, h, _) = call(
        &st,
        post_form(
            &format!("/admin/meta/track/{id}/apply"),
            Some(&admin),
            &body,
        ),
    )
    .await;
    assert_eq!(s, StatusCode::SEE_OTHER);
    assert!(
        h[header::LOCATION].to_str().unwrap().contains("Tags+saved")
            || h[header::LOCATION]
                .to_str()
                .unwrap()
                .contains("Tags%20saved"),
        "{:?}",
        h[header::LOCATION]
    );
    {
        use lofty::prelude::*;
        let f = lofty::read_from_path(&file).unwrap();
        let t = f.primary_tag().unwrap();
        assert_eq!(
            t.title().as_deref(),
            Some("Harder, Better, Faster, Stronger")
        );
        assert_eq!(t.artist().as_deref(), Some("Daft Punk"));
        assert_eq!(t.album().as_deref(), Some("Discovery"));
        assert_eq!(t.track(), Some(4));
        assert_eq!(t.year(), Some(2001));
        assert_eq!(t.genre().as_deref(), Some("French House"));
        assert_eq!(t.pictures().len(), 1);
    }
    settle(&st).await;
    let row: (
        Id,
        String,
        String,
        String,
        Option<i64>,
        Option<i64>,
        Option<String>,
    ) = sqlx::query_as(
        "SELECT t.id, t.title, ar.name, al.title, t.track_no, t.year, al.cover_id FROM tracks t \
         JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id",
    )
    .fetch_one(&st.db)
    .await
    .unwrap();
    assert_eq!(
        (
            row.0,
            row.1.as_str(),
            row.2.as_str(),
            row.3.as_str(),
            row.4,
            row.5
        ),
        (
            id,
            "Harder, Better, Faster, Stronger",
            "Daft Punk",
            "Discovery",
            Some(4),
            Some(2001)
        )
    );
    assert!(row.6.is_some(), "album cover");

    // Album lookup page and bulk page render against the mock.
    let album_id: Id = sqlx::query_scalar("SELECT album_id FROM tracks")
        .fetch_one(&st.db)
        .await
        .unwrap();
    let (s, _, _) = call(
        &st,
        get(
            &format!("/admin/meta/album/{album_id}?album=Discovery&artist=Daft+Punk&rel={REL}"),
            Some(&admin),
        ),
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    let (s, _, page) = call(
        &st,
        get(&format!("/admin/meta/tracks?id={id}"), Some(&admin)),
    )
    .await;
    assert_eq!(s, StatusCode::OK);
    assert!(page.contains(&format!("{id}:{REC}:{REL}")), "{page}");

    // Applying an iTunes candidate: looked up by id, with the 1200 px store artwork.
    let it_body = form(&[
        ("rec", "itunes-1440818839"),
        ("rel", ""),
        ("field", "album"),
        ("field", "genre"),
        ("field", "cover"),
    ]);
    let (s, h, _) = call(
        &st,
        post_form(
            &format!("/admin/meta/track/{id}/apply"),
            Some(&admin),
            &it_body,
        ),
    )
    .await;
    assert_eq!(s, StatusCode::SEE_OTHER);
    let loc = h[header::LOCATION].to_str().unwrap();
    assert!(
        !loc.contains("No%20cover") && !loc.contains("msg=%21"),
        "{loc}"
    );
    {
        use lofty::prelude::*;
        let f = lofty::read_from_path(&file).unwrap();
        let t = f.primary_tag().unwrap();
        assert_eq!(t.album().as_deref(), Some("Discovery (Store Edition)"));
        assert_eq!(t.genre().as_deref(), Some("Electronic"));
        assert_eq!(
            t.title().as_deref(),
            Some("Harder, Better, Faster, Stronger")
        );
    }
    let seen = mock.seen.lock().unwrap().clone();
    assert!(
        seen.iter().any(|s| s.1 == "/img/art/1200x1200bb.jpg"),
        "{seen:?}"
    );
    settle(&st).await;

    // A MusicBrainz release without Cover Art Archive art gets the iTunes album artwork.
    let body2 = form(&[("rec", REC), ("rel", REL_NOART), ("field", "cover")]);
    let (s, h, _) = call(
        &st,
        post_form(
            &format!("/admin/meta/track/{id}/apply"),
            Some(&admin),
            &body2,
        ),
    )
    .await;
    assert_eq!(s, StatusCode::SEE_OTHER);
    let loc = h[header::LOCATION].to_str().unwrap();
    assert!(!loc.contains("No%20cover"), "{loc}");
    let seen = mock.seen.lock().unwrap().clone();
    assert!(
        seen.iter()
            .any(|s| s.1 == format!("/release/{REL_NOART}/front-500")),
        "{seen:?}"
    );
    assert!(
        seen.iter()
            .any(|s| s.1.starts_with("/itunes/search?") && s.1.contains("entity=album")),
        "{seen:?}"
    );
    settle(&st).await;

    // Non-admins and cross-origin posts are refused.
    for uri in [
        format!("/admin/meta/track/{id}"),
        format!("/admin/meta/album/{album_id}"),
        format!("/admin/meta/tracks?id={id}"),
        format!("/admin/meta/cover?mbid={REL}"),
        "/admin/files".into(),
        "/admin/files?root=trash".into(),
    ] {
        assert_eq!(
            call(&st, get(&uri, Some(&bob))).await.0,
            StatusCode::FORBIDDEN,
            "{uri}"
        );
    }
    for uri in [
        format!("/admin/meta/track/{id}/apply"),
        format!("/admin/meta/album/{album_id}/apply"),
        "/admin/meta/tracks/apply".into(),
        "/admin/files".into(),
    ] {
        assert_eq!(
            call(&st, post_form(&uri, Some(&bob), &body)).await.0,
            StatusCode::FORBIDDEN,
            "{uri}"
        );
        let mut r = req(Method::POST, &uri, Some(&admin), Body::from(body.clone()));
        r.headers_mut().remove(header::ORIGIN);
        r.headers_mut().insert(
            header::CONTENT_TYPE,
            "application/x-www-form-urlencoded".parse().unwrap(),
        );
        assert_eq!(
            call(&st, r).await.0,
            StatusCode::FORBIDDEN,
            "no origin {uri}"
        );
    }

    // Setting off: buttons hidden, routes 403.
    crate::db::set_setting(&st.db, "metadata_online", "false")
        .await
        .unwrap();
    let (_, _, tp) = call(
        &st,
        get(&format!("/admin/library/track/{id}"), Some(&admin)),
    )
    .await;
    assert!(!tp.contains("/admin/meta/track/"), "{tp}");
    assert_eq!(
        call(&st, get(&format!("/admin/meta/track/{id}"), Some(&admin)))
            .await
            .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        call(
            &st,
            get(&format!("/admin/meta/cover?mbid={REL}"), Some(&admin))
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
    assert_eq!(
        call(
            &st,
            post_form(
                &format!("/admin/meta/track/{id}/apply"),
                Some(&admin),
                &body
            )
        )
        .await
        .0,
        StatusCode::FORBIDDEN
    );
    // The settings form turns it back on.
    let (_, _, sp) = call(&st, get("/admin/settings", Some(&admin))).await;
    assert!(sp.contains("name=\"metadata_online\""));
}
