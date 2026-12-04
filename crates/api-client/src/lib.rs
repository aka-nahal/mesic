//! Typed client for the Mesic `/api/v1` JSON API.
use std::sync::{Arc, Mutex};

use mesic_core::*;
use reqwest::{Method, StatusCode};
use serde::de::DeserializeOwned;
use url::Url;

pub use reqwest;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("invalid server url: {0}")]
    Url(#[from] url::ParseError),
    #[error("network: {0}")]
    Http(#[from] reqwest::Error),
    #[error("server returned {status}: {body}")]
    Status { status: u16, body: String },
    #[error("not logged in")]
    NoSession,
}
pub type Result<T> = std::result::Result<T, Error>;

impl Error {
    /// HTTP status of a non-2xx answer.
    pub fn status(&self) -> Option<u16> {
        match self {
            Error::Status { status, .. } => Some(*status),
            _ => None,
        }
    }
    /// The server could not be reached (offline, DNS, timeout, connection reset).
    pub fn is_network(&self) -> bool {
        matches!(self, Error::Http(e) if !e.is_decode() && !e.is_builder())
    }
}

type TokenHook = Arc<dyn Fn(&TokenPair) + Send + Sync>;

#[derive(Clone)]
pub struct Client {
    http: reqwest::Client,
    server: Url,
    tokens: Arc<Mutex<Option<TokenPair>>>,
    on_tokens: Option<TokenHook>,
}

impl Client {
    /// `server` is the server root, e.g. `https://music.example.com` or `http://192.168.1.5:8080/mesic`.
    pub fn new(server: &str, tokens: Option<TokenPair>) -> Result<Self> {
        let mut server = Url::parse(server.trim())?;
        if !server.path().ends_with('/') {
            server.set_path(&format!("{}/", server.path()));
        }
        Ok(Self {
            http: reqwest::Client::new(),
            server,
            tokens: Arc::new(Mutex::new(tokens)),
            on_tokens: None,
        })
    }

    /// Called whenever tokens change (login or refresh) so the app can persist them.
    pub fn on_tokens(mut self, f: impl Fn(&TokenPair) + Send + Sync + 'static) -> Self {
        self.on_tokens = Some(Arc::new(f));
        self
    }

    pub fn server(&self) -> &Url {
        &self.server
    }
    pub fn tokens(&self) -> Option<TokenPair> {
        self.tokens.lock().unwrap().clone()
    }

    /// `<server>/api/v1/<path>`
    pub fn api_url(&self, path: &str) -> Result<Url> {
        Ok(self
            .server
            .join("api/v1/")?
            .join(path.trim_start_matches('/'))?)
    }

    /// Resolve an absolute or server-relative URL (e.g. from `StreamUrl`).
    pub fn resolve(&self, url: &str) -> Result<Url> {
        Ok(match Url::parse(url) {
            Ok(u) => u,
            Err(_) => self.server.join(url.trim_start_matches('/'))?,
        })
    }

    /// `ws(s)://<server>/api/v1/ws?token=<access>`
    pub fn ws_url(&self) -> Result<Url> {
        let access = self.tokens().ok_or(Error::NoSession)?.access_token;
        let mut u = self.api_url("ws")?;
        let scheme = if u.scheme() == "https" { "wss" } else { "ws" };
        u.set_scheme(scheme).ok();
        u.query_pairs_mut().append_pair("token", &access);
        Ok(u)
    }

    fn set_tokens(&self, t: TokenPair) {
        if let Some(f) = &self.on_tokens {
            f(&t)
        }
        *self.tokens.lock().unwrap() = Some(t);
    }

    async fn send_raw(
        &self,
        method: Method,
        url: &Url,
        body: Option<&serde_json::Value>,
    ) -> Result<reqwest::Response> {
        let mut retried = false;
        loop {
            let mut req = self.http.request(method.clone(), url.clone());
            if let Some(t) = self.tokens() {
                req = req.bearer_auth(t.access_token)
            }
            if let Some(b) = body {
                req = req.json(b)
            }
            let res = req.send().await?;
            if res.status() == StatusCode::UNAUTHORIZED && !retried {
                if let Some(t) = self.tokens() {
                    retried = true;
                    self.refresh(&t.refresh_token).await?;
                    continue;
                }
            }
            return check(res).await;
        }
    }

    async fn call<T: DeserializeOwned>(
        &self,
        method: Method,
        path: &str,
        body: Option<serde_json::Value>,
    ) -> Result<T> {
        Ok(self
            .send_raw(method, &self.api_url(path)?, body.as_ref())
            .await?
            .json()
            .await?)
    }
    async fn get<T: DeserializeOwned>(&self, path: &str) -> Result<T> {
        self.call(Method::GET, path, None).await
    }
    async fn unit(
        &self,
        method: Method,
        path: &str,
        body: Option<serde_json::Value>,
    ) -> Result<()> {
        self.send_raw(method, &self.api_url(path)?, body.as_ref())
            .await
            .map(drop)
    }

    // ---------- auth ----------
    pub async fn login(
        &self,
        username: &str,
        password: &str,
        device_name: Option<String>,
    ) -> Result<TokenPair> {
        let body = LoginRequest {
            username: username.into(),
            password: password.into(),
            device_name,
        };
        let res = self
            .http
            .post(self.api_url("auth/login")?)
            .json(&body)
            .send()
            .await?;
        let t: TokenPair = check(res).await?.json().await?;
        self.set_tokens(t.clone());
        Ok(t)
    }
    pub async fn refresh(&self, refresh_token: &str) -> Result<TokenPair> {
        let body = RefreshRequest {
            refresh_token: refresh_token.into(),
        };
        let res = self
            .http
            .post(self.api_url("auth/refresh")?)
            .json(&body)
            .send()
            .await?;
        let t: TokenPair = check(res).await?.json().await?;
        self.set_tokens(t.clone());
        Ok(t)
    }
    pub async fn me(&self) -> Result<User> {
        self.get("me").await
    }

    // ---------- library ----------
    pub async fn artists(&self) -> Result<Vec<Artist>> {
        self.get("artists").await
    }
    pub async fn artist(&self, id: Id) -> Result<ArtistDetail> {
        self.get(&format!("artists/{id}")).await
    }
    /// `sort`: "newest" | "name"
    pub async fn albums(&self, sort: &str) -> Result<Vec<Album>> {
        self.get(&format!("albums?sort={sort}")).await
    }
    pub async fn album(&self, id: Id) -> Result<AlbumDetail> {
        self.get(&format!("albums/{id}")).await
    }
    pub async fn track(&self, id: Id) -> Result<Track> {
        self.get(&format!("tracks/{id}")).await
    }
    pub async fn home(&self) -> Result<Vec<HomeSection>> {
        self.get("home").await
    }
    pub async fn lyrics(&self, id: Id) -> Result<Lyrics> {
        self.get(&format!("tracks/{id}/lyrics")).await
    }

    pub async fn search(&self, q: &str) -> Result<SearchResults> {
        let mut u = self.api_url("search")?;
        u.query_pairs_mut().append_pair("q", q);
        Ok(self.send_raw(Method::GET, &u, None).await?.json().await?)
    }
    pub async fn recent_searches(&self) -> Result<Vec<String>> {
        self.get("search/recent").await
    }

    pub async fn set_liked(&self, track_id: Id, liked: bool) -> Result<()> {
        let m = if liked { Method::PUT } else { Method::DELETE };
        self.unit(m, &format!("tracks/{track_id}/like"), None).await
    }
    pub async fn liked(&self) -> Result<Vec<Track>> {
        self.get("me/liked").await
    }

    // ---------- playlists ----------
    pub async fn playlists(&self) -> Result<Vec<Playlist>> {
        self.get("playlists").await
    }
    pub async fn playlist(&self, id: Id) -> Result<PlaylistDetail> {
        self.get(&format!("playlists/{id}")).await
    }
    pub async fn create_playlist(&self, name: &str) -> Result<Playlist> {
        self.call(
            Method::POST,
            "playlists",
            Some(json(&CreatePlaylist {
                name: name.into(),
                ..Default::default()
            })),
        )
        .await
    }
    pub async fn playlist_add(&self, id: Id, track_ids: Vec<Id>) -> Result<()> {
        self.unit(
            Method::POST,
            &format!("playlists/{id}/tracks"),
            Some(json(&AddTracks {
                track_ids,
                position: None,
            })),
        )
        .await
    }
    /// Removes entries by 0-based position (a playlist may hold a track twice).
    pub async fn playlist_remove(&self, id: Id, positions: Vec<usize>) -> Result<()> {
        self.unit(
            Method::DELETE,
            &format!("playlists/{id}/tracks"),
            Some(json(&RemoveTracks { positions })),
        )
        .await
    }

    // ---------- playback ----------
    pub async fn report_play(&self, r: &PlayReport) -> Result<()> {
        self.unit(Method::POST, "plays", Some(json(r))).await
    }
    /// Signed stream URL, already resolved to an absolute URL.
    pub async fn stream_url(&self, id: Id, tier: Tier) -> Result<StreamUrl> {
        let mut s: StreamUrl = self
            .get(&format!("tracks/{id}/stream-url?tier={}", tier.as_str()))
            .await?;
        s.url = self.resolve(&s.url)?.to_string();
        Ok(s)
    }
    /// Fetches a (signed) URL from byte `from` on: a Range request when `from > 0`, so an
    /// interrupted download resumes. The caller checks for 206 vs 200.
    pub async fn fetch_from(&self, url: &str, from: u64) -> Result<reqwest::Response> {
        let mut req = self.http.get(self.resolve(url)?);
        if from > 0 {
            req = req.header(reqwest::header::RANGE, format!("bytes={from}-"));
        }
        check(req.send().await?).await
    }

    // ---------- devices ----------
    /// Licence check-in for downloads: returns this device's download key and limits.
    /// A revoked device or removed user answers 401 (after a failed refresh).
    pub async fn checkin(&self) -> Result<DeviceCheckin> {
        self.call(Method::POST, "devices/checkin", None).await
    }

    pub async fn cover(&self, cover_id: &str, size: u32) -> Result<Vec<u8>> {
        let u = self.api_url(&format!("covers/{cover_id}?size={size}"))?;
        Ok(self
            .send_raw(Method::GET, &u, None)
            .await?
            .bytes()
            .await?
            .to_vec())
    }
}

fn json(v: &impl serde::Serialize) -> serde_json::Value {
    serde_json::to_value(v).expect("serializable")
}

async fn check(res: reqwest::Response) -> Result<reqwest::Response> {
    if res.status().is_success() {
        return Ok(res);
    }
    let status = res.status().as_u16();
    Err(Error::Status {
        status,
        body: res.text().await.unwrap_or_default(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    fn client(server: &str) -> Client {
        Client::new(server, None).unwrap()
    }

    #[test]
    fn builds_urls() {
        for s in ["http://h:8080", "http://h:8080/"] {
            assert_eq!(
                client(s).api_url("albums/3").unwrap().as_str(),
                "http://h:8080/api/v1/albums/3"
            );
        }
        let c = client("https://h/mesic");
        assert_eq!(
            c.api_url("/search?q=a").unwrap().as_str(),
            "https://h/mesic/api/v1/search?q=a"
        );
        assert_eq!(
            c.resolve("/api/v1/stream/1?sig=x").unwrap().as_str(),
            "https://h/mesic/api/v1/stream/1?sig=x"
        );
        assert_eq!(
            c.resolve("https://cdn/x").unwrap().as_str(),
            "https://cdn/x"
        );
        assert!(c.ws_url().is_err());
    }

    #[test]
    fn detail_serde() {
        let j = r#"{"album":{"id":1,"title":"A","artist_id":2,"artist":"B","year":null,"genre":null,
            "track_count":0,"duration_ms":0,"cover_id":null},"tracks":[]}"#;
        let d: AlbumDetail = serde_json::from_str(j).unwrap();
        assert_eq!(d.album.title, "A");
    }

    fn pair(access: &str) -> String {
        format!(
            r#"{{"access_token":"{access}","refresh_token":"r2","expires_in":900,"device_id":null,"user":{{"id":1,"username":"u","role":"user"}}}}"#
        )
    }

    /// First request gets 401, client refreshes once and retries with the new token.
    #[tokio::test]
    async fn refreshes_on_401() {
        let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = l.local_addr().unwrap();
        let srv = tokio::spawn(async move {
            let mut seen = vec![];
            for _ in 0..3 {
                let (mut s, _) = l.accept().await.unwrap();
                let mut buf = vec![0; 4096];
                let n = s.read(&mut buf).await.unwrap();
                let req = String::from_utf8_lossy(&buf[..n]).to_string();
                let (code, body) = if req.starts_with("POST /api/v1/auth/refresh") {
                    ("200 OK", pair("new"))
                } else if req.contains("Bearer new") {
                    (
                        "200 OK",
                        r#"{"id":1,"username":"u","role":"user"}"#.to_string(),
                    )
                } else {
                    ("401 Unauthorized", String::new())
                };
                seen.push(req.lines().next().unwrap().to_string());
                let resp = format!("HTTP/1.1 {code}\r\ncontent-type: application/json\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}", body.len());
                s.write_all(resp.as_bytes()).await.unwrap();
            }
            seen
        });
        let old: TokenPair = serde_json::from_str(&pair("old")).unwrap();
        let c = Client::new(&format!("http://{addr}"), Some(old)).unwrap();
        let me = c.me().await.unwrap();
        assert_eq!(me.username, "u");
        assert_eq!(c.tokens().unwrap().access_token, "new");
        let seen = srv.await.unwrap();
        assert_eq!(seen[1], "POST /api/v1/auth/refresh HTTP/1.1");
    }

    #[tokio::test]
    async fn checkin_and_ranged_fetch() {
        let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = l.local_addr().unwrap();
        let srv = tokio::spawn(async move {
            let mut seen = vec![];
            for _ in 0..2 {
                let (mut s, _) = l.accept().await.unwrap();
                let mut buf = vec![0; 4096];
                let n = s.read(&mut buf).await.unwrap();
                let req = String::from_utf8_lossy(&buf[..n]).to_string();
                let (code, body) = if req.starts_with("POST /api/v1/devices/checkin") {
                    ("200 OK", r#"{"device_id":"d1","download_key":"KEY","downloads_allowed":true,"checkin_interval_days":30,"server_time":5}"#.to_string())
                } else {
                    ("206 Partial Content", "56789".to_string())
                };
                seen.push(req.to_lowercase());
                let resp = format!(
                    "HTTP/1.1 {code}\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{body}",
                    body.len()
                );
                s.write_all(resp.as_bytes()).await.unwrap();
            }
            seen
        });
        let c = Client::new(
            &format!("http://{addr}"),
            Some(serde_json::from_str(&pair("a")).unwrap()),
        )
        .unwrap();
        let ck = c.checkin().await.unwrap();
        assert_eq!(
            (ck.download_key.as_str(), ck.checkin_interval_days),
            ("KEY", 30)
        );
        let r = c.fetch_from("/api/v1/stream/1?sig=x", 5).await.unwrap();
        assert_eq!(r.status().as_u16(), 206);
        assert_eq!(r.text().await.unwrap(), "56789");
        let seen = srv.await.unwrap();
        assert!(seen[0].contains("authorization: bearer a"));
        assert!(
            seen[1].starts_with("get /api/v1/stream/1?sig=x")
                && seen[1].contains("range: bytes=5-")
        );
    }
}
