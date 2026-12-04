//! stream / download / getCoverArt / lyrics.
use super::library::mime_for;
use super::{want_id, Ctx, Kind, Params, SubErr, SubResult};
use crate::db::setting_bool;
use crate::error::AppError;
use axum::http::request::Parts;
use axum::http::{header, HeaderValue};
use axum::response::{IntoResponse, Response};
use mesic_core::{Id, Tier};
use serde_json::{json, Value};

/// maxBitRate → tier: unset/0 normal, <=96 low, <=160 normal, else high.
pub fn tier_for(max_bitrate: Option<i64>) -> Tier {
    match max_bitrate {
        None | Some(0) => Tier::Normal,
        Some(b) if b <= 96 => Tier::Low,
        Some(b) if b <= 160 => Tier::Normal,
        Some(_) => Tier::High,
    }
}

/// stream (and download): AAC tiers via the transcode cache; the original only when the admin
/// allows it (`format=raw` for stream, always for download). Range requests are honoured.
pub async fn stream(c: &Ctx, p: &Params, parts: &Parts, download: bool) -> SubResult<Response> {
    let id = want_id(p, "id", Kind::Track)?;
    if download && !c.user.downloads {
        return Err(SubErr::forbidden());
    }
    let (path, format, title): (String, Option<String>, String) =
        sqlx::query_as("SELECT path, format, title FROM tracks WHERE id = ?")
            .bind(id)
            .fetch_optional(&c.st.db)
            .await?
            .ok_or_else(SubErr::not_found)?;
    let allow = setting_bool(&c.st.db, "allow_original", false).await;
    let tier = if download {
        if allow {
            Tier::Original
        } else {
            Tier::Normal
        }
    } else if allow && p.get("format") == Some("raw") {
        Tier::Original
    } else {
        tier_for(p.int("maxBitRate")?)
    };
    let suffix = format.unwrap_or_default();
    let (file, mime, ext) = if tier == Tier::Original {
        (
            std::path::PathBuf::from(path),
            mime_for(&suffix),
            suffix.as_str(),
        )
    } else {
        (
            crate::stream::tier_file(&c.st, id, tier).await?,
            "audio/mp4",
            "m4a",
        )
    };
    let mut res =
        crate::stream::serve_file(&c.st, &file, Some(mime), super::file_request(parts)).await?;
    if download && res.status().is_success() {
        let name: String = title
            .chars()
            .map(|ch| {
                if ch.is_ascii_alphanumeric() || " -_.()".contains(ch) {
                    ch
                } else {
                    '_'
                }
            })
            .collect();
        if let Ok(v) = HeaderValue::from_str(&format!("attachment; filename=\"{name}.{ext}\"")) {
            res.headers_mut().insert(header::CONTENT_DISPOSITION, v);
        }
    }
    Ok(res)
}

/// Cover id for a getCoverArt `id`: a scanner cover id, or an artist/album/song/playlist id.
async fn resolve_cover(c: &Ctx, raw: &str) -> SubResult<String> {
    if raw.len() == 32 && raw.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Ok(raw.to_string());
    }
    let (kind, id) = super::parse_id(raw).ok_or_else(SubErr::not_found)?;
    let sql = match kind {
        Kind::Album => "SELECT cover_id FROM albums WHERE id = ?",
        Kind::Track => "SELECT COALESCE(t.cover_id, al.cover_id) FROM tracks t JOIN albums al ON al.id = t.album_id WHERE t.id = ?",
        Kind::Artist => "SELECT COALESCE(ar.cover_id, (SELECT cover_id FROM albums al WHERE al.artist_id = ar.id AND al.cover_id IS NOT NULL LIMIT 1)) FROM artists ar WHERE ar.id = ?",
        Kind::Playlist => "SELECT COALESCE(p.cover_id, (SELECT COALESCE(t.cover_id, al.cover_id) FROM playlist_tracks pt JOIN tracks t ON t.id = pt.track_id \
            JOIN albums al ON al.id = t.album_id WHERE pt.playlist_id = p.id AND COALESCE(t.cover_id, al.cover_id) IS NOT NULL ORDER BY pt.position LIMIT 1)) FROM playlists p WHERE p.id = ?",
    };
    let cover: Option<Option<String>> = sqlx::query_scalar(sql)
        .bind(id)
        .fetch_optional(&c.st.db)
        .await?;
    cover.flatten().ok_or_else(SubErr::not_found)
}

pub async fn cover_art(c: &Ctx, p: &Params) -> SubResult<Response> {
    let cover = resolve_cover(c, p.req("id")?).await?;
    let size = p
        .int("size")?
        .filter(|s| *s > 0)
        .map(|s| s.min(4096) as u32);
    let path = crate::scanner::cover_file(&c.st, &cover, size).await?;
    let data = tokio::fs::read(path)
        .await
        .map_err(|_| SubErr::not_found())?;
    let mime = match image::guess_format(&data) {
        Ok(image::ImageFormat::Png) => "image/png",
        _ => "image/jpeg",
    };
    Ok((
        [
            (header::CONTENT_TYPE, mime),
            (header::CACHE_CONTROL, "public, max-age=31536000, immutable"),
        ],
        data,
    )
        .into_response())
}

/// OpenSubsonic songLyrics: structured lyrics for a song (empty list when none).
pub async fn lyrics_by_song_id(c: &Ctx, p: &Params) -> SubResult<Value> {
    let id = want_id(p, "id", Kind::Track)?;
    let (title, artist): (String, String) = sqlx::query_as(
        "SELECT t.title, ar.name FROM tracks t JOIN artists ar ON ar.id = t.artist_id WHERE t.id = ?",
    )
    .bind(id)
    .fetch_optional(&c.st.db)
    .await?
    .ok_or_else(SubErr::not_found)?;
    let list = match crate::lyrics::get_lyrics(&c.st, id).await {
        Ok(l) => vec![json!({
            "displayArtist": artist,
            "displayTitle": title,
            "lang": "und",
            "synced": l.synced,
            "offset": 0,
            "line": l.lines.iter().map(|x| match x.time_ms {
                Some(ms) => json!({ "start": ms, "value": x.text }),
                None => json!({ "value": x.text }),
            }).collect::<Vec<_>>(),
        })],
        Err(AppError::NotFound) => vec![],
        Err(e) => return Err(e.into()),
    };
    Ok(json!({ "lyricsList": { "structuredLyrics": list } }))
}

/// Legacy getLyrics(artist, title): plain text of the first matching song.
pub async fn lyrics(c: &Ctx, p: &Params) -> SubResult<Value> {
    let (artist, title) = (p.get("artist").unwrap_or(""), p.get("title").unwrap_or(""));
    let row: Option<(Id, String, String)> = sqlx::query_as(
        "SELECT t.id, ar.name, t.title FROM tracks t JOIN artists ar ON ar.id = t.artist_id \
         WHERE t.title = ? COLLATE NOCASE AND (? = '' OR ar.name = ? COLLATE NOCASE) LIMIT 1",
    )
    .bind(title)
    .bind(artist)
    .bind(artist)
    .fetch_optional(&c.st.db)
    .await?;
    let Some((id, artist, title)) = row else {
        return Ok(json!({ "lyrics": {} }));
    };
    Ok(match crate::lyrics::get_lyrics(&c.st, id).await {
        Ok(l) => {
            let text: Vec<&str> = l.lines.iter().map(|x| x.text.as_str()).collect();
            json!({ "lyrics": { "artist": artist, "title": title, "value": text.join("\n") } })
        }
        Err(AppError::NotFound) => json!({ "lyrics": {} }),
        Err(e) => return Err(e.into()),
    })
}
