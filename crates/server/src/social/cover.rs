//! Playlist covers: a custom upload, else a 2x2 mosaic of the first four distinct album covers.
use crate::auth::AuthUser;
use crate::db::now;
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use axum::extract::{Multipart, Path, Query, State};
use axum::http::{header, StatusCode};
use axum::response::{IntoResponse, Response};
use mesic_core::{Id, Playlist};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::path::PathBuf;

/// Upload size cap.
pub const MAX_UPLOAD: usize = 5 * 1024 * 1024;
/// Uploaded covers are scaled down to fit this edge.
const MAX_EDGE: u32 = 1024;
const MOSAIC_SIZES: &[u32] = &[128, 256, 512, 1024];

#[derive(Deserialize, utoipa::IntoParams)]
#[into_params(parameter_in = Query)]
pub struct SizeQuery {
    size: Option<u32>,
}

/// Cover ids (in playlist order, distinct, at most 4) used for a playlist's mosaic.
pub async fn mosaic_ids(st: &AppState, p: &Playlist) -> AppResult<Vec<String>> {
    let covers: Vec<Option<String>> = if let Some(rules) = &p.smart_rules {
        crate::social::smart::evaluate(st, p.owner_id, p.owner_id, rules)
            .await?
            .into_iter()
            .map(|t| t.cover_id)
            .collect()
    } else {
        sqlx::query_scalar(
            "SELECT COALESCE(al.cover_id, t.cover_id) FROM playlist_tracks pt JOIN tracks t ON t.id = pt.track_id \
             JOIN albums al ON al.id = t.album_id WHERE pt.playlist_id = ? ORDER BY pt.position LIMIT 2000",
        )
        .bind(p.id)
        .fetch_all(&st.db)
        .await?
    };
    let mut out: Vec<String> = Vec::new();
    for c in covers.into_iter().flatten() {
        if !out.contains(&c) {
            out.push(c);
            if out.len() == 4 {
                break;
            }
        }
    }
    Ok(out)
}

/// File for a playlist's cover (custom upload, mosaic, or the single album cover when fewer than 4).
/// Mosaics are cached on disk keyed by the four cover ids and the size.
pub async fn cover_path(st: &AppState, p: &Playlist, size: Option<u32>) -> AppResult<PathBuf> {
    if let Some(c) = &p.cover_id {
        return crate::scanner::cover_file(st, c, size).await;
    }
    let ids = mosaic_ids(st, p).await?;
    if ids.len() < 4 {
        let first = ids.first().ok_or(AppError::NotFound)?;
        return crate::scanner::cover_file(st, first, size).await;
    }
    let size = size
        .map(|s| {
            MOSAIC_SIZES
                .iter()
                .copied()
                .find(|m| *m >= s)
                .unwrap_or(1024)
        })
        .unwrap_or(512);
    let key = hex::encode(&Sha256::digest(format!("{}:{size}", ids.join(",")).as_bytes())[..16]);
    let dir = st.config.covers_dir().join("mosaic");
    let out = dir.join(format!("{key}.jpg"));
    if out.exists() {
        return Ok(out);
    }
    let half = size / 2;
    let mut tiles = Vec::with_capacity(4);
    for id in &ids {
        tiles.push(crate::scanner::cover_file(st, id, Some(half)).await?);
    }
    let o = out.clone();
    tokio::task::spawn_blocking(move || -> anyhow::Result<()> {
        std::fs::create_dir_all(&dir)?;
        let mut canvas = image::RgbImage::new(size, size);
        for (i, t) in tiles.iter().enumerate() {
            let img = image::ImageReader::open(t)?
                .with_guessed_format()?
                .decode()?;
            let img = img
                .resize_to_fill(half, half, image::imageops::FilterType::Triangle)
                .to_rgb8();
            let (x, y) = ((i as u32 % 2) * half, (i as u32 / 2) * half);
            image::imageops::replace(&mut canvas, &img, x as i64, y as i64);
        }
        let tmp = dir.join(format!("{}.tmp", crate::auth::random_token(8)));
        let mut w = std::io::BufWriter::new(std::fs::File::create(&tmp)?);
        image::codecs::jpeg::JpegEncoder::new_with_quality(&mut w, 85).encode_image(&canvas)?;
        drop(w);
        std::fs::rename(&tmp, &o)?;
        Ok(())
    })
    .await??;
    Ok(out)
}

pub async fn image_response(path: PathBuf, cache: &'static str) -> AppResult<Response> {
    let data = tokio::fs::read(path).await?;
    let mime = match image::guess_format(&data) {
        Ok(image::ImageFormat::Png) => "image/png",
        Ok(image::ImageFormat::WebP) => "image/webp",
        _ => "image/jpeg",
    };
    Ok((
        [(header::CONTENT_TYPE, mime), (header::CACHE_CONTROL, cache)],
        data,
    )
        .into_response())
}

/// `GET /api/v1/playlists/{id}/cover?size=` (anyone who can read the playlist).
#[utoipa::path(get, path = "/api/v1/playlists/{id}/cover", tag = "playlists", params(("id" = i64, Path), SizeQuery),
    responses((status = 200, content_type = "image/jpeg", body = Vec<u8>), (status = 404)))]
pub async fn get_cover(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
    Query(q): Query<SizeQuery>,
) -> AppResult<Response> {
    let p = crate::api::playlist_for(&st, &u, id, false).await?;
    image_response(cover_path(&st, &p, q.size).await?, "private, max-age=300").await
}

/// Decodes, validates and re-encodes an uploaded image (JPEG/PNG/WebP in, JPEG at most 1024 px out). Blocking.
pub fn normalize_upload(data: &[u8]) -> Result<Vec<u8>, String> {
    if data.len() > MAX_UPLOAD {
        return Err("image too large (max 5 MB)".into());
    }
    let mut r = image::ImageReader::new(std::io::Cursor::new(data))
        .with_guessed_format()
        .map_err(|_| "unreadable image")?;
    if !matches!(
        r.format(),
        Some(image::ImageFormat::Jpeg | image::ImageFormat::Png | image::ImageFormat::WebP)
    ) {
        return Err("image must be JPEG, PNG or WebP".into());
    }
    let mut limits = image::Limits::default();
    limits.max_image_width = Some(8000);
    limits.max_image_height = Some(8000);
    limits.max_alloc = Some(256 * 1024 * 1024);
    r.limits(limits);
    let img = r.decode().map_err(|_| "invalid image")?;
    if img.width() < 16 || img.height() < 16 {
        return Err("image too small".into());
    }
    let img = if img.width() > MAX_EDGE || img.height() > MAX_EDGE {
        img.resize(MAX_EDGE, MAX_EDGE, image::imageops::FilterType::Triangle)
    } else {
        img
    };
    let mut out = Vec::new();
    image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, 90)
        .encode_image(&img.to_rgb8())
        .map_err(|e| e.to_string())?;
    Ok(out)
}

/// `POST /api/v1/playlists/{id}/cover` (multipart, field `file` or the first file field; owner only).
#[utoipa::path(post, path = "/api/v1/playlists/{id}/cover", tag = "playlists", params(("id" = i64, Path)),
    request_body(content_type = "multipart/form-data", description = "JPEG, PNG or WebP image in field `file`, max 5 MB"),
    responses((status = 204), (status = 400), (status = 403)))]
pub async fn upload_cover(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
    mut form: Multipart,
) -> AppResult<StatusCode> {
    crate::api::playlist_owned(&st, &u, id).await?;
    let mut data = None;
    while let Some(field) = form
        .next_field()
        .await
        .map_err(|e| AppError::BadRequest(e.body_text()))?
    {
        if field.file_name().is_some() || field.name() == Some("file") {
            let b = field
                .bytes()
                .await
                .map_err(|e| AppError::BadRequest(e.body_text()))?;
            data = Some(b);
            break;
        }
    }
    let data = data.ok_or_else(|| AppError::BadRequest("missing file".into()))?;
    if data.len() > MAX_UPLOAD {
        return Err(AppError::BadRequest("image too large (max 5 MB)".into()));
    }
    let dir = st.config.covers_dir();
    let cover_id = tokio::task::spawn_blocking(move || -> AppResult<String> {
        let jpeg = normalize_upload(&data).map_err(AppError::BadRequest)?;
        std::fs::create_dir_all(&dir)?;
        Ok(crate::scanner::save_cover(&dir, &jpeg)?)
    })
    .await
    .map_err(anyhow::Error::from)??;
    sqlx::query("UPDATE playlists SET cover_id = ?, updated_at = ? WHERE id = ?")
        .bind(cover_id)
        .bind(now())
        .bind(id)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

/// `DELETE /api/v1/playlists/{id}/cover`: back to the mosaic (owner only).
#[utoipa::path(delete, path = "/api/v1/playlists/{id}/cover", tag = "playlists", params(("id" = i64, Path)),
    responses((status = 204), (status = 403)))]
pub async fn delete_cover(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<StatusCode> {
    crate::api::playlist_owned(&st, &u, id).await?;
    sqlx::query("UPDATE playlists SET cover_id = NULL, updated_at = ? WHERE id = ?")
        .bind(now())
        .bind(id)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}
