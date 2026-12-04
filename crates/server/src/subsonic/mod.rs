//! OpenSubsonic-compatible `/rest` API (Subsonic 1.16.1 + OpenSubsonic extensions).
//!
//! Every method answers on `/rest/<name>` and `/rest/<name>.view`, GET or POST form.
//! Responses are XML by default, JSON with `f=json` (JSONP with `f=jsonp&callback=`).
//! Ids are prefixed strings: `ar-1` artist, `al-2` album, `tr-3` song, `pl-4` playlist
//! (a bare number is read as a song id). `coverArt` values are the scanner's cover ids.
//! Auth: see [`auth`].
pub mod auth;
mod library;
mod media;
#[cfg(test)]
mod tests;

use crate::error::AppError;
use crate::state::AppState;
use axum::body::Body;
use axum::extract::{Path, Request, State};
use axum::http::{header, Method};
use axum::response::{IntoResponse, Response};
use axum::routing::any;
use axum::Router;
use mesic_core::Id;
use serde_json::{json, Map, Value};

pub const API_VERSION: &str = "1.16.1";
const MAX_FORM_BYTES: usize = 1 << 20;

pub fn router() -> Router<AppState> {
    Router::new().route("/rest/{method}", any(handle))
}

/// App password routes (merged into the OpenAPI router by `api::router`).
pub fn api_routes() -> utoipa_axum::router::OpenApiRouter<AppState> {
    utoipa_axum::router::OpenApiRouter::new().routes(utoipa_axum::routes!(
        auth::set_password_route,
        auth::clear_password_route
    ))
}

// ---------- errors ----------

/// Subsonic error: `code` per the spec (0 generic, 10 missing param, 40 bad credentials, 50 forbidden, 70 not found).
#[derive(Debug)]
pub struct SubErr {
    pub code: u32,
    pub msg: String,
}

impl SubErr {
    pub fn new(code: u32, msg: impl Into<String>) -> Self {
        SubErr {
            code,
            msg: msg.into(),
        }
    }
    pub fn missing(p: &str) -> Self {
        Self::new(10, format!("Required parameter is missing: {p}"))
    }
    pub fn not_found() -> Self {
        Self::new(70, "The requested data was not found")
    }
    pub fn forbidden() -> Self {
        Self::new(50, "User is not authorized for the given operation")
    }
    pub fn bad_auth() -> Self {
        Self::new(40, "Wrong username or password")
    }
}

impl From<AppError> for SubErr {
    fn from(e: AppError) -> Self {
        match e {
            AppError::BadRequest(m) => SubErr::new(0, m),
            AppError::Unauthorized => SubErr::bad_auth(),
            AppError::Forbidden => SubErr::forbidden(),
            AppError::NotFound => SubErr::not_found(),
            AppError::TooManyRequests => SubErr::new(40, "Too many attempts, retry in a minute"),
            AppError::Busy(_) => SubErr::new(0, "Server busy, retry later"),
            AppError::Internal(e) => {
                tracing::error!("subsonic: {e:#}");
                SubErr::new(0, "Internal error")
            }
        }
    }
}
impl From<sqlx::Error> for SubErr {
    fn from(e: sqlx::Error) -> Self {
        AppError::from(e).into()
    }
}
impl From<anyhow::Error> for SubErr {
    fn from(e: anyhow::Error) -> Self {
        AppError::Internal(e).into()
    }
}

pub type SubResult<T> = Result<T, SubErr>;

// ---------- parameters ----------

/// Query + form parameters (repeated keys keep every value).
#[derive(Debug, Default)]
pub struct Params(Vec<(String, String)>);

impl Params {
    fn extend(&mut self, raw: &[u8]) {
        self.0.extend(form_urlencoded::parse(raw).into_owned());
    }
    pub fn get(&self, k: &str) -> Option<&str> {
        self.0.iter().find(|(n, _)| n == k).map(|(_, v)| v.as_str())
    }
    pub fn all(&self, k: &str) -> Vec<&str> {
        self.0
            .iter()
            .filter(|(n, _)| n == k)
            .map(|(_, v)| v.as_str())
            .collect()
    }
    pub fn req(&self, k: &str) -> SubResult<&str> {
        self.get(k)
            .filter(|v| !v.is_empty())
            .ok_or_else(|| SubErr::missing(k))
    }
    pub fn int(&self, k: &str) -> SubResult<Option<i64>> {
        match self.get(k).map(str::trim).filter(|v| !v.is_empty()) {
            None => Ok(None),
            Some(v) => v
                .parse()
                .map(Some)
                .map_err(|_| SubErr::new(0, format!("Invalid number for {k}"))),
        }
    }
    pub fn bool(&self, k: &str) -> Option<bool> {
        self.get(k).map(|v| v == "true" || v == "1")
    }
    /// `size`-style paging value clamped to `0..=max`.
    pub fn count(&self, k: &str, default: i64, max: i64) -> SubResult<i64> {
        Ok(self.int(k)?.unwrap_or(default).clamp(0, max))
    }
    pub fn offset(&self, k: &str) -> SubResult<i64> {
        Ok(self.int(k)?.unwrap_or(0).max(0))
    }
}

// ---------- ids ----------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Artist,
    Album,
    Track,
    Playlist,
}

impl Kind {
    fn prefix(self) -> &'static str {
        match self {
            Kind::Artist => "ar-",
            Kind::Album => "al-",
            Kind::Track => "tr-",
            Kind::Playlist => "pl-",
        }
    }
}

pub fn sid(kind: Kind, id: Id) -> String {
    format!("{}{id}", kind.prefix())
}

/// Parses `ar-1` / `al-1` / `tr-1` / `pl-1`; a bare number is a song.
pub fn parse_id(s: &str) -> Option<(Kind, Id)> {
    let s = s.trim();
    for k in [Kind::Artist, Kind::Album, Kind::Track, Kind::Playlist] {
        if let Some(n) = s.strip_prefix(k.prefix()) {
            return n.parse().ok().map(|n| (k, n));
        }
    }
    s.parse().ok().map(|n| (Kind::Track, n))
}

/// Required id parameter of the given kind (wrong kind or garbage → 70).
pub fn want_id(p: &Params, key: &str, kind: Kind) -> SubResult<Id> {
    let raw = p.req(key)?;
    want(raw, kind)
}

pub fn want(raw: &str, kind: Kind) -> SubResult<Id> {
    match parse_id(raw) {
        Some((k, id)) if k == kind => Ok(id),
        // Playlist ids are sometimes sent bare by clients.
        Some((Kind::Track, id)) if kind == Kind::Playlist && !raw.trim().starts_with("tr-") => {
            Ok(id)
        }
        _ => Err(SubErr::not_found()),
    }
}

/// Unix seconds → ISO 8601 UTC (`2024-01-02T03:04:05Z`).
pub fn iso(secs: i64) -> String {
    let days = secs.div_euclid(86_400);
    let rem = secs.rem_euclid(86_400);
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = yoe + era * 400 + i64::from(m <= 2);
    format!(
        "{y:04}-{m:02}-{d:02}T{:02}:{:02}:{:02}Z",
        rem / 3600,
        rem % 3600 / 60,
        rem % 60
    )
}

// ---------- response formats ----------

#[derive(Debug, Clone)]
enum Fmt {
    Xml,
    Json,
    Jsonp(String),
}

impl Fmt {
    fn of(p: &Params) -> Fmt {
        match p.get("f") {
            Some("json") => Fmt::Json,
            Some("jsonp") => match p.get("callback") {
                Some(c)
                    if !c.is_empty()
                        && c.len() < 100
                        && c.bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b"_.$".contains(&b)) =>
                {
                    Fmt::Jsonp(c.to_string())
                }
                _ => Fmt::Json,
            },
            _ => Fmt::Xml,
        }
    }

    fn ok(&self, payload: Value) -> Response {
        self.render("ok", payload)
    }

    fn err(&self, e: SubErr) -> Response {
        self.render(
            "failed",
            json!({ "error": { "code": e.code, "message": e.msg } }),
        )
    }

    fn render(&self, status: &str, payload: Value) -> Response {
        let mut root = Map::new();
        root.insert("status".into(), status.into());
        root.insert("version".into(), API_VERSION.into());
        root.insert("type".into(), "mesic".into());
        root.insert("serverVersion".into(), env!("CARGO_PKG_VERSION").into());
        root.insert("openSubsonic".into(), true.into());
        if let Value::Object(m) = payload {
            root.extend(m);
        }
        let mut root = Value::Object(root);
        strip_nulls(&mut root);
        match self {
            Fmt::Xml => {
                let mut s = String::from("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
                if let Value::Object(m) = &mut root {
                    // xmlns goes first as an attribute.
                    let mut with_ns = Map::new();
                    with_ns.insert("xmlns".into(), "http://subsonic.org/restapi".into());
                    with_ns.extend(std::mem::take(m));
                    *m = with_ns;
                }
                write_xml(&mut s, "subsonic-response", &root);
                (
                    [(header::CONTENT_TYPE, "application/xml; charset=utf-8")],
                    s,
                )
                    .into_response()
            }
            Fmt::Json => (
                [(header::CONTENT_TYPE, "application/json")],
                json!({ "subsonic-response": root }).to_string(),
            )
                .into_response(),
            Fmt::Jsonp(cb) => (
                [(header::CONTENT_TYPE, "application/javascript")],
                format!("{cb}({});", json!({ "subsonic-response": root })),
            )
                .into_response(),
        }
    }
}

fn strip_nulls(v: &mut Value) {
    match v {
        Value::Object(m) => {
            m.retain(|_, v| !v.is_null());
            m.values_mut().for_each(strip_nulls);
        }
        Value::Array(a) => a.iter_mut().for_each(strip_nulls),
        _ => {}
    }
}

fn is_scalar(v: &Value) -> bool {
    matches!(v, Value::Bool(_) | Value::Number(_) | Value::String(_))
}

fn scalar_text(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        other => other.to_string(),
    }
}

/// XML-escapes text and drops characters XML 1.0 forbids.
fn escape_into(out: &mut String, s: &str) {
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            '\t' | '\n' | '\r' => out.push(c),
            c if (c as u32) < 0x20 || c == '\u{FFFE}' || c == '\u{FFFF}' => {}
            c => out.push(c),
        }
    }
}

/// Subsonic XML convention: scalars become attributes, objects and arrays child elements
/// (arrays repeat the element), and a `value` key becomes the element's text.
fn write_xml(out: &mut String, name: &str, v: &Value) {
    match v {
        Value::Null => {}
        Value::Array(items) => items.iter().for_each(|i| write_xml(out, name, i)),
        Value::Object(m) => {
            out.push('<');
            out.push_str(name);
            for (k, v) in m {
                if k != "value" && is_scalar(v) {
                    out.push(' ');
                    out.push_str(k);
                    out.push_str("=\"");
                    escape_into(out, &scalar_text(v));
                    out.push('"');
                }
            }
            let mut children = m
                .iter()
                .filter(|(k, v)| !v.is_null() && (k.as_str() == "value" || !is_scalar(v)))
                .peekable();
            if children.peek().is_none() {
                out.push_str("/>");
                return;
            }
            out.push('>');
            for (k, v) in children {
                if k == "value" {
                    escape_into(out, &scalar_text(v));
                } else {
                    write_xml(out, k, v);
                }
            }
            out.push_str("</");
            out.push_str(name);
            out.push('>');
        }
        scalar => {
            out.push('<');
            out.push_str(name);
            out.push('>');
            escape_into(out, &scalar_text(scalar));
            out.push_str("</");
            out.push_str(name);
            out.push('>');
        }
    }
}

// ---------- dispatch ----------

/// Authenticated request context.
pub struct Ctx {
    pub st: AppState,
    pub user: auth::SubUser,
}

fn extensions() -> Value {
    json!({ "openSubsonicExtensions": [
        { "name": "formPost", "versions": [1] },
        { "name": "songLyrics", "versions": [1] },
        { "name": "apiKeyAuthentication", "versions": [1] },
    ]})
}

async fn handle(State(st): State<AppState>, Path(method): Path<String>, req: Request) -> Response {
    let (parts, body) = req.into_parts();
    let mut p = Params::default();
    if let Some(q) = parts.uri.query() {
        p.extend(q.as_bytes());
    }
    let is_form = parts
        .headers
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|v| v.starts_with("application/x-www-form-urlencoded"));
    if parts.method == Method::POST && is_form {
        match axum::body::to_bytes(body, MAX_FORM_BYTES).await {
            Ok(b) => p.extend(&b),
            Err(_) => return Fmt::of(&p).err(SubErr::new(0, "Request body too large")),
        }
    }
    let fmt = Fmt::of(&p);
    let name = method.strip_suffix(".view").unwrap_or(&method);
    if name == "getOpenSubsonicExtensions" {
        return fmt.ok(extensions());
    }
    let ip = crate::auth::client_ip(&parts.extensions);
    let user = match auth::authenticate(&st, &p, &ip).await {
        Ok(u) => u,
        Err(e) => return fmt.err(e),
    };
    let c = Ctx { st, user };

    // Binary endpoints: errors still use the Subsonic envelope.
    let media = match name {
        "stream" => Some(media::stream(&c, &p, &parts, false).await),
        "download" => Some(media::stream(&c, &p, &parts, true).await),
        "getCoverArt" => Some(media::cover_art(&c, &p).await),
        _ => None,
    };
    if let Some(r) = media {
        return r.unwrap_or_else(|e| fmt.err(e));
    }

    let res = match name {
        "ping" => Ok(json!({})),
        "getLicense" => Ok(json!({ "license": { "valid": true } })),
        "getMusicFolders" => {
            Ok(json!({ "musicFolders": { "musicFolder": [{ "id": 1, "name": "Music" }] } }))
        }
        "getIndexes" => library::get_indexes(&c).await,
        "getArtists" => library::get_artists(&c).await,
        "getArtist" => library::get_artist(&c, &p).await,
        "getAlbum" => library::get_album(&c, &p).await,
        "getSong" => library::get_song(&c, &p).await,
        "getMusicDirectory" => library::get_music_directory(&c, &p).await,
        "getAlbumList2" => library::get_album_list(&c, &p, true).await,
        "getAlbumList" => library::get_album_list(&c, &p, false).await,
        "getGenres" => library::get_genres(&c).await,
        "getRandomSongs" => library::get_random_songs(&c, &p).await,
        "getSongsByGenre" => library::get_songs_by_genre(&c, &p).await,
        "getTopSongs" => library::get_top_songs(&c, &p).await,
        "search3" => library::search3(&c, &p).await,
        "getPlaylists" => library::get_playlists(&c).await,
        "getPlaylist" => library::get_playlist(&c, &p).await,
        "createPlaylist" => library::create_playlist(&c, &p).await,
        "updatePlaylist" => library::update_playlist(&c, &p).await,
        "deletePlaylist" => library::delete_playlist(&c, &p).await,
        "star" => library::star(&c, &p, true).await,
        "unstar" => library::star(&c, &p, false).await,
        "getStarred2" => library::get_starred(&c, true).await,
        "getStarred" => library::get_starred(&c, false).await,
        "scrobble" => library::scrobble(&c, &p).await,
        "getUser" => library::get_user(&c, &p).await,
        "getScanStatus" => library::scan_status(&c, false).await,
        "startScan" => library::scan_status(&c, true).await,
        "getLyricsBySongId" => media::lyrics_by_song_id(&c, &p).await,
        "getLyrics" => media::lyrics(&c, &p).await,
        "getOpenSubsonicExtensions" => Ok(extensions()),
        // Supported as empty answers so clients' pages load.
        "getNowPlaying" => Ok(json!({ "nowPlaying": {} })),
        "getArtistInfo" => Ok(json!({ "artistInfo": {} })),
        "getArtistInfo2" => Ok(json!({ "artistInfo2": {} })),
        "getAlbumInfo" | "getAlbumInfo2" => Ok(json!({ "albumInfo": {} })),
        "getSimilarSongs" => Ok(json!({ "similarSongs": {} })),
        "getSimilarSongs2" => Ok(json!({ "similarSongs2": {} })),
        "getInternetRadioStations" => Ok(json!({ "internetRadioStations": {} })),
        "getPodcasts" => Ok(json!({ "podcasts": {} })),
        "getNewestPodcasts" => Ok(json!({ "newestPodcasts": {} })),
        "getBookmarks" => Ok(json!({ "bookmarks": {} })),
        "getShares" => Ok(json!({ "shares": {} })),
        "getPlayQueue" => Ok(json!({})),
        _ => Err(SubErr::new(
            0,
            format!("Unknown or unsupported method: {name}"),
        )),
    };
    match res {
        Ok(v) => fmt.ok(v),
        Err(e) => fmt.err(e),
    }
}

/// Builds a GET/HEAD request with the original headers (Range etc.) for file serving.
pub(crate) fn file_request(parts: &axum::http::request::Parts) -> Request {
    let mut r = Request::new(Body::empty());
    *r.method_mut() = if parts.method == Method::HEAD {
        Method::HEAD
    } else {
        Method::GET
    };
    *r.uri_mut() = parts.uri.clone();
    *r.headers_mut() = parts.headers.clone();
    r
}

#[cfg(test)]
mod unit {
    use super::*;

    #[test]
    fn iso_dates() {
        assert_eq!(iso(0), "1970-01-01T00:00:00Z");
        assert_eq!(iso(951_782_400), "2000-02-29T00:00:00Z");
        assert_eq!(iso(1_700_000_000), "2023-11-14T22:13:20Z");
    }

    #[test]
    fn ids() {
        assert_eq!(parse_id("al-12"), Some((Kind::Album, 12)));
        assert_eq!(parse_id("7"), Some((Kind::Track, 7)));
        assert_eq!(parse_id("xx-1"), None);
        assert_eq!(sid(Kind::Playlist, 3), "pl-3");
    }

    #[test]
    fn xml_shape() {
        let mut s = String::new();
        write_xml(
            &mut s,
            "r",
            &json!({ "a": 1, "t": "x&\"<", "song": [{ "id": "1" }, { "id": "2" }], "lyrics": { "value": "hi" }, "n": null }),
        );
        assert_eq!(
            s,
            "<r a=\"1\" t=\"x&amp;&quot;&lt;\"><lyrics>hi</lyrics><song id=\"1\"/><song id=\"2\"/></r>"
        );
    }
}
