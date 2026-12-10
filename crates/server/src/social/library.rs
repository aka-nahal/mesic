//! Library extras: playlist folders, per-user ratings, search inside lyrics.
use crate::api::{track_row, TRACK_SELECT};
use crate::auth::AuthUser;
use crate::db::now;
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::Json;
use mesic_core::*;
use serde::Deserialize;
use utoipa::IntoParams;

// ---------- playlist folders ----------

fn folder_name(n: &str) -> AppResult<String> {
    let n = n.trim();
    if n.is_empty() || n.chars().count() > 200 {
        return Err(AppError::BadRequest("invalid name".into()));
    }
    Ok(n.to_string())
}

/// Parent of one of the user's folders; 404 when the folder is not theirs.
async fn own_folder(st: &AppState, uid: Id, id: Id) -> AppResult<Option<Id>> {
    let row: Option<(Option<Id>,)> =
        sqlx::query_as("SELECT parent_id FROM playlist_folders WHERE id = ? AND user_id = ?")
            .bind(id)
            .bind(uid)
            .fetch_optional(&st.db)
            .await?;
    row.map(|r| r.0).ok_or(AppError::NotFound)
}

/// Checks that `parent` is the user's and that `moving` would not end up inside itself.
async fn check_parent(
    st: &AppState,
    uid: Id,
    parent: Option<Id>,
    moving: Option<Id>,
) -> AppResult<()> {
    let mut cur = parent;
    let mut depth = 0;
    while let Some(p) = cur {
        if Some(p) == moving {
            return Err(AppError::BadRequest(
                "folder cannot be inside itself".into(),
            ));
        }
        depth += 1;
        if depth > 16 {
            return Err(AppError::BadRequest("folders nested too deep".into()));
        }
        cur = own_folder(st, uid, p)
            .await
            .map_err(|_| AppError::BadRequest("unknown parent folder".into()))?;
    }
    Ok(())
}

async fn load_folders(st: &AppState, uid: Id, only: Option<Id>) -> AppResult<Vec<PlaylistFolder>> {
    let rows: Vec<(Id, String, Option<Id>)> = sqlx::query_as(
        "SELECT id, name, parent_id FROM playlist_folders WHERE user_id = ?1 AND (?2 IS NULL OR id = ?2) ORDER BY name COLLATE NOCASE, id",
    )
    .bind(uid).bind(only).fetch_all(&st.db).await?;
    let links: Vec<(Id, Id)> = sqlx::query_as(
        "SELECT folder_id, id FROM playlists WHERE owner_id = ? AND folder_id IS NOT NULL ORDER BY name COLLATE NOCASE",
    )
    .bind(uid)
    .fetch_all(&st.db)
    .await?;
    Ok(rows
        .into_iter()
        .map(|(id, name, parent_id)| PlaylistFolder {
            id,
            name,
            parent_id,
            playlist_ids: links
                .iter()
                .filter(|(f, _)| *f == id)
                .map(|(_, p)| *p)
                .collect(),
        })
        .collect())
}

#[utoipa::path(get, path = "/api/v1/playlist-folders", tag = "playlists", responses((status = 200, body = Vec<PlaylistFolder>)))]
pub async fn list_folders(
    State(st): State<AppState>,
    u: AuthUser,
) -> AppResult<Json<Vec<PlaylistFolder>>> {
    Ok(Json(load_folders(&st, u.id, None).await?))
}

#[utoipa::path(post, path = "/api/v1/playlist-folders", tag = "playlists", request_body = CreateFolder,
    responses((status = 200, body = PlaylistFolder), (status = 400)))]
pub async fn create_folder(
    State(st): State<AppState>,
    u: AuthUser,
    Json(req): Json<CreateFolder>,
) -> AppResult<Json<PlaylistFolder>> {
    let name = folder_name(&req.name)?;
    check_parent(&st, u.id, req.parent_id, None).await?;
    let n: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM playlist_folders WHERE user_id = ?")
        .bind(u.id)
        .fetch_one(&st.db)
        .await?;
    if n >= 500 {
        return Err(AppError::BadRequest("too many folders".into()));
    }
    let id = sqlx::query(
        "INSERT INTO playlist_folders(user_id, parent_id, name, created_at) VALUES (?, ?, ?, ?)",
    )
    .bind(u.id)
    .bind(req.parent_id)
    .bind(name)
    .bind(now())
    .execute(&st.db)
    .await?
    .last_insert_rowid();
    let mut f = load_folders(&st, u.id, Some(id)).await?;
    f.pop().map(Json).ok_or(AppError::NotFound)
}

#[utoipa::path(patch, path = "/api/v1/playlist-folders/{id}", tag = "playlists", params(("id" = i64, Path)), request_body = UpdateFolder,
    responses((status = 200, body = PlaylistFolder), (status = 400), (status = 404)))]
pub async fn update_folder(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
    Json(req): Json<UpdateFolder>,
) -> AppResult<Json<PlaylistFolder>> {
    own_folder(&st, u.id, id).await?;
    if let Some(n) = &req.name {
        sqlx::query("UPDATE playlist_folders SET name = ? WHERE id = ?")
            .bind(folder_name(n)?)
            .bind(id)
            .execute(&st.db)
            .await?;
    }
    if req.move_to_parent {
        check_parent(&st, u.id, req.parent_id, Some(id)).await?;
        sqlx::query("UPDATE playlist_folders SET parent_id = ? WHERE id = ?")
            .bind(req.parent_id)
            .bind(id)
            .execute(&st.db)
            .await?;
    }
    let mut f = load_folders(&st, u.id, Some(id)).await?;
    f.pop().map(Json).ok_or(AppError::NotFound)
}

/// Deletes a folder and its subfolders; their playlists move to the top level.
#[utoipa::path(delete, path = "/api/v1/playlist-folders/{id}", tag = "playlists", params(("id" = i64, Path)), responses((status = 204), (status = 404)))]
pub async fn delete_folder(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<StatusCode> {
    own_folder(&st, u.id, id).await?;
    sqlx::query("DELETE FROM playlist_folders WHERE id = ? AND user_id = ?")
        .bind(id)
        .bind(u.id)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Moves one of the caller's playlists into a folder (or out of any, with `null`).
#[utoipa::path(put, path = "/api/v1/playlists/{id}/folder", tag = "playlists", params(("id" = i64, Path)), request_body = SetPlaylistFolder,
    responses((status = 204), (status = 400), (status = 403), (status = 404)))]
pub async fn set_playlist_folder(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
    Json(req): Json<SetPlaylistFolder>,
) -> AppResult<StatusCode> {
    crate::api::playlist_owned(&st, &u, id).await?;
    if let Some(f) = req.folder_id {
        own_folder(&st, u.id, f)
            .await
            .map_err(|_| AppError::BadRequest("unknown folder".into()))?;
    }
    sqlx::query("UPDATE playlists SET folder_id = ?, updated_at = ? WHERE id = ?")
        .bind(req.folder_id)
        .bind(now())
        .bind(id)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

// ---------- ratings ----------

/// The caller's rating (0 = unrated). Falls back to a Subsonic rating stored on the like.
pub async fn rating_of(st: &AppState, uid: Id, track: Id) -> AppResult<u8> {
    let r: Option<i64> = sqlx::query_scalar(
        "SELECT COALESCE((SELECT rating FROM track_ratings WHERE user_id = ?1 AND track_id = ?2), \
         (SELECT rating FROM likes WHERE user_id = ?1 AND track_id = ?2), 0)",
    )
    .bind(uid)
    .bind(track)
    .fetch_one(&st.db)
    .await?;
    Ok(r.unwrap_or(0).clamp(0, 5) as u8)
}

#[utoipa::path(get, path = "/api/v1/tracks/{id}/rating", tag = "library", params(("id" = i64, Path)), responses((status = 200, body = TrackRating)))]
pub async fn get_rating(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<Json<TrackRating>> {
    Ok(Json(TrackRating {
        rating: rating_of(&st, u.id, id).await?,
    }))
}

#[utoipa::path(put, path = "/api/v1/tracks/{id}/rating", tag = "library", params(("id" = i64, Path)), request_body = TrackRating,
    responses((status = 204), (status = 400), (status = 404)))]
pub async fn set_rating(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
    Json(req): Json<TrackRating>,
) -> AppResult<StatusCode> {
    if req.rating > 5 {
        return Err(AppError::BadRequest("rating must be 0-5".into()));
    }
    let exists: Option<i64> = sqlx::query_scalar("SELECT 1 FROM tracks WHERE id = ?")
        .bind(id)
        .fetch_optional(&st.db)
        .await?;
    exists.ok_or(AppError::NotFound)?;
    if req.rating == 0 {
        sqlx::query("DELETE FROM track_ratings WHERE user_id = ? AND track_id = ?")
            .bind(u.id)
            .bind(id)
            .execute(&st.db)
            .await?;
    } else {
        sqlx::query("INSERT INTO track_ratings(user_id, track_id, rating, updated_at) VALUES (?, ?, ?, ?) \
            ON CONFLICT(user_id, track_id) DO UPDATE SET rating = excluded.rating, updated_at = excluded.updated_at")
            .bind(u.id).bind(id).bind(req.rating as i64).bind(now()).execute(&st.db).await?;
    }
    // Keep a Subsonic rating on the like in step so both APIs agree.
    sqlx::query("UPDATE likes SET rating = ? WHERE user_id = ? AND track_id = ?")
        .bind((req.rating > 0).then_some(req.rating as i64))
        .bind(u.id)
        .bind(id)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

// ---------- search inside lyrics ----------

#[derive(Deserialize, IntoParams)]
pub struct LyricsSearch {
    /// At least 3 characters.
    q: String,
    limit: Option<i64>,
}

/// Songs whose lyrics (embedded, sidecar `.lrc` or fetched) contain the text.
#[utoipa::path(get, path = "/api/v1/search/lyrics", tag = "search", params(LyricsSearch), responses((status = 200, body = Vec<LyricsHit>)))]
pub async fn search_lyrics(
    State(st): State<AppState>,
    u: AuthUser,
    Query(q): Query<LyricsSearch>,
) -> AppResult<Json<Vec<LyricsHit>>> {
    let text: String = q.q.trim().chars().take(100).collect();
    if text.chars().count() < 3 {
        return Ok(Json(vec![]));
    }
    let limit = q.limit.unwrap_or(20).clamp(1, 100);
    let fts = format!("lyrics : \"{}\"", text.replace('"', "\"\""));
    let hits: Vec<(Id, String)> = sqlx::query_as(
        "SELECT rowid, snippet(tracks_fts, 3, '[', ']', '…', 10) FROM tracks_fts WHERE tracks_fts MATCH ? ORDER BY rank LIMIT ?",
    )
    .bind(&fts)
    .bind(limit)
    .fetch_all(&st.db)
    .await?;
    let ids = serde_json::to_string(&hits.iter().map(|h| h.0).collect::<Vec<_>>())?;
    let rows = sqlx::query(&format!(
        "{TRACK_SELECT} WHERE t.id IN (SELECT value FROM json_each(?2))"
    ))
    .bind(u.id)
    .bind(ids)
    .fetch_all(&st.db)
    .await?;
    let mut tracks: std::collections::HashMap<Id, Track> =
        rows.iter().map(track_row).map(|t| (t.id, t)).collect();
    let mut out = Vec::with_capacity(hits.len());
    for (id, snip) in hits {
        let Some(track) = tracks.remove(&id) else {
            continue;
        };
        let mut snippet = strip_lrc_tags(&snip);
        if snippet.is_empty() {
            // The excerpt was all LRC header (`[ti:…]`): quote the first lyric line that
            // matches instead, or leave the song out when only its header did.
            let lyrics: Option<String> =
                sqlx::query_scalar("SELECT lyrics FROM tracks_fts WHERE rowid = ?")
                    .bind(id)
                    .fetch_optional(&st.db)
                    .await?;
            match lyrics.as_deref().and_then(|l| matching_line(l, &text)) {
                Some(line) => snippet = line,
                None => continue,
            }
        }
        out.push(LyricsHit { track, snippet });
    }
    Ok(Json(out))
}

/// The first lyric line (not an LRC header) containing `query`, without time tags and with
/// the match marked `[` `]` like an FTS snippet.
fn matching_line(lyrics: &str, query: &str) -> Option<String> {
    let q = query.to_lowercase();
    lyrics
        .lines()
        .filter(|l| !is_lrc_header(l, false))
        .map(strip_lrc_tags)
        .find_map(|l| {
            let lower = l.to_lowercase();
            let i = lower.find(&q)?;
            // Mark the match when lowercasing kept byte offsets (it does for most text).
            Some(
                if lower.len() == l.len()
                    && l.is_char_boundary(i)
                    && l.is_char_boundary(i + q.len())
                {
                    format!("{}[{}]{}", &l[..i], &l[i..i + q.len()], &l[i + q.len()..])
                } else {
                    l
                },
            )
        })
}

/// LRC header lines (`[ti:Title]`, `[ar:Artist]`, `[offset:+120]`) are metadata, not lyrics.
/// The excerpt may start inside one (`ti:[Morning] Blue]`), and matches inside are marked with
/// `[` `]` as well, so only the key is looked at.
fn is_lrc_header(line: &str, first: bool) -> bool {
    let l = line.trim().trim_start_matches('…').trim_start();
    let body = match l.strip_prefix('[') {
        Some(b) => b,
        None if first && (l.ends_with(']') || l.ends_with('…')) => l,
        None => return false,
    };
    let Some((key, _)) = body.split_once(':') else {
        return false;
    };
    const KEYS: [&str; 13] = [
        "ti", "ar", "al", "au", "by", "re", "ve", "length", "offset", "tool", "la", "id", "#",
    ];
    KEYS.contains(&key.trim_matches(['[', ']']).to_ascii_lowercase().as_str())
}

/// Removes LRC header lines and `[mm:ss.xx]` time tags from an excerpt.
fn strip_lrc_tags(s: &str) -> String {
    let lyrics: Vec<&str> = s
        .lines()
        .enumerate()
        .filter(|(i, l)| !is_lrc_header(l, *i == 0))
        .map(|(_, l)| l)
        .collect();
    let s = lyrics.join("\n");
    let time_char = |c: char| c.is_ascii_digit() || c == ':' || c == '.';
    // The excerpt may start or end inside a time tag: `…48]Line 2`, `Line 1 [00:0…`.
    let mut s = s.as_str();
    if let Some(body) = s.trim_start_matches('…').split_once(']').map(|(a, _)| a) {
        if !body.is_empty() && body.chars().all(time_char) {
            s = &s[s.find(']').map_or(0, |j| j + 1)..];
        }
    }
    if let Some(i) = s.rfind('[') {
        let tail = s[i + 1..].trim_end_matches('…');
        if !s[i..].contains(']') && tail.chars().all(time_char) {
            s = &s[..i];
        }
    }
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(i) = rest.find('[') {
        out.push_str(&rest[..i]);
        let tail = &rest[i..];
        match tail.find(']') {
            Some(j)
                if j > 1
                    && tail[1..j].contains(':')
                    && tail[1..j]
                        .chars()
                        .all(|c| c.is_ascii_digit() || c == ':' || c == '.') =>
            {
                rest = &tail[j + 1..];
            }
            _ => {
                out.push('[');
                rest = &tail[1..];
            }
        }
    }
    out.push_str(rest);
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

#[cfg(test)]
mod tests {
    #[test]
    fn strips_time_tags_keeps_highlights() {
        assert_eq!(
            super::strip_lrc_tags("[00:12.50]Hello [wor]ld\n[01:00]x [42]"),
            "Hello [wor]ld x [42]"
        );
    }

    #[test]
    fn drops_lrc_header_lines() {
        let snip = "ti:[Morning] Blue]\n[ar:Amber Coast]\n[offset:+20]\n[00:01.00]Line 1 of [Morning] Blue";
        assert_eq!(super::strip_lrc_tags(snip), "Line 1 of [Morning] Blue");
        assert_eq!(
            super::strip_lrc_tags("…[al:Big]\n[00:02]Real [big] words"),
            "Real [big] words"
        );
        // Cut-off time tags at either end.
        assert_eq!(super::strip_lrc_tags("…48]\n[Line 2] of…"), "[Line 2] of…");
        assert_eq!(
            super::strip_lrc_tags("a [line] here\n[00:1…"),
            "a [line] here"
        );
        // Only a header in the excerpt: nothing of it is shown.
        assert_eq!(super::strip_lrc_tags("[ti:[Morning] …"), "");
        let lrc = "[ti:Morning Blue]\n[ar:Amber Coast]\n[00:00.00]Line 1 of Morning Blue";
        assert_eq!(
            super::matching_line(lrc, "morning").as_deref(),
            Some("Line 1 of [Morning] Blue")
        );
        assert_eq!(
            super::matching_line("[ti:Morning]\n[00:01]la la", "morning"),
            None
        );
        // Lyrics that merely contain a colon stay.
        assert_eq!(
            super::strip_lrc_tags("[00:03]Time: [now] or never"),
            "Time: [now] or never"
        );
    }
}
