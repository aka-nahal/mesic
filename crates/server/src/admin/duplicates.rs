//! Duplicate finder: groups library tracks that look like the same song (same artist and title
//! after normalizing case, punctuation and "feat." credits, and lengths within a few seconds),
//! suggests the best copy to keep, and moves the others to the trash. Likes, ratings, plays and
//! playlist entries of a removed copy move to the copy that is kept.
use super::files::{self, Root};
use super::{flash, fmt_bytes, fmt_dur, render, Admin, Ctx, FlashQ, OrFail, PageResult};
use crate::scanner;
use crate::state::AppState;
use askama::Template;
use axum::extract::{Query, RawForm, State};
use axum::response::Response;
use mesic_core::Id;
use serde::Deserialize;
use std::collections::{HashMap, HashSet};

/// Lengths further apart than this are different recordings.
const TOLERANCE_MS: i64 = 3000;
/// Most groups listed on the page (the counts cover all of them).
const MAX_GROUPS: usize = 500;

/// One library track, as the finder sees it.
#[derive(Clone, Debug)]
pub(crate) struct Cand {
    pub id: Id,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub album_id: Id,
    pub path: String,
    pub format: String,
    pub duration_ms: i64,
    pub bitrate: i64,
    pub sample_rate: i64,
    pub size: i64,
}

type CandRow = (
    Id,
    String,
    String,
    String,
    Id,
    String,
    Option<String>,
    i64,
    Option<i64>,
    Option<i64>,
    i64,
);

async fn candidates(st: &AppState) -> Result<Vec<Cand>, sqlx::Error> {
    let rows: Vec<CandRow> = sqlx::query_as(
        "SELECT t.id, t.title, ar.name, al.title, al.id, t.path, t.format, t.duration_ms, \
         t.bitrate, t.sample_rate, t.size \
         FROM tracks t JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id",
    )
    .fetch_all(&st.db)
    .await?;
    Ok(rows
        .into_iter()
        .map(
            |(id, title, artist, album, album_id, path, format, dur, br, sr, size)| Cand {
                id,
                title,
                artist,
                album,
                album_id,
                path,
                format: format.unwrap_or_default(),
                duration_ms: dur,
                bitrate: br.unwrap_or(0),
                sample_rate: sr.unwrap_or(0),
                size,
            },
        )
        .collect())
}

/// Lower case, "&" as "and", runs of anything but letters and digits as one space.
pub(crate) fn norm(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut gap = false;
    for c in s.replace('&', " and ").chars().flat_map(char::to_lowercase) {
        if c.is_alphanumeric() {
            if gap && !out.is_empty() {
                out.push(' ');
            }
            gap = false;
            out.push(c);
        } else {
            gap = true;
        }
    }
    out
}

/// The title without a "feat. X" / "ft. X" / "featuring X" credit (bracketed or trailing),
/// normalized: "Song (feat. Someone)" and "Song" are the same song.
pub(crate) fn title_key(t: &str) -> String {
    let n = norm(t);
    let words: Vec<&str> = n.split(' ').collect();
    let cut = words
        .iter()
        .position(|w| matches!(*w, "feat" | "ft" | "featuring"))
        .filter(|&i| i > 0)
        .unwrap_or(words.len());
    words[..cut].join(" ")
}

/// Lossless source (by extension, or a bitrate only lossless files reach).
fn lossless(c: &Cand) -> bool {
    matches!(
        c.format.as_str(),
        "flac" | "wav" | "aif" | "aiff" | "ape" | "wv" | "dsf" | "dff"
    ) || c.bitrate >= 700
}

/// Better copies sort first: lossless, then bitrate, sample rate, size, then the oldest.
fn better(a: &Cand, b: &Cand) -> std::cmp::Ordering {
    (lossless(b), b.bitrate, b.sample_rate, b.size)
        .cmp(&(lossless(a), a.bitrate, a.sample_rate, a.size))
        .then(a.id.cmp(&b.id))
}

/// Groups of two or more tracks that look like the same song, best copy first. With
/// `same_album`, copies must also be on the same album. Groups are sorted by artist, title.
pub(crate) fn find_groups(tracks: &[Cand], same_album: bool) -> Vec<Vec<Cand>> {
    let mut keyed: HashMap<(String, String, Id), Vec<&Cand>> = HashMap::new();
    for t in tracks {
        let title = title_key(&t.title);
        if title.is_empty() {
            continue;
        }
        let album = if same_album { t.album_id } else { 0 };
        keyed
            .entry((norm(&t.artist), title, album))
            .or_default()
            .push(t);
    }
    let mut groups = Vec::new();
    for (_, mut v) in keyed {
        if v.len() < 2 {
            continue;
        }
        // Chain by length: unknown lengths (0) join the first cluster.
        v.sort_by_key(|t| (t.duration_ms, t.id));
        let mut cur: Vec<Cand> = Vec::new();
        let mut last = 0;
        for t in v {
            if !cur.is_empty() && last != 0 && t.duration_ms - last > TOLERANCE_MS {
                if cur.len() > 1 {
                    groups.push(std::mem::take(&mut cur));
                } else {
                    cur.clear();
                }
            }
            last = t.duration_ms;
            cur.push(t.clone());
        }
        if cur.len() > 1 {
            groups.push(cur);
        }
    }
    for g in &mut groups {
        g.sort_by(better);
    }
    groups.sort_by_cached_key(|g| {
        (
            g[0].artist.to_lowercase(),
            g[0].title.to_lowercase(),
            g[0].id,
        )
    });
    groups
}

// ---------- page ----------

pub(crate) struct DupRow {
    pub id: Id,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub album_id: Id,
    pub path: String,
    pub folder: Option<String>,
    pub quality: String,
    pub duration: String,
    pub size: String,
    pub plays: i64,
    pub likes: i64,
    pub playlists: i64,
    pub keep: bool,
    /// The file can be moved to the trash (inside a writable library folder).
    pub removable: bool,
}

pub(crate) struct DupGroup {
    pub n: usize,
    pub rows: Vec<DupRow>,
}

#[derive(Template)]
#[template(path = "admin/duplicates.html")]
struct DuplicatesPage {
    c: Ctx,
    groups: Vec<DupGroup>,
    total_groups: usize,
    extra: usize,
    reclaim: String,
    same_album: bool,
    shown: usize,
    read_only: usize,
}

#[derive(Deserialize, Default)]
pub(crate) struct DupQ {
    #[serde(default)]
    scope: String,
}

fn quality(c: &Cand) -> String {
    let mut q = c.format.to_uppercase();
    if c.bitrate > 0 {
        q.push_str(&format!(" · {} kbps", c.bitrate));
    }
    if c.sample_rate > 0 && c.sample_rate != 44100 {
        q.push_str(&format!(" · {:.1} kHz", c.sample_rate as f64 / 1000.0));
    }
    q
}

/// track id -> count, for `SELECT track_id, COUNT(*) FROM <table> GROUP BY track_id`.
async fn counts(st: &AppState, sql: &str) -> Result<HashMap<Id, i64>, sqlx::Error> {
    let v: Vec<(Id, i64)> = sqlx::query_as(sql).fetch_all(&st.db).await?;
    Ok(v.into_iter().collect())
}

/// `GET /admin/duplicates[?scope=album]`
pub(crate) async fn page(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
    Query(q): Query<DupQ>,
) -> PageResult {
    let same_album = q.scope == "album";
    let all = candidates(&st).await.or_fail()?;
    let groups = find_groups(&all, same_album);
    let total_groups = groups.len();
    let extra: usize = groups.iter().map(|g| g.len() - 1).sum();
    let reclaim: i64 = groups
        .iter()
        .flat_map(|g| g.iter().skip(1))
        .map(|c| c.size)
        .sum();
    let plays = counts(
        &st,
        "SELECT track_id, COUNT(*) FROM plays GROUP BY track_id",
    )
    .await
    .or_fail()?;
    let likes = counts(
        &st,
        "SELECT track_id, COUNT(*) FROM likes GROUP BY track_id",
    )
    .await
    .or_fail()?;
    let lists = counts(
        &st,
        "SELECT track_id, COUNT(DISTINCT playlist_id) FROM playlist_tracks GROUP BY track_id",
    )
    .await
    .or_fail()?;
    let cfg = &st.config;
    let music_rw = Root::Music.writable(cfg);
    let mut read_only = 0;
    let groups: Vec<DupGroup> = groups
        .into_iter()
        .take(MAX_GROUPS)
        .map(|g| DupGroup {
            n: g.len(),
            rows: g
                .into_iter()
                .enumerate()
                .map(|(i, c)| {
                    let removable = match files::library_rel(cfg, &c.path) {
                        Some((Root::Music, _)) => music_rw,
                        Some(_) => true,
                        None => false,
                    };
                    if !removable && i > 0 {
                        read_only += 1;
                    }
                    DupRow {
                        id: c.id,
                        quality: quality(&c),
                        duration: fmt_dur(c.duration_ms),
                        size: fmt_bytes(c.size),
                        plays: plays.get(&c.id).copied().unwrap_or(0),
                        likes: likes.get(&c.id).copied().unwrap_or(0),
                        playlists: lists.get(&c.id).copied().unwrap_or(0),
                        folder: files::folder_href(cfg, &c.path),
                        keep: i == 0,
                        removable,
                        title: c.title,
                        artist: c.artist,
                        album: c.album,
                        album_id: c.album_id,
                        path: c.path,
                    }
                })
                .collect(),
        })
        .collect();
    Ok(render(&DuplicatesPage {
        c: Ctx::new(&st, &a, "duplicates", &f),
        shown: groups.len(),
        groups,
        total_groups,
        extra,
        reclaim: fmt_bytes(reclaim),
        same_album,
        read_only,
    }))
}

/// Moves the likes, ratings, plays and playlist entries of `from` to `to`.
async fn merge_user_data(st: &AppState, from: Id, to: Id) -> Result<(), sqlx::Error> {
    let mut tx = st.db.begin().await?;
    sqlx::query(
        "INSERT OR IGNORE INTO likes (user_id, track_id, rating, created_at) \
         SELECT user_id, ?2, rating, created_at FROM likes WHERE track_id = ?1",
    )
    .bind(from)
    .bind(to)
    .execute(&mut *tx)
    .await?;
    sqlx::query(
        "INSERT OR IGNORE INTO track_ratings (user_id, track_id, rating, updated_at) \
         SELECT user_id, ?2, rating, updated_at FROM track_ratings WHERE track_id = ?1",
    )
    .bind(from)
    .bind(to)
    .execute(&mut *tx)
    .await?;
    for table in ["playlist_tracks", "plays", "scrobble_queue"] {
        sqlx::query(&format!(
            "UPDATE {table} SET track_id = ?2 WHERE track_id = ?1"
        ))
        .bind(from)
        .bind(to)
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await
}

/// `POST /admin/duplicates` (form: id repeated, scope). Each removed copy's user data moves to
/// the best copy of its group that stays; a group can't lose every copy.
pub(crate) async fn remove(
    State(st): State<AppState>,
    a: Admin,
    RawForm(body): RawForm,
) -> Response {
    let mut scope = String::new();
    let mut picked: HashSet<Id> = HashSet::new();
    for (k, v) in form_urlencoded::parse(&body) {
        match &*k {
            "scope" => scope = v.into_owned(),
            "id" => {
                if let Ok(id) = v.parse() {
                    picked.insert(id);
                }
            }
            _ => {}
        }
    }
    let back = if scope == "album" {
        "/admin/duplicates?scope=album"
    } else {
        "/admin/duplicates"
    };
    if picked.is_empty() {
        return flash(&st, back, "!Select at least one copy to remove.");
    }
    // Recompute the groups so only real duplicates go, each with a copy that stays.
    let all = match candidates(&st).await {
        Ok(v) => v,
        Err(e) => return flash(&st, back, &format!("!{e}")),
    };
    let mut plan: Vec<(Cand, Id)> = Vec::new();
    for g in find_groups(&all, scope == "album") {
        let Some(keep) = g.iter().find(|c| !picked.contains(&c.id)) else {
            return flash(
                &st,
                back,
                &format!(
                    "!Keep at least one copy of “{}” by {}.",
                    g[0].title, g[0].artist
                ),
            );
        };
        let keep = keep.id;
        plan.extend(
            g.into_iter()
                .filter(|c| picked.contains(&c.id))
                .map(|c| (c, keep)),
        );
    }
    if plan.len() != picked.len() {
        return flash(
            &st,
            back,
            "!Some selected tracks are no longer duplicates. Check the list and try again.",
        );
    }
    let paths: Vec<String> = plan.iter().map(|(c, _)| c.path.clone()).collect();
    for p in &paths {
        match files::library_rel(&st.config, p) {
            Some((r, _)) if r.writable(&st.config) => {}
            Some(_) => {
                return flash(
                    &st,
                    back,
                    "!The music folder is read-only (mount /music without :ro to remove files).",
                )
            }
            None => {
                return flash(
                    &st,
                    back,
                    "!A selected file is outside the library folders.",
                )
            }
        }
    }
    for (c, keep) in &plan {
        if let Err(e) = merge_user_data(&st, c.id, *keep).await {
            return flash(&st, back, &format!("!{e}"));
        }
    }
    match files::trash_library_files(&st, &paths).await {
        Ok(n) => {
            tracing::info!(
                "duplicates: {n} copies moved to the trash by {}",
                a.0.username
            );
            scanner::trigger_scan(&st).await;
            let msg = if n == 1 {
                "Moved 1 duplicate to the trash.".to_string()
            } else {
                format!("Moved {n} duplicates to the trash.")
            };
            flash(&st, back, &msg)
        }
        Err(e) => {
            tracing::warn!("duplicates: remove refused: {}", e.msg());
            flash(&st, back, &format!("!{}", e.msg()))
        }
    }
}
