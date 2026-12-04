//! Tiny HTTP server on 127.0.0.1 (random port) that decrypts downloads on the fly with Range
//! support, so both audio engines just get a URL: `http://127.0.0.1:<port>/<token>/<id>.m4a`.
//! The token is random per app session; a wrong token is a 404, a locked vault a 403.
use std::{convert::Infallible, sync::Arc};

use http_body_util::{combinators::BoxBody, BodyExt, Empty, StreamBody};
use hyper::{
    body::{Bytes, Frame, Incoming},
    header, Method, Request, Response, StatusCode,
};
use hyper_util::rt::TokioIo;
use mesic_core::Id;

use crate::mcache::{Reader, CHUNK};

pub enum Deny {
    Locked,
    NotFound,
}

/// Opens a decrypting reader for a downloaded track, or says why not.
pub trait Vault: Send + Sync + 'static {
    fn open(&self, id: Id) -> Result<(Reader, String), Deny>;
}

type Body = BoxBody<Bytes, std::io::Error>;

/// Binds 127.0.0.1:0 and serves in the background. Returns the base URL including the token.
pub async fn start(vault: Arc<dyn Vault>) -> std::io::Result<String> {
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0)).await?;
    let port = listener.local_addr()?.port();
    let token: String = crate::mcache::random_bytes::<16>().iter().map(|b| format!("{b:02x}")).collect();
    let base = format!("http://127.0.0.1:{port}/{token}/");
    tokio::spawn(async move {
        loop {
            let Ok((stream, _)) = listener.accept().await else { continue };
            let (vault, token) = (vault.clone(), token.clone());
            tokio::spawn(async move {
                let svc = hyper::service::service_fn(move |req| {
                    let (vault, token) = (vault.clone(), token.clone());
                    async move { Ok::<_, Infallible>(handle(&*vault, &token, req).await) }
                });
                let _ = hyper::server::conn::http1::Builder::new().serve_connection(TokioIo::new(stream), svc).await;
            });
        }
    });
    Ok(base)
}

fn empty(status: StatusCode) -> Response<Body> {
    let mut r = Response::new(Empty::new().map_err(|never| match never {}).boxed());
    *r.status_mut() = status;
    r
}

/// Parses a single `bytes=` range against `len` → inclusive (start, end). `Err` = unsatisfiable.
fn parse_range(h: &str, len: u64) -> Option<Result<(u64, u64), ()>> {
    let spec = h.trim().strip_prefix("bytes=")?;
    if spec.contains(',') {
        return None; // multi-range: serve the whole file
    }
    let (a, b) = spec.split_once('-')?;
    let (a, b) = (a.trim(), b.trim());
    let r = if a.is_empty() {
        let n: u64 = b.parse().ok()?;
        if n == 0 || len == 0 { Err(()) } else { Ok((len.saturating_sub(n), len - 1)) }
    } else {
        let s: u64 = a.parse().ok()?;
        let e: u64 = if b.is_empty() { u64::MAX } else { b.parse().ok()? };
        if s >= len || e < s { Err(()) } else { Ok((s, e.min(len - 1))) }
    };
    Some(r)
}

async fn handle(vault: &dyn Vault, token: &str, req: Request<Incoming>) -> Response<Body> {
    if req.method() != Method::GET && req.method() != Method::HEAD {
        return empty(StatusCode::METHOD_NOT_ALLOWED);
    }
    let mut parts = req.uri().path().trim_start_matches('/').splitn(2, '/');
    let (Some(t), Some(file)) = (parts.next(), parts.next()) else { return empty(StatusCode::NOT_FOUND) };
    let id = file.split('.').next().and_then(|s| s.parse::<Id>().ok());
    let (true, Some(id)) = (t == token, id) else { return empty(StatusCode::NOT_FOUND) };
    let (reader, mime) = match vault.open(id) {
        Ok(v) => v,
        Err(Deny::Locked) => return empty(StatusCode::FORBIDDEN),
        Err(Deny::NotFound) => return empty(StatusCode::NOT_FOUND),
    };
    let len = reader.len();
    let range = req.headers().get(header::RANGE).and_then(|v| v.to_str().ok()).and_then(|h| parse_range(h, len));
    let (status, start, end) = match range {
        None => (StatusCode::OK, 0, len),
        Some(Ok((s, e))) => (StatusCode::PARTIAL_CONTENT, s, e + 1),
        Some(Err(())) => {
            let mut r = empty(StatusCode::RANGE_NOT_SATISFIABLE);
            r.headers_mut().insert(header::CONTENT_RANGE, format!("bytes */{len}").parse().unwrap());
            return r;
        }
    };
    let body = if req.method() == Method::HEAD || start >= end { Empty::new().map_err(|never| match never {}).boxed() } else { stream(reader, start, end) };
    let mut r = Response::new(body);
    *r.status_mut() = status;
    let h = r.headers_mut();
    h.insert(header::CONTENT_TYPE, mime.parse().unwrap_or(header::HeaderValue::from_static("audio/mp4")));
    h.insert(header::ACCEPT_RANGES, header::HeaderValue::from_static("bytes"));
    h.insert(header::CONTENT_LENGTH, (end - start).into());
    h.insert(header::CACHE_CONTROL, header::HeaderValue::from_static("no-store"));
    if status == StatusCode::PARTIAL_CONTENT {
        h.insert(header::CONTENT_RANGE, format!("bytes {start}-{}/{len}", end - 1).parse().unwrap());
    }
    r
}

/// Body that decrypts one 64 KiB chunk at a time (off the async threads).
fn stream(reader: Reader, start: u64, end: u64) -> Body {
    let s = futures_util::stream::unfold((Some(reader), start), move |(reader, pos)| async move {
        let mut reader = reader?;
        if pos >= end {
            return None;
        }
        let i = pos / CHUNK as u64;
        let (reader, res) = tokio::task::spawn_blocking(move || {
            let r = reader.chunk(i);
            (reader, r)
        })
        .await
        .ok()?;
        match res {
            Ok(c) => {
                let from = (pos - i * CHUNK as u64) as usize;
                let to = ((end - i * CHUNK as u64) as usize).min(c.len());
                let next = i * CHUNK as u64 + to as u64;
                Some((Ok(Frame::data(Bytes::copy_from_slice(&c[from..to]))), (Some(reader), next)))
            }
            Err(e) => Some((Err(e), (None, end))),
        }
    });
    StreamBody::new(s).boxed()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::mcache::{tests::*, Key};
    use std::{
        io::{Read, Write},
        path::PathBuf,
        sync::atomic::{AtomicBool, Ordering},
    };

    struct TestVault {
        path: PathBuf,
        key: Key,
        locked: AtomicBool,
    }
    impl Vault for TestVault {
        fn open(&self, id: Id) -> Result<(Reader, String), Deny> {
            if self.locked.load(Ordering::SeqCst) {
                return Err(Deny::Locked);
            }
            if id != 7 {
                return Err(Deny::NotFound);
            }
            Ok((Reader::open(&self.path, &self.key).map_err(|_| Deny::NotFound)?, "audio/mp4".into()))
        }
    }

    /// Minimal blocking HTTP/1.1 GET → (status, headers, body).
    fn get(url: &str, range: Option<&str>) -> (u16, String, Vec<u8>) {
        let rest = url.strip_prefix("http://").unwrap();
        let (host, path) = rest.split_once('/').unwrap();
        let mut s = std::net::TcpStream::connect(host).unwrap();
        let range = range.map(|r| format!("Range: {r}\r\n")).unwrap_or_default();
        write!(s, "GET /{path} HTTP/1.1\r\nHost: {host}\r\n{range}Connection: close\r\n\r\n").unwrap();
        let mut buf = vec![];
        s.read_to_end(&mut buf).unwrap();
        let split = buf.windows(4).position(|w| w == b"\r\n\r\n").unwrap();
        let head = String::from_utf8_lossy(&buf[..split]).to_lowercase();
        let status = head[9..12].parse().unwrap();
        (status, head, buf[split + 4..].to_vec())
    }

    #[tokio::test]
    async fn serves_ranges_and_enforces_token_and_lock() {
        let key = Key::from_download_key("k");
        let path = tmp("s.mcache");
        let data = sample(3 * CHUNK + 4321);
        encrypt(&path, &key, &data);
        let vault = Arc::new(TestVault { path, key, locked: AtomicBool::new(false) });
        let base = start(vault.clone()).await.unwrap();
        let base2 = base.clone();
        let len = data.len();
        let data2 = data.clone();
        tokio::task::spawn_blocking(move || {
            let (base, data) = (base2, data2);
            let (st, head, body) = get(&format!("{base}7.m4a"), None);
            assert_eq!(st, 200);
            assert!(head.contains("accept-ranges: bytes") && head.contains("content-type: audio/mp4"));
            assert_eq!(body, data);

            let (s, e) = (CHUNK - 5, 2 * CHUNK + 9); // spans three chunks
            let (st, head, body) = get(&format!("{base}7.m4a"), Some(&format!("bytes={s}-{e}")));
            assert_eq!(st, 206);
            assert!(head.contains(&format!("content-range: bytes {s}-{e}/{len}")), "{head}");
            assert_eq!(body, &data[s..=e]);

            let (st, _, body) = get(&format!("{base}7.m4a"), Some("bytes=-100"));
            assert_eq!((st, body.as_slice()), (206, &data[len - 100..]));
            let (st, _, body) = get(&format!("{base}7.m4a"), Some(&format!("bytes={}-", 3 * CHUNK)));
            assert_eq!((st, body.as_slice()), (206, &data[3 * CHUNK..]));
            assert_eq!(get(&format!("{base}7.m4a"), Some(&format!("bytes={len}-"))).0, 416);

            let host = base.trim_end_matches('/').rsplit_once('/').unwrap().0;
            assert_eq!(get(&format!("{host}/deadbeef/7.m4a"), None).0, 404);
            assert_eq!(get(&format!("{base}8.m4a"), None).0, 404);
        })
        .await
        .unwrap();

        vault.locked.store(true, Ordering::SeqCst);
        let st = tokio::task::spawn_blocking(move || get(&format!("{base}7.m4a"), Some("bytes=0-10")).0).await.unwrap();
        assert_eq!(st, 403);
    }

    #[test]
    fn range_parsing() {
        assert_eq!(parse_range("bytes=0-", 10), Some(Ok((0, 9))));
        assert_eq!(parse_range("bytes=2-4", 10), Some(Ok((2, 4))));
        assert_eq!(parse_range("bytes=2-400", 10), Some(Ok((2, 9))));
        assert_eq!(parse_range("bytes=-3", 10), Some(Ok((7, 9))));
        assert_eq!(parse_range("bytes=10-", 10), Some(Err(())));
        assert_eq!(parse_range("bytes=0-1,4-5", 10), None);
        assert_eq!(parse_range("items=0-1", 10), None);
    }
}
