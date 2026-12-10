//! Signed stream URLs and the `/api/v1/stream/{id}` endpoint (Range, If-Range, ETag, long cache).
//!
//! First play of a tier that isn't built yet streams while encoding: one ffmpeg run writes a
//! fragmented MP4 that the response tails (200, no Range support on that response) and the
//! faststart file kept for later plays (which get Range/ETag/caching as usual). Requests for a
//! (track, tier) whose build is already running wait for it instead of starting another
//! ffmpeg, and failed builds are remembered until the next scan.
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
use std::path::PathBuf;
use std::pin::Pin;
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::task::{Context, Poll};
use std::time::Duration;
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
        tier: Some(tier),
        ..Default::default()
    }
}

/// Codec name guessed from a source file's extension (as stored in `tracks.format`), for when
/// [`probe_codec`] can't read the file. `.m4a`/`.mp4` hold AAC or ALAC; above 500 kbps it can
/// only be ALAC.
pub fn source_codec(format: &str, bitrate_kbps: Option<u32>) -> String {
    let f = format.trim().to_ascii_lowercase();
    match f.as_str() {
        "flac" => "FLAC",
        "mp3" => "MP3",
        "m4a" | "mp4" | "m4b" if bitrate_kbps.is_some_and(|b| b > 500) => "ALAC",
        "m4a" | "mp4" | "m4b" | "aac" => "AAC",
        "alac" => "ALAC",
        "ogg" | "oga" => "Vorbis",
        "opus" => "Opus",
        "wav" | "wave" => "WAV",
        "aif" | "aiff" | "aifc" => "AIFF",
        "ape" => "APE",
        "wv" => "WavPack",
        "wma" => "WMA",
        "dsf" | "dff" => "DSD",
        "" => "Original",
        other => return other.to_ascii_uppercase(),
    }
    .to_string()
}

/// The codec inside a source file, read from its headers: an extension doesn't say it all
/// (`.ogg` holds Vorbis or Opus, `.m4a` AAC or ALAC). None when the file can't be read.
pub fn probe_codec(path: &std::path::Path) -> Option<&'static str> {
    use lofty::file::{AudioFile, FileType};
    use lofty::mp4::Mp4Codec;
    let file_type = lofty::probe::Probe::open(path)
        .ok()?
        .guess_file_type()
        .ok()?
        .file_type()?;
    Some(match file_type {
        FileType::Flac => "FLAC",
        FileType::Mpeg => "MP3",
        FileType::Aac => "AAC",
        FileType::Opus => "Opus",
        FileType::Vorbis => "Vorbis",
        FileType::Speex => "Speex",
        FileType::Wav => "WAV",
        FileType::Aiff => "AIFF",
        FileType::Ape => "APE",
        FileType::WavPack => "WavPack",
        FileType::Mpc => "Musepack",
        FileType::Mp4 => {
            let mut f = std::fs::File::open(path).ok()?;
            let mp4 =
                lofty::mp4::Mp4File::read_from(&mut f, lofty::config::ParseOptions::new()).ok()?;
            match mp4.properties().codec() {
                Mp4Codec::AAC => "AAC",
                Mp4Codec::ALAC => "ALAC",
                Mp4Codec::MP3 => "MP3",
                Mp4Codec::FLAC => "FLAC",
                _ => return None,
            }
        }
        _ => return None,
    })
}

/// Whether a source codec is lossless.
pub fn is_lossless(codec: &str) -> bool {
    matches!(
        codec,
        "FLAC" | "ALAC" | "WAV" | "AIFF" | "APE" | "WavPack" | "DSD"
    )
}

/// [`signed_url`] plus what it serves: codec, bitrate and sample rate (from the scanned
/// source for `original`; the encoder settings for transcoded tiers). 404 for unknown tracks.
pub async fn signed_url_with_info(
    state: &AppState,
    id: Id,
    tier: Tier,
) -> Result<Option<StreamUrl>, sqlx::Error> {
    type Row = (String, Option<String>, Option<i64>, Option<i64>);
    let row: Option<Row> =
        sqlx::query_as("SELECT path, format, bitrate, sample_rate FROM tracks WHERE id = ?")
            .bind(id)
            .fetch_optional(&state.db)
            .await?;
    let Some((path, format, bitrate, rate)) = row else {
        return Ok(None);
    };
    let mut s = signed_url(state, id, tier);
    let positive = |v: Option<i64>| v.filter(|v| *v > 0).and_then(|v| u32::try_from(v).ok());
    match tier.kbps() {
        Some(kbps) => {
            s.codec = Some("AAC".into());
            s.bitrate_kbps = Some(kbps);
            s.sample_rate = Some(crate::transcode::output_sample_rate(rate));
        }
        None => {
            let kbps = positive(bitrate);
            // What the file really holds; the extension only when it can't be read.
            let probed =
                tokio::task::spawn_blocking(move || probe_codec(std::path::Path::new(&path)))
                    .await
                    .ok()
                    .flatten();
            let codec = probed.map_or_else(
                || source_codec(format.as_deref().unwrap_or(""), kbps),
                str::to_string,
            );
            s.lossless = is_lossless(&codec);
            s.codec = Some(codec);
            s.bitrate_kbps = kbps;
            s.sample_rate = positive(rate);
        }
    }
    Ok(Some(s))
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
    if q.tier == Tier::Original {
        if !setting_bool(&state.db, "allow_original", false).await {
            return Err(AppError::Forbidden);
        }
        let p: String = sqlx::query_scalar("SELECT path FROM tracks WHERE id = ?")
            .bind(id)
            .fetch_optional(&state.db)
            .await?
            .ok_or(AppError::NotFound)?;
        return serve_file(&state, std::path::Path::new(&p), None, req).await;
    }
    let p = crate::transcode::tier_path(&state, id, q.tier);
    if !p.exists() {
        check_not_failed(&state, id, q.tier)?;
        // A request for the whole file streams while encoding; ranges wait for the file.
        let whole = req
            .headers()
            .get(header::RANGE)
            .is_none_or(|r| r.as_bytes().trim_ascii() == b"bytes=0-");
        if whole {
            if let Some(b) = crate::transcode::begin_build(&state, id, q.tier) {
                return live_stream(&state, id, q.tier, b).await;
            }
        }
        tier_file(&state, id, q.tier).await?;
    }
    serve_file(&state, &p, Some("audio/mp4"), req).await
}

fn check_not_failed(state: &AppState, id: Id, tier: Tier) -> AppResult<()> {
    if crate::transcode::has_failed(state, id, tier) {
        return Err(anyhow::anyhow!(
            "transcoding track {id} ({}) failed before; it is retried after the next scan",
            tier.as_str()
        )
        .into());
    }
    Ok(())
}

/// Path of a built transcode tier, building it on the fly (normal priority) when missing, or
/// waiting for a build that is already running. 503 when too many live builds run.
pub async fn tier_file(state: &AppState, id: Id, tier: Tier) -> AppResult<PathBuf> {
    let p = crate::transcode::tier_path(state, id, tier);
    loop {
        if p.exists() {
            return Ok(p);
        }
        check_not_failed(state, id, tier)?;
        let Some(building) = crate::transcode::begin_build(state, id, tier) else {
            crate::transcode::wait_build(state, id, tier).await;
            continue;
        };
        let permit = state
            .transcode
            .live
            .clone()
            .try_acquire_owned()
            .map_err(|_| AppError::Busy(5))?;
        // The spawned task finishes (and keeps the file) even if the client leaves.
        let st = state.clone();
        return tokio::spawn(async move {
            let r = crate::transcode::build_tier(&st, id, tier, false).await;
            if r.is_err() {
                crate::transcode::mark_failed(&st, id, tier);
            }
            drop(permit);
            drop(building);
            r
        })
        .await
        .map_err(anyhow::Error::from)?;
    }
}

/// A temp file removed when the last holder drops it.
struct TempFile(PathBuf);

impl Drop for TempFile {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

/// Fragments of the live output (microseconds), so bytes flow while ffmpeg encodes.
const LIVE_FRAGMENT_US: &str = "1000000";

/// First play of an unbuilt tier: one ffmpeg run writes a fragmented MP4 (tailed into this
/// 200 response, no Range) and the faststart tier file. ffmpeg runs to the end even if the
/// client leaves, so the file is cached for later plays.
async fn live_stream(
    state: &AppState,
    id: Id,
    tier: Tier,
    building: crate::transcode::Building,
) -> AppResult<Response> {
    let permit = state
        .transcode
        .live
        .clone()
        .try_acquire_owned()
        .map_err(|_| AppError::Busy(5))?;
    let j = crate::transcode::job(state, id, tier).await?;
    let live = Arc::new(TempFile(
        j.out
            .with_extension(format!("live-{}.m4a", crate::auth::random_token(6))),
    ));
    let mut cmd = crate::transcode::command(state, &j, false);
    cmd.args(&j.enc)
        .args([
            "-movflags",
            "frag_keyframe+empty_moov+default_base_moof",
            "-frag_duration",
            LIVE_FRAGMENT_US,
            "-f",
            "mp4",
        ])
        .arg(&live.0);
    crate::transcode::faststart_output(&mut cmd, &j);
    cmd.stdout(std::process::Stdio::null());
    // Some(true) = built, Some(false) = failed.
    let (done_tx, mut done) = tokio::sync::watch::channel(None::<bool>);
    let st = state.clone();
    let live_file = live.clone();
    tokio::spawn(async move {
        let res = cmd.output().await;
        let ok = if matches!(&res, Ok(o) if o.status.success()) {
            match crate::transcode::finish(&st, &j, id, tier).await {
                Ok(_) => true,
                Err(e) => {
                    tracing::warn!("transcode {id}/{}: {e:?}", tier.as_str());
                    false
                }
            }
        } else {
            let e = crate::transcode::failure(&j, id, res).await;
            tracing::warn!("transcode {id}/{}: {e:?}", tier.as_str());
            false
        };
        if !ok {
            crate::transcode::mark_failed(&st, id, tier);
        }
        drop(permit);
        drop(building);
        let _ = done_tx.send(Some(ok));
        drop(live_file);
    });
    // Answer once the first bytes exist (or with an error when ffmpeg fails before that).
    let file = loop {
        if let Ok(f) = tokio::fs::File::open(&live.0).await {
            if f.metadata().await.is_ok_and(|m| m.len() > 0) {
                break f;
            }
        }
        // `live` is still held here, so a finished run left its output: only failures end here.
        if done.borrow().is_some() {
            return Err(anyhow::anyhow!("transcoding track {id} failed").into());
        }
        let _ = tokio::time::timeout(Duration::from_millis(20), done.changed()).await;
    };
    let body = futures_util::stream::unfold(
        (file, done, live, vec![0u8; 64 * 1024]),
        |(mut file, mut done, live, mut buf)| async move {
            use tokio::io::AsyncReadExt;
            loop {
                let finished = *done.borrow();
                match file.read(&mut buf).await {
                    Ok(0) => match finished {
                        // Read once more after the end was signalled, then stop.
                        Some(true) => return None,
                        Some(false) => {
                            let e = std::io::Error::other("transcode failed");
                            return Some((Err(e), (file, done, live, buf)));
                        }
                        None => {
                            let _ = tokio::time::timeout(Duration::from_millis(50), done.changed())
                                .await;
                        }
                    },
                    Ok(n) => {
                        let chunk = axum::body::Bytes::copy_from_slice(&buf[..n]);
                        return Some((Ok(chunk), (file, done, live, buf)));
                    }
                    Err(e) => return Some((Err(e), (file, done, live, buf))),
                }
            }
        },
    );
    state.active_streams.fetch_add(1, Ordering::Relaxed);
    let body = Body::new(Counted {
        inner: Body::from_stream(body),
        state: state.clone(),
    });
    Ok((
        StatusCode::OK,
        [
            (header::CONTENT_TYPE, HeaderValue::from_static("audio/mp4")),
            (header::CACHE_CONTROL, HeaderValue::from_static("no-store")),
            (header::ACCEPT_RANGES, HeaderValue::from_static("none")),
        ],
        body,
    )
        .into_response())
}

/// Serves a file with Range/If-Modified-Since (tower-http) plus ETag, If-Range and immutable
/// caching; counts active streams.
pub async fn serve_file(
    state: &AppState,
    path: &std::path::Path,
    mime: Option<&'static str>,
    mut req: Request,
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
    // If-Range: a validator that isn't our current ETag (or any date) means the client's
    // partial copy may be stale, so send the whole file (RFC 9110 13.1.5).
    if req
        .headers()
        .get(header::IF_RANGE)
        .is_some_and(|v| v.as_bytes() != etag.as_bytes())
    {
        req.headers_mut().remove(header::RANGE);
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

    #[test]
    fn source_codecs() {
        assert_eq!(source_codec("flac", Some(900)), "FLAC");
        assert_eq!(source_codec("FLAC", None), "FLAC");
        assert_eq!(source_codec("mp3", Some(320)), "MP3");
        assert_eq!(source_codec("m4a", Some(256)), "AAC");
        assert_eq!(source_codec("m4a", Some(1100)), "ALAC");
        assert_eq!(source_codec("m4a", None), "AAC");
        assert_eq!(source_codec("ogg", None), "Vorbis");
        assert_eq!(source_codec("wv", None), "WavPack");
        assert_eq!(source_codec("", None), "Original");
        assert_eq!(source_codec("xyz", None), "XYZ");
        assert!(is_lossless("FLAC") && is_lossless("ALAC") && is_lossless("WAV"));
        assert!(!is_lossless("MP3") && !is_lossless("AAC") && !is_lossless("Original"));
    }

    #[test]
    fn transcode_sample_rates() {
        use crate::transcode::output_sample_rate;
        assert_eq!(output_sample_rate(Some(44100)), 44100);
        assert_eq!(output_sample_rate(Some(96000)), 48000);
        assert_eq!(output_sample_rate(Some(48000)), 48000);
        assert_eq!(output_sample_rate(Some(88200)), 44100);
        assert_eq!(output_sample_rate(None), 44100);
        assert_eq!(output_sample_rate(Some(0)), 44100);
    }
}
