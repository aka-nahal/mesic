//! Signed stream URLs and the `/api/v1/stream/{id}` endpoint (Range, ETag, long cache).
use crate::db::{now, setting_bool};
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use axum::body::Body;
use axum::extract::{Path, Query, Request, State};
use axum::http::{header, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::Router;
use hmac::{Hmac, Mac};
use mesic_core::{Id, StreamUrl, Tier};
use serde::Deserialize;
use sha2::Sha256;
use std::pin::Pin;
use std::sync::atomic::Ordering;
use std::task::{Context, Poll};
use tower::ServiceExt;
use tower_http::services::ServeFile;

/// Lifetime of signed stream URLs (seconds).
pub const URL_TTL: i64 = 600;

fn mac(key: &[u8], id: Id, tier: Tier, exp: i64) -> Hmac<Sha256> {
    let mut m = Hmac::<Sha256>::new_from_slice(key).expect("hmac key");
    m.update(format!("{id}:{}:{exp}", tier.as_str()).as_bytes());
    m
}

/// Hex HMAC-SHA256 over "id:tier:exp".
pub fn sign(key: &[u8], id: Id, tier: Tier, exp: i64) -> String {
    hex::encode(mac(key, id, tier, exp).finalize().into_bytes())
}

/// Constant-time signature check plus expiry check.
pub fn verify(key: &[u8], id: Id, tier: Tier, exp: i64, sig: &str, now: i64) -> bool {
    let Ok(sig) = hex::decode(sig) else {
        return false;
    };
    exp >= now && mac(key, id, tier, exp).verify_slice(&sig).is_ok()
}

/// Builds a signed stream URL (absolute when PUBLIC_URL is set).
pub fn signed_url(state: &AppState, id: Id, tier: Tier) -> StreamUrl {
    let exp = now() + URL_TTL;
    let sig = sign(&state.config.stream_key, id, tier, exp);
    StreamUrl {
        url: format!(
            "{}/api/v1/stream/{id}?tier={}&exp={exp}&sig={sig}",
            state.config.public_url,
            tier.as_str()
        ),
        expires_at: exp,
    }
}

pub fn router() -> Router<AppState> {
    Router::new().route("/api/v1/stream/{id}", get(stream))
}

#[derive(Deserialize)]
struct StreamQuery {
    tier: Tier,
    exp: i64,
    sig: String,
}

async fn stream(
    State(state): State<AppState>,
    Path(id): Path<Id>,
    Query(q): Query<StreamQuery>,
    req: Request,
) -> AppResult<Response> {
    if !verify(&state.config.stream_key, id, q.tier, q.exp, &q.sig, now()) {
        return Err(AppError::Forbidden);
    }
    let (path, mime) = if q.tier == Tier::Original {
        if !setting_bool(&state.db, "allow_original", false).await {
            return Err(AppError::Forbidden);
        }
        let p: String = sqlx::query_scalar("SELECT path FROM tracks WHERE id = ?")
            .bind(id)
            .fetch_optional(&state.db)
            .await?
            .ok_or(AppError::NotFound)?;
        (std::path::PathBuf::from(p), None)
    } else {
        (tier_file(&state, id, q.tier).await?, Some("audio/mp4"))
    };
    serve_file(&state, &path, mime, req).await
}

/// Path of a built transcode tier, building it on the fly (normal priority) when missing. 503 when too many live builds run.
pub async fn tier_file(state: &AppState, id: Id, tier: Tier) -> AppResult<std::path::PathBuf> {
    let p = crate::transcode::tier_path(state, id, tier);
    if !p.exists() {
        // The spawned task finishes (and keeps the file) even if the client leaves.
        let permit = state
            .transcode
            .live
            .clone()
            .try_acquire_owned()
            .map_err(|_| AppError::Busy(5))?;
        let st = state.clone();
        tokio::spawn(async move {
            let r = crate::transcode::build_tier(&st, id, tier, false).await;
            drop(permit);
            r
        })
        .await
        .map_err(anyhow::Error::from)??;
    }
    Ok(p)
}

/// Serves a file with Range/If-Modified-Since (tower-http) plus ETag and immutable caching; counts active streams.
pub async fn serve_file(
    state: &AppState,
    path: &std::path::Path,
    mime: Option<&'static str>,
    req: Request,
) -> AppResult<Response> {
    let meta = tokio::fs::metadata(path)
        .await
        .map_err(|_| AppError::NotFound)?;
    let mtime = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let etag = format!("\"{:x}-{:x}\"", meta.len(), mtime);
    let cache = HeaderValue::from_static("private, max-age=31536000, immutable");
    if req
        .headers()
        .get(header::IF_NONE_MATCH)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|v| v.split(',').any(|t| t.trim() == etag))
    {
        return Ok((
            StatusCode::NOT_MODIFIED,
            [(header::ETAG, etag)],
            [(header::CACHE_CONTROL, cache)],
        )
            .into_response());
    }
    let res = ServeFile::new(path)
        .oneshot(req)
        .await
        .map_err(anyhow::Error::from)?;
    let (mut parts, body) = res.into_parts();
    if parts.status.is_success() {
        parts.headers.insert(
            header::ETAG,
            HeaderValue::from_str(&etag).map_err(anyhow::Error::from)?,
        );
        parts.headers.insert(header::CACHE_CONTROL, cache);
        parts
            .headers
            .insert(header::ACCEPT_RANGES, HeaderValue::from_static("bytes"));
        if let Some(m) = mime {
            parts
                .headers
                .insert(header::CONTENT_TYPE, HeaderValue::from_static(m));
        }
    }
    state.active_streams.fetch_add(1, Ordering::Relaxed);
    let body = Body::new(Counted {
        inner: Body::new(body),
        state: state.clone(),
    });
    Ok(Response::from_parts(parts, body))
}

/// Body wrapper that keeps `active_streams` incremented until the response body is dropped.
struct Counted {
    inner: Body,
    state: AppState,
}

impl Drop for Counted {
    fn drop(&mut self) {
        self.state.active_streams.fetch_sub(1, Ordering::Relaxed);
    }
}

impl http_body::Body for Counted {
    type Data = axum::body::Bytes;
    type Error = axum::Error;
    fn poll_frame(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
    ) -> Poll<Option<Result<http_body::Frame<Self::Data>, Self::Error>>> {
        Pin::new(&mut self.inner).poll_frame(cx)
    }
    fn is_end_stream(&self) -> bool {
        self.inner.is_end_stream()
    }
    fn size_hint(&self) -> http_body::SizeHint {
        self.inner.size_hint()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn signed_url_checks() {
        let k = b"key";
        let s = sign(k, 5, Tier::Normal, 1000);
        assert!(verify(k, 5, Tier::Normal, 1000, &s, 900));
        assert!(!verify(k, 5, Tier::Normal, 1000, &s, 1001), "expired");
        assert!(!verify(k, 6, Tier::Normal, 1000, &s, 900), "other id");
        assert!(!verify(k, 5, Tier::High, 1000, &s, 900), "other tier");
        assert!(!verify(k, 5, Tier::Normal, 2000, &s, 900), "other exp");
        let mut t = s.clone().into_bytes();
        t[0] = if t[0] == b'a' { b'b' } else { b'a' };
        assert!(
            !verify(
                k,
                5,
                Tier::Normal,
                1000,
                std::str::from_utf8(&t).unwrap(),
                900
            ),
            "tampered"
        );
        assert!(!verify(k, 5, Tier::Normal, 1000, "zz", 900));
    }
}
