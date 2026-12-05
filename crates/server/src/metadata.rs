//! Online metadata lookup: MusicBrainz WS/2 (recording/release search, release lookups), the
//! Cover Art Archive, and the iTunes Search and Deezer APIs as fallback sources (official
//! store artwork, no API key), plus a file name parser that builds queries for untagged files.
//!
//! Each service has its own limiter (MusicBrainz: 1 request per second, as it asks; iTunes and
//! Deezer are kept gentle too) and all share a short in-memory response cache.
//! `MUSICBRAINZ_URL` / `COVERART_URL` / `ITUNES_URL` / `DEEZER_URL` override the services.
use serde_json::Value;
use std::collections::HashMap;
use std::sync::Mutex;
use std::time::Duration;
use tokio::time::Instant;

/// User-Agent MusicBrainz requires (application/version and the project URL); sent to every
/// service. No user data.
pub const USER_AGENT: &str = concat!(
    "Mesic/",
    env!("CARGO_PKG_VERSION"),
    " ( https://github.com/aka-nahal/mesic )"
);
/// Candidates shown for one lookup (all sources together).
pub const MAX_CANDIDATES: usize = 8;
/// Largest cover image accepted.
const MAX_IMAGE: usize = 8 * 1024 * 1024;
const CACHE_TTL: Duration = Duration::from_secs(600);
const CACHE_MAX: usize = 300;
const MIN_INTERVAL: Duration = Duration::from_secs(1);
/// iTunes asks for "approximately 20 calls per minute".
const ITUNES_INTERVAL: Duration = Duration::from_secs(3);
/// Deezer allows 50 calls per 5 seconds; we stay far below.
const DEEZER_INTERVAL: Duration = Duration::from_millis(500);
/// Rank from which a match counts as good (bulk lookups preselect it).
pub const GOOD_RANK: f64 = 80.0;

#[derive(Debug, Clone)]
pub struct MetaConfig {
    pub musicbrainz_url: String,
    pub coverart_url: String,
    pub itunes_url: String,
    pub deezer_url: String,
}

impl MetaConfig {
    pub fn from_env() -> Self {
        let env = |k: &str, d: &str| {
            std::env::var(k)
                .ok()
                .filter(|v| !v.trim().is_empty())
                .unwrap_or_else(|| d.into())
                .trim_end_matches('/')
                .to_string()
        };
        MetaConfig {
            musicbrainz_url: env("MUSICBRAINZ_URL", "https://musicbrainz.org"),
            coverart_url: env("COVERART_URL", "https://coverartarchive.org"),
            itunes_url: env("ITUNES_URL", "https://itunes.apple.com"),
            deezer_url: env("DEEZER_URL", "https://api.deezer.com"),
        }
    }
}

/// Where a candidate comes from.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Source {
    #[default]
    MusicBrainz,
    ITunes,
    Deezer,
}

impl Source {
    pub fn label(self) -> &'static str {
        match self {
            Source::MusicBrainz => "MusicBrainz",
            Source::ITunes => "iTunes",
            Source::Deezer => "Deezer",
        }
    }

    fn interval(self) -> Duration {
        match self {
            Source::MusicBrainz => MIN_INTERVAL,
            Source::ITunes => ITUNES_INTERVAL,
            Source::Deezer => DEEZER_INTERVAL,
        }
    }
}

/// Metadata client state, held in `AppState`.
pub struct Client {
    cfg: Mutex<MetaConfig>,
    /// Time of the last request per service; held across the wait so callers queue up.
    last: [tokio::sync::Mutex<Option<Instant>>; 3],
    cache: Mutex<HashMap<String, (std::time::Instant, Value)>>,
    /// Cover key -> image URL, remembered from iTunes/Deezer results (saves a lookup).
    art: Mutex<HashMap<String, String>>,
}

impl Default for Client {
    fn default() -> Self {
        Client {
            cfg: Mutex::new(MetaConfig::from_env()),
            last: Default::default(),
            cache: Mutex::default(),
            art: Mutex::default(),
        }
    }
}

/// What we know about a file, used to search.
#[derive(Debug, Default, Clone, PartialEq)]
pub struct Query {
    pub title: String,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub duration_ms: Option<i64>,
}

/// One proposed set of tags (a recording on one release, or a store track).
#[derive(Debug, Default, Clone, PartialEq)]
pub struct Candidate {
    pub source: Source,
    /// MusicBrainz recording id, or `itunes-<track id>` / `deezer-<track id>`.
    pub recording_id: String,
    /// MusicBrainz release id (MusicBrainz candidates only).
    pub release_id: Option<String>,
    pub title: String,
    pub artist: String,
    pub album: Option<String>,
    pub album_artist: Option<String>,
    pub year: Option<u32>,
    pub track_no: Option<u32>,
    pub disc_no: Option<u32>,
    pub genre: Option<String>,
    pub length_ms: Option<i64>,
    /// Store artwork URL (iTunes/Deezer).
    pub art_url: Option<String>,
    /// MusicBrainz search score (0-100); 0 for other sources.
    pub score: i64,
    /// Our ranking (0-100ish: title, artist, duration and release kind).
    pub rank: f64,
}

impl Candidate {
    /// Key of this candidate's own cover (see [`is_cover_key`]).
    pub fn cover_key(&self) -> Option<String> {
        match self.source {
            Source::MusicBrainz => self.release_id.clone(),
            _ => Some(self.recording_id.clone()),
        }
    }
}

/// A release search hit.
#[derive(Debug, Default, Clone, PartialEq)]
pub struct ReleaseHit {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub year: Option<u32>,
    pub track_count: i64,
    pub country: String,
    pub score: i64,
}

#[derive(Debug, Default, Clone, PartialEq)]
pub struct RelTrack {
    pub disc: u32,
    pub no: u32,
    pub title: String,
    pub artist: String,
    pub length_ms: Option<i64>,
    pub recording_id: String,
    pub genre: Option<String>,
}

/// A release with its full track list (from a lookup).
#[derive(Debug, Default, Clone, PartialEq)]
pub struct Release {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub year: Option<u32>,
    pub genre: Option<String>,
    pub tracks: Vec<RelTrack>,
}

/// Id of an iTunes/Deezer track or album, parsed from `itunes-N`, `deezer-N`, `deezer-album-N`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StoreId {
    /// iTunes track or collection (one lookup endpoint serves both).
    ITunes(u64),
    Deezer(u64),
    DeezerAlbum(u64),
}

impl StoreId {
    pub fn parse(s: &str) -> Option<StoreId> {
        let num = |n: &str| {
            (!n.is_empty() && n.len() <= 20 && n.bytes().all(|b| b.is_ascii_digit()))
                .then(|| n.parse().ok())
                .flatten()
        };
        if let Some(n) = s.strip_prefix("itunes-") {
            num(n).map(StoreId::ITunes)
        } else if let Some(n) = s.strip_prefix("deezer-album-") {
            num(n).map(StoreId::DeezerAlbum)
        } else {
            num(s.strip_prefix("deezer-")?).map(StoreId::Deezer)
        }
    }
}

/// Cover keys: a MusicBrainz release id or a [`StoreId`]. Safe as a file name.
pub fn is_cover_key(s: &str) -> bool {
    is_mbid(s) || StoreId::parse(s).is_some()
}

impl Client {
    /// Replaces the service URLs (tests).
    pub fn set_config(&self, c: MetaConfig) {
        *self.cfg.lock().unwrap() = c;
        self.cache.lock().unwrap().clear();
        self.art.lock().unwrap().clear();
    }

    pub fn config(&self) -> MetaConfig {
        self.cfg.lock().unwrap().clone()
    }

    /// Waits until at least one second has passed since the previous MusicBrainz request.
    /// Every caller goes through the same lock, so the limit is global.
    pub async fn throttle(&self) {
        self.throttle_for(Source::MusicBrainz).await
    }

    async fn throttle_for(&self, src: Source) {
        let mut last = self.last[src as usize].lock().await;
        if let Some(t) = *last {
            tokio::time::sleep_until(t + src.interval()).await;
        }
        *last = Some(Instant::now());
    }

    async fn get_json(
        &self,
        http: &reqwest::Client,
        src: Source,
        url: String,
    ) -> anyhow::Result<Value> {
        if let Some((t, v)) = self.cache.lock().unwrap().get(&url) {
            if t.elapsed() < CACHE_TTL {
                return Ok(v.clone());
            }
        }
        // Busy services (503, 429) get two more tries, with a growing pause.
        let mut attempt = 0;
        let res = loop {
            self.throttle_for(src).await;
            let res = http
                .get(&url)
                .header(reqwest::header::USER_AGENT, USER_AGENT)
                .header(reqwest::header::ACCEPT, "application/json")
                .timeout(Duration::from_secs(15))
                .send()
                .await?;
            match res.status().as_u16() {
                429 | 503 if attempt < 2 => {
                    attempt += 1;
                    tokio::time::sleep(Duration::from_millis(1500 * attempt)).await;
                }
                429 | 503 => anyhow::bail!("{} is busy; try again in a moment", src.label()),
                404 => anyhow::bail!("not found on {}", src.label()),
                _ => break res,
            }
        };
        let v: Value = res.error_for_status()?.json().await?;
        // Deezer reports errors (quota, bad id) in a 200 body.
        if let Some(e) = v["error"].as_object() {
            anyhow::bail!(
                "{}: {}",
                src.label(),
                e.get("message").and_then(|m| m.as_str()).unwrap_or("error")
            );
        }
        let mut c = self.cache.lock().unwrap();
        if c.len() >= CACHE_MAX {
            c.retain(|_, (t, _)| t.elapsed() < CACHE_TTL);
            if c.len() >= CACHE_MAX {
                c.clear();
            }
        }
        c.insert(url, (std::time::Instant::now(), v.clone()));
        Ok(v)
    }

    async fn mb_get(&self, http: &reqwest::Client, path: &str) -> anyhow::Result<Value> {
        let url = format!("{}{path}", self.config().musicbrainz_url);
        self.get_json(http, Source::MusicBrainz, url).await
    }

    fn remember_art(&self, cands: &[Candidate]) {
        let mut art = self.art.lock().unwrap();
        if art.len() > 2000 {
            art.clear();
        }
        for c in cands {
            if let (Some(k), Some(u)) = (c.cover_key(), &c.art_url) {
                art.insert(k, u.clone());
            }
        }
    }

    /// Recording search, ranked best first (at most [`MAX_CANDIDATES`]). The query is cleaned
    /// first ("(feat. X)", "- Remastered 2011", "(Official Video)"...). When title and artist
    /// together find nothing, the artist only boosts a second search.
    pub async fn search_recordings(
        &self,
        http: &reqwest::Client,
        q: &Query,
    ) -> anyhow::Result<Vec<Candidate>> {
        let cq = q.cleaned();
        let path =
            |lucene: &str| format!("/ws/2/recording?query={}&fmt=json&limit=100", enc(lucene));
        let mut v = self.mb_get(http, &path(&cq.lucene())).await?;
        if v["recordings"].as_array().is_none_or(|a| a.is_empty()) && cq.artist.is_some() {
            v = self.mb_get(http, &path(&cq.lucene_loose())).await?;
        }
        Ok(parse_recordings(&v, q))
    }

    /// iTunes song search, ranked.
    pub async fn search_itunes(
        &self,
        http: &reqwest::Client,
        q: &Query,
    ) -> anyhow::Result<Vec<Candidate>> {
        let url = format!(
            "{}/search?term={}&media=music&entity=song&limit=15",
            self.config().itunes_url,
            enc(&q.cleaned().terms())
        );
        let c = parse_itunes(&self.get_json(http, Source::ITunes, url).await?, q);
        self.remember_art(&c);
        Ok(c)
    }

    /// Deezer track search, ranked. (Its `artist:"x" track:"y"` syntax misses well-known
    /// songs, so this is a plain search ranked here.)
    pub async fn search_deezer(
        &self,
        http: &reqwest::Client,
        q: &Query,
    ) -> anyhow::Result<Vec<Candidate>> {
        let url = format!(
            "{}/search?q={}&limit=15",
            self.config().deezer_url,
            enc(&q.cleaned().terms())
        );
        let c = parse_deezer_search(&self.get_json(http, Source::Deezer, url).await?, q);
        self.remember_art(&c);
        Ok(c)
    }

    /// iTunes and Deezer searches (concurrently, each behind its own limiter).
    pub async fn search_stores(
        &self,
        http: &reqwest::Client,
        q: &Query,
    ) -> (Vec<Candidate>, Vec<String>) {
        let (it, dz) = tokio::join!(self.search_itunes(http, q), self.search_deezer(http, q));
        let mut out = Vec::new();
        let mut errors = Vec::new();
        for (src, r) in [(Source::ITunes, it), (Source::Deezer, dz)] {
            match r {
                Ok(c) => out.extend(c),
                Err(e) => {
                    tracing::warn!("{} search: {e:#}", src.label());
                    errors.push(format!("{} lookup failed: {e}", src.label()));
                }
            }
        }
        (out, errors)
    }

    /// All sources: MusicBrainz, iTunes and Deezer, merged into one ranked list. Errors of
    /// single sources are returned next to the candidates of the others.
    pub async fn search_all(
        &self,
        http: &reqwest::Client,
        q: &Query,
    ) -> (Vec<Candidate>, Vec<String>) {
        let (mb, (stores, mut errors)) =
            tokio::join!(self.search_recordings(http, q), self.search_stores(http, q));
        let mut all = match mb {
            Ok(c) => c,
            Err(e) => {
                tracing::warn!("musicbrainz search: {e:#}");
                errors.insert(0, format!("MusicBrainz lookup failed: {e}"));
                Vec::new()
            }
        };
        all.extend(stores);
        (merge(all), errors)
    }

    /// One iTunes/Deezer track by its candidate id (`itunes-N` / `deezer-N`), with exact data.
    pub async fn store_track(
        &self,
        http: &reqwest::Client,
        id: &str,
    ) -> anyhow::Result<Option<Candidate>> {
        let cfg = self.config();
        let c = match StoreId::parse(id) {
            Some(StoreId::ITunes(n)) => {
                let url = format!("{}/lookup?id={n}&entity=song", cfg.itunes_url);
                let v = self.get_json(http, Source::ITunes, url).await?;
                parse_itunes(&v, &Query::default())
                    .into_iter()
                    .find(|c| c.recording_id == id)
            }
            Some(StoreId::Deezer(n)) => {
                let url = format!("{}/track/{n}", cfg.deezer_url);
                parse_deezer_track(&self.get_json(http, Source::Deezer, url).await?)
            }
            _ => anyhow::bail!("invalid track id"),
        };
        if let Some(c) = &c {
            self.remember_art(std::slice::from_ref(c));
        }
        Ok(c)
    }

    /// Cover key of the same album (or, without one, the same song) on iTunes or Deezer: the
    /// fallback when a candidate's own source has no cover.
    pub async fn store_cover(
        &self,
        http: &reqwest::Client,
        c: &Candidate,
        src: Source,
    ) -> anyhow::Result<Option<String>> {
        let cfg = self.config();
        let artist = main_artist(c.album_artist.as_deref().unwrap_or(&c.artist));
        let Some(album) = c.album.as_deref().filter(|a| !a.trim().is_empty()) else {
            let q = Query {
                title: c.title.clone(),
                artist: Some(c.artist.clone()),
                album: None,
                duration_ms: c.length_ms,
            };
            let found = match src {
                Source::ITunes => self.search_itunes(http, &q).await?,
                Source::Deezer => self.search_deezer(http, &q).await?,
                Source::MusicBrainz => return Ok(None),
            };
            return Ok(found
                .into_iter()
                .find(|f| f.rank >= GOOD_RANK - 10.0)
                .and_then(|f| f.cover_key()));
        };
        let term = enc(&format!("{artist} {}", clean_title(album)));
        let found = match src {
            Source::ITunes => {
                let url = format!(
                    "{}/search?term={term}&media=music&entity=album&limit=10",
                    cfg.itunes_url
                );
                parse_itunes_albums(&self.get_json(http, src, url).await?, album, &artist)
            }
            Source::Deezer => {
                let url = format!("{}/search/album?q={term}&limit=10", cfg.deezer_url);
                parse_deezer_albums(&self.get_json(http, src, url).await?, album, &artist)
            }
            Source::MusicBrainz => None,
        };
        Ok(found.map(|(key, url)| {
            self.art.lock().unwrap().insert(key.clone(), url);
            key
        }))
    }

    /// Release search by album title (and artist), ranked by score and track count.
    pub async fn search_releases(
        &self,
        http: &reqwest::Client,
        album: &str,
        artist: Option<&str>,
        tracks: usize,
    ) -> anyhow::Result<Vec<ReleaseHit>> {
        let mut q = format!("release:{}", phrase(album));
        if let Some(a) = artist {
            q.push_str(&format!(" AND artist:{}", phrase(a)));
        }
        let path = format!("/ws/2/release?query={}&fmt=json&limit=15", enc(&q));
        Ok(parse_release_search(
            &self.mb_get(http, &path).await?,
            tracks,
        ))
    }

    /// Release lookup with its tracks, artist credits and genres.
    pub async fn release(&self, http: &reqwest::Client, mbid: &str) -> anyhow::Result<Release> {
        anyhow::ensure!(is_mbid(mbid), "invalid MusicBrainz id");
        let path = format!(
            "/ws/2/release/{mbid}?inc=artist-credits+recordings+genres+release-groups&fmt=json"
        );
        parse_release(&self.mb_get(http, &path).await?)
            .ok_or_else(|| anyhow::anyhow!("unexpected MusicBrainz response"))
    }

    /// Image URL of an iTunes/Deezer cover key (remembered from a search, else looked up).
    async fn art_url(&self, http: &reqwest::Client, key: &str) -> anyhow::Result<Option<String>> {
        if let Some(u) = self.art.lock().unwrap().get(key) {
            return Ok(Some(u.clone()));
        }
        let cfg = self.config();
        let url = match StoreId::parse(key) {
            Some(StoreId::ITunes(n)) => {
                let url = format!("{}/lookup?id={n}", cfg.itunes_url);
                let v = self.get_json(http, Source::ITunes, url).await?;
                v["results"][0]["artworkUrl100"].as_str().map(itunes_art)
            }
            Some(StoreId::Deezer(n)) => {
                let url = format!("{}/track/{n}", cfg.deezer_url);
                let v = self.get_json(http, Source::Deezer, url).await?;
                deezer_art(&v["album"])
            }
            Some(StoreId::DeezerAlbum(n)) => {
                let url = format!("{}/album/{n}", cfg.deezer_url);
                deezer_art(&self.get_json(http, Source::Deezer, url).await?)
            }
            None => anyhow::bail!("invalid cover id"),
        };
        if let Some(u) = &url {
            self.art.lock().unwrap().insert(key.to_string(), u.clone());
        }
        Ok(url)
    }

    /// Front cover for a cover key: a release's (500 px) from the Cover Art Archive, or the
    /// store artwork (iTunes 1200 px, Deezer 1000 px); `None` when there is none. Redirects
    /// (to the image host) are followed here, on the server.
    pub async fn front_cover(
        &self,
        http: &reqwest::Client,
        key: &str,
    ) -> anyhow::Result<Option<Vec<u8>>> {
        anyhow::ensure!(is_cover_key(key), "invalid cover id");
        let url = if is_mbid(key) {
            format!("{}/release/{key}/front-500", self.config().coverart_url)
        } else {
            match self.art_url(http, key).await? {
                Some(u) if u.starts_with("http://") || u.starts_with("https://") => u,
                _ => return Ok(None),
            }
        };
        let mut res = http
            .get(&url)
            .header(reqwest::header::USER_AGENT, USER_AGENT)
            .timeout(Duration::from_secs(20))
            .send()
            .await?;
        if res.status() == reqwest::StatusCode::NOT_FOUND {
            return Ok(None);
        }
        res = res.error_for_status()?;
        if res.content_length().is_some_and(|n| n as usize > MAX_IMAGE) {
            anyhow::bail!("cover image too large");
        }
        let mut buf = Vec::new();
        while let Some(chunk) = res.chunk().await? {
            buf.extend_from_slice(&chunk);
            anyhow::ensure!(buf.len() <= MAX_IMAGE, "cover image too large");
        }
        anyhow::ensure!(image::guess_format(&buf).is_ok(), "cover is not an image");
        Ok(Some(buf))
    }
}

/// MusicBrainz ids are UUIDs.
pub fn is_mbid(s: &str) -> bool {
    s.len() == 36
        && s.char_indices().all(|(i, c)| match i {
            8 | 13 | 18 | 23 => c == '-',
            _ => c.is_ascii_hexdigit(),
        })
}

fn enc(s: &str) -> String {
    form_urlencoded::byte_serialize(s.as_bytes()).collect()
}

/// Quoted Lucene phrase.
fn phrase(s: &str) -> String {
    let mut out = String::from('"');
    for c in s.chars() {
        if matches!(c, '"' | '\\') {
            out.push('\\');
        }
        out.push(c);
    }
    out.push('"');
    out
}

impl Query {
    /// Lucene query: title and artist must match; the album only boosts.
    pub fn lucene(&self) -> String {
        let mut q = format!("recording:{}", phrase(&self.title));
        if let Some(a) = &self.artist {
            q.push_str(&format!(" AND artist:{}", phrase(a)));
        }
        if let Some(al) = &self.album {
            q.push_str(&format!(" release:{}", phrase(al)));
        }
        q
    }

    /// Lucene query where only the title must match (artist and album boost).
    pub fn lucene_loose(&self) -> String {
        let mut q = format!("recording:{}", phrase(&self.title));
        for (field, v) in [("artist", &self.artist), ("release", &self.album)] {
            if let Some(v) = v {
                q.push_str(&format!(" {field}:{}", phrase(v)));
            }
        }
        q
    }

    /// Plain search terms ("artist title") for the store searches.
    pub fn terms(&self) -> String {
        match &self.artist {
            Some(a) => format!("{a} {}", self.title),
            None => self.title.clone(),
        }
    }

    /// The query without decorations: "(feat. X)", "- Remastered 2011", "(Official Video)" and
    /// track numbers leave the title, "feat. X" / " - Topic" / "VEVO" the artist, and a title
    /// like "Artist - Title" (common in downloaded videos) is split.
    pub fn cleaned(&self) -> Query {
        let mut artist = self
            .artist
            .as_deref()
            .map(main_artist)
            .filter(|a| !a.is_empty());
        let mut title = clean_title(&self.title);
        if let Some((l, r)) = title.split_once(" - ") {
            let (lc, rc) = (compact(l), clean_title(r));
            let same = |a: &String| {
                let a = compact(a);
                !a.is_empty() && !lc.is_empty() && (lc.contains(&a) || a.contains(&lc))
            };
            if !rc.is_empty() && artist.as_ref().is_none_or(same) {
                artist = Some(main_artist(l)).filter(|a| !a.is_empty());
                title = rc;
            }
        }
        Query {
            title,
            artist,
            album: self
                .album
                .as_deref()
                .map(clean_title)
                .filter(|a| !a.is_empty()),
            duration_ms: self.duration_ms,
        }
    }
}

/// Words in brackets that mark decorations, not part of the song's name.
const DECOR: [&str; 24] = [
    "feat",
    "ft",
    "featuring",
    "remaster",
    "remastered",
    "live",
    "official",
    "video",
    "audio",
    "lyric",
    "lyrics",
    "visualizer",
    "visualiser",
    "hd",
    "hq",
    "4k",
    "mv",
    "explicit",
    "clean",
    "mono",
    "stereo",
    "prod",
    "bonus",
    "remasterizado",
];
/// Words that mark a version after " - " ("Song - 2011 Remaster", "Song - Live at X").
const DASH_DECOR: [&str; 8] = [
    "remaster",
    "remastered",
    "live",
    "mono",
    "stereo",
    "version",
    "edit",
    "remix",
];

fn has_word(s: &str, words: &[&str]) -> bool {
    norm(s).split(' ').any(|w| words.contains(&w))
}

/// Byte index of the first " feat. " / " ft. " / " featuring " (ASCII case-insensitive).
fn feat_at(s: &str) -> Option<usize> {
    let l = s.to_ascii_lowercase();
    [" feat. ", " feat ", " ft. ", " ft ", " featuring "]
        .iter()
        .filter_map(|p| l.find(p))
        .min()
}

/// Lowercase alphanumerics only ("AC/DC" -> "acdc").
fn compact(s: &str) -> String {
    norm(s).replace(' ', "")
}

/// A title without decorations: bracketed groups with [`DECOR`] words ("(feat. X)",
/// "[Official Video]", "(Remastered 2011)"), " - <version>" suffixes, "feat. X", and a leading
/// "NN - " / "NN. " track number. Returns the input when nothing would be left.
pub fn clean_title(s: &str) -> String {
    let mut out = String::new();
    let mut rest = s;
    while let Some(i) = rest.find(['(', '[']) {
        let close = if rest[i..].starts_with('(') { ')' } else { ']' };
        let Some(j) = rest[i..].find(close).map(|j| i + j) else {
            break;
        };
        out.push_str(&rest[..i]);
        if !has_word(&rest[i + 1..j], &DECOR) {
            out.push_str(&rest[i..=j]);
        }
        out.push(' ');
        rest = &rest[j + 1..];
    }
    out.push_str(rest);
    let mut t = out.split_whitespace().collect::<Vec<_>>().join(" ");
    while let Some((a, b)) = t.rsplit_once(" - ") {
        if a.trim().is_empty() || !has_word(b, &DASH_DECOR) {
            break;
        }
        t = a.trim().to_string();
    }
    if let Some(i) = feat_at(&t).filter(|i| *i > 0) {
        t.truncate(i);
    }
    let digits = t.bytes().take_while(|b| b.is_ascii_digit()).count();
    if (1..=3).contains(&digits) {
        for sep in [" - ", ". ", " – "] {
            if let Some(r) = t[digits..]
                .strip_prefix(sep)
                .filter(|r| !r.trim().is_empty())
            {
                t = r.trim().to_string();
                break;
            }
        }
    }
    let t = t
        .trim()
        .trim_end_matches([' ', '-', '–'])
        .trim()
        .to_string();
    if t.is_empty() {
        s.trim().to_string()
    } else {
        t
    }
}

/// The main artist of a credit: without "feat. X", a YouTube " - Topic" suffix or "VEVO".
pub fn main_artist(s: &str) -> String {
    let mut a = s.trim();
    if let Some(i) = feat_at(a).filter(|i| *i > 0) {
        a = &a[..i];
    }
    a = a.strip_suffix(" - Topic").unwrap_or(a);
    if a.len() > 4
        && a.is_char_boundary(a.len() - 4)
        && a[a.len() - 4..].eq_ignore_ascii_case("vevo")
    {
        a = &a[..a.len() - 4];
    }
    a.trim().to_string()
}

/// "Daft Punk feat. X" from an artist-credit array.
fn credit(v: &Value) -> String {
    v.as_array()
        .map(|a| {
            a.iter()
                .map(|c| {
                    format!(
                        "{}{}",
                        c["name"]
                            .as_str()
                            .or(c["artist"]["name"].as_str())
                            .unwrap_or(""),
                        c["joinphrase"].as_str().unwrap_or("")
                    )
                })
                .collect::<String>()
        })
        .unwrap_or_default()
        .trim()
        .to_string()
}

fn year_of(v: &Value) -> Option<u32> {
    v.as_str()
        .and_then(|d| d.get(..4))
        .and_then(|y| y.parse().ok())
        .filter(|y| *y > 0)
}

/// Most voted genre (or tag) of an entity, title-cased.
fn top_genre(v: &Value) -> Option<String> {
    let best = ["genres", "tags"].iter().find_map(|k| {
        v[*k]
            .as_array()
            .and_then(|a| a.iter().max_by_key(|g| g["count"].as_i64().unwrap_or(0)))
            .and_then(|g| g["name"].as_str())
    })?;
    let titled = best
        .split(' ')
        .map(|w| {
            let mut c = w.chars();
            c.next()
                .map(|f| f.to_uppercase().collect::<String>() + c.as_str())
                .unwrap_or_default()
        })
        .collect::<Vec<_>>()
        .join(" ");
    (!titled.is_empty()).then_some(titled)
}

/// Lowercase alphanumeric words (for comparisons).
pub fn norm(s: &str) -> String {
    s.chars()
        .map(|c| {
            if c.is_alphanumeric() {
                c.to_lowercase().next().unwrap_or(c)
            } else {
                ' '
            }
        })
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

/// Dice coefficient of character bigrams of the normalized strings (0..1).
pub fn similarity(a: &str, b: &str) -> f64 {
    let (a, b) = (norm(a), norm(b));
    if a == b {
        return 1.0;
    }
    let grams = |s: &str| {
        let c: Vec<char> = s.chars().collect();
        c.windows(2).map(|w| (w[0], w[1])).collect::<Vec<_>>()
    };
    let (ga, mut gb) = (grams(&a), grams(&b));
    if ga.is_empty() || gb.is_empty() {
        return 0.0;
    }
    let total = ga.len() + gb.len();
    let mut hits = 0;
    for g in ga {
        if let Some(i) = gb.iter().position(|x| *x == g) {
            gb.swap_remove(i);
            hits += 1;
        }
    }
    2.0 * hits as f64 / total as f64
}

/// Picks the release a recording should be tagged with: the one named like the current album,
/// else an official album release, earliest first.
fn pick_release<'a>(releases: &'a [Value], album: Option<&str>) -> Option<&'a Value> {
    let want = album.map(norm);
    releases.iter().max_by_key(|r| {
        let mut s = 0i64;
        if want
            .as_deref()
            .is_some_and(|w| norm(r["title"].as_str().unwrap_or("")) == w)
        {
            s += 100;
        }
        match r["status"].as_str() {
            Some("Official") => s += 20,
            Some("Bootleg") | Some("Pseudo-Release") => s -= 20,
            _ => {}
        }
        if r["release-group"]["primary-type"].as_str() == Some("Album") {
            s += 10;
        }
        if r["release-group"]["secondary-types"]
            .as_array()
            .is_some_and(|a| !a.is_empty())
        {
            s -= 8; // compilations, live, soundtracks...
        }
        if various(r) {
            s -= 30;
        }
        // Earlier releases win ties (original album over reissues).
        s * 10_000 - year_of(&r["date"]).map(i64::from).unwrap_or(9999)
    })
}

/// A "Various Artists" release (a compilation, even when not typed as one).
fn various(r: &Value) -> bool {
    norm(&credit(&r["artist-credit"])) == "various artists"
}

/// Ranking bonus (-30..10) of the release a candidate would be tagged with: official albums
/// first, then singles/EPs; compilations, live albums and bootlegs last.
fn release_quality(r: &Value) -> f64 {
    let mut q = match r["status"].as_str() {
        Some("Official") => 5.0,
        Some("Bootleg") | Some("Pseudo-Release") => -10.0,
        _ => 0.0,
    };
    q += match r["release-group"]["primary-type"].as_str() {
        Some("Album") => 5.0,
        Some("Single") | Some("EP") => 2.0,
        _ => 0.0,
    };
    if r["release-group"]["secondary-types"]
        .as_array()
        .is_some_and(|a| !a.is_empty())
    {
        q -= 10.0;
    }
    if various(r) {
        q -= 10.0;
    }
    q
}

/// Bonus for store releases: an album beats a single; "Various Artists" collections lose.
fn store_quality(album: Option<&str>, album_artist: Option<&str>, title: &str) -> f64 {
    let various = album_artist.is_some_and(|a| norm(a) == "various artists");
    match album {
        _ if various => -10.0,
        Some(a) if a.ends_with(" - Single") || a.ends_with(" - EP") => 7.0,
        Some(a) if norm(&clean_title(a)) == norm(&clean_title(title)) => 7.0,
        Some(_) => 10.0,
        None => 0.0,
    }
}

/// Parses a recording search response into ranked candidates.
pub fn parse_recordings(v: &Value, q: &Query) -> Vec<Candidate> {
    let empty = Vec::new();
    let recs = v["recordings"].as_array().unwrap_or(&empty);
    let album = q.cleaned().album;
    let out: Vec<Candidate> = recs
        .iter()
        .filter_map(|r| {
            let id = r["id"].as_str().filter(|s| is_mbid(s))?;
            let releases = r["releases"].as_array().unwrap_or(&empty);
            // Only recordings on a release can be applied (the release has the album data).
            let rel = pick_release(releases, album.as_deref())
                .filter(|r| r["id"].as_str().is_some_and(is_mbid))?;
            let medium = rel["media"].as_array().and_then(|m| m.first());
            let track = medium.and_then(|m| m["track"].as_array()?.first());
            let mut c = Candidate {
                source: Source::MusicBrainz,
                recording_id: id.to_string(),
                release_id: rel["id"].as_str().map(String::from),
                title: r["title"].as_str().unwrap_or_default().to_string(),
                artist: credit(&r["artist-credit"]),
                album: rel["title"].as_str().map(String::from),
                album_artist: Some(credit(&rel["artist-credit"])).filter(|s| !s.is_empty()),
                year: year_of(&rel["date"]).or_else(|| year_of(&r["first-release-date"])),
                track_no: track.and_then(|t| {
                    t["number"]
                        .as_str()
                        .and_then(|n| n.parse().ok())
                        .or_else(|| t["position"].as_u64().map(|n| n as u32))
                }),
                disc_no: medium
                    .and_then(|m| m["position"].as_u64())
                    .map(|n| n as u32),
                genre: top_genre(r),
                length_ms: r["length"].as_i64(),
                art_url: None,
                score: r["score"].as_i64().unwrap_or(0),
                rank: 0.0,
            };
            // Prefer the original album over compilations, live albums and singles.
            c.rank = rank(&c, q) + release_quality(rel);
            Some(c)
        })
        .collect();
    merge(out)
}

/// `artworkUrl100` scaled up to 1200 px (the store serves any size).
fn itunes_art(u: &str) -> String {
    u.replace("100x100bb", "1200x1200bb")
}

/// Parses an iTunes search or lookup response (songs) into ranked candidates.
pub fn parse_itunes(v: &Value, q: &Query) -> Vec<Candidate> {
    let empty = Vec::new();
    let out = v["results"]
        .as_array()
        .unwrap_or(&empty)
        .iter()
        .filter(|r| {
            r["wrapperType"].as_str() == Some("track") && r["kind"].as_str() == Some("song")
        })
        .enumerate()
        .filter_map(|(i, r)| {
            let id = r["trackId"].as_u64()?;
            let num = |k: &str| r[k].as_u64().map(|n| n as u32).filter(|n| *n > 0);
            let album = r["collectionName"].as_str().map(String::from);
            let album_artist = r["collectionArtistName"]
                .as_str()
                .or(r["artistName"].as_str())
                .map(String::from);
            let mut c = Candidate {
                source: Source::ITunes,
                recording_id: format!("itunes-{id}"),
                release_id: None,
                title: r["trackName"].as_str()?.to_string(),
                artist: r["artistName"].as_str().unwrap_or_default().to_string(),
                year: year_of(&r["releaseDate"]),
                track_no: num("trackNumber"),
                disc_no: num("discNumber"),
                genre: r["primaryGenreName"]
                    .as_str()
                    .filter(|g| !g.is_empty())
                    .map(String::from),
                length_ms: r["trackTimeMillis"].as_i64(),
                art_url: r["artworkUrl100"].as_str().map(itunes_art),
                score: 0,
                rank: 0.0,
                album,
                album_artist,
            };
            c.rank = rank(&c, q)
                + store_quality(c.album.as_deref(), c.album_artist.as_deref(), &c.title)
                - i as f64 * 0.5;
            Some(c)
        })
        .collect();
    merge(out)
}

fn deezer_art(album: &Value) -> Option<String> {
    ["cover_xl", "cover_big", "cover"]
        .iter()
        .find_map(|k| album[*k].as_str().filter(|u| !u.is_empty()))
        .map(String::from)
}

/// One Deezer track object (search hit or `/track/{id}`).
fn deezer_candidate(t: &Value) -> Option<Candidate> {
    let id = t["id"].as_u64()?;
    let num = |k: &str| t[k].as_u64().map(|n| n as u32).filter(|n| *n > 0);
    let album = &t["album"];
    Some(Candidate {
        source: Source::Deezer,
        recording_id: format!("deezer-{id}"),
        title: t["title"].as_str()?.to_string(),
        artist: t["artist"]["name"].as_str().unwrap_or_default().to_string(),
        album: album["title"].as_str().map(String::from),
        album_artist: None,
        year: year_of(&t["release_date"]).or_else(|| year_of(&album["release_date"])),
        track_no: num("track_position"),
        disc_no: num("disk_number"),
        genre: None,
        length_ms: t["duration"].as_i64().filter(|d| *d > 0).map(|d| d * 1000),
        art_url: deezer_art(album),
        ..Default::default()
    })
}

/// Parses a Deezer search response into ranked candidates.
pub fn parse_deezer_search(v: &Value, q: &Query) -> Vec<Candidate> {
    let empty = Vec::new();
    let out = v["data"]
        .as_array()
        .unwrap_or(&empty)
        .iter()
        .filter_map(deezer_candidate)
        .enumerate()
        .map(|(i, mut c)| {
            // -2: search hits have no year or genre, so equal matches of the others win.
            c.rank = rank(&c, q) + store_quality(c.album.as_deref(), None, &c.title)
                - i as f64 * 0.5
                - 2.0;
            c
        })
        .collect();
    merge(out)
}

/// Parses `/track/{id}` (exact track number and date).
pub fn parse_deezer_track(v: &Value) -> Option<Candidate> {
    deezer_candidate(v).map(|mut c| {
        c.rank = 100.0;
        c
    })
}

/// Whether a store album hit is `album` by `artist`.
fn same_album(title: &str, by: &str, album: &str, artist: &str) -> bool {
    similarity(&clean_title(title), &clean_title(album)) >= 0.8
        && (artist.is_empty() || similarity(&main_artist(by), artist) >= 0.6)
}

/// Best album of an iTunes album search: `(cover key, artwork URL)`.
pub fn parse_itunes_albums(v: &Value, album: &str, artist: &str) -> Option<(String, String)> {
    v["results"].as_array()?.iter().find_map(|r| {
        let id = r["collectionId"].as_u64()?;
        let art = r["artworkUrl100"].as_str()?;
        same_album(
            r["collectionName"].as_str()?,
            r["artistName"].as_str().unwrap_or(""),
            album,
            artist,
        )
        .then(|| (format!("itunes-{id}"), itunes_art(art)))
    })
}

/// Best album of a Deezer album search: `(cover key, artwork URL)`.
pub fn parse_deezer_albums(v: &Value, album: &str, artist: &str) -> Option<(String, String)> {
    v["data"].as_array()?.iter().find_map(|r| {
        let id = r["id"].as_u64()?;
        let art = deezer_art(r)?;
        same_album(
            r["title"].as_str()?,
            r["artist"]["name"].as_str().unwrap_or(""),
            album,
            artist,
        )
        .then(|| (format!("deezer-album-{id}"), art))
    })
}

/// Ranked candidates (best first, earlier year on ties) without duplicates of one source
/// (same title, artist and album), at most [`MAX_CANDIDATES`].
pub fn merge(mut all: Vec<Candidate>) -> Vec<Candidate> {
    all.sort_by(|a, b| {
        b.rank
            .total_cmp(&a.rank)
            .then(a.year.unwrap_or(9999).cmp(&b.year.unwrap_or(9999)))
            .then((a.source as u8).cmp(&(b.source as u8)))
    });
    let mut seen = std::collections::HashSet::new();
    all.retain(|c| {
        seen.insert((
            c.source as u8,
            norm(&c.title),
            norm(&c.artist),
            norm(c.album.as_deref().unwrap_or("")),
        ))
    });
    all.truncate(MAX_CANDIDATES);
    all
}

/// Words that mark another version of a song (penalised unless the query has them too).
const VERSIONS: [&str; 13] = [
    "live",
    "remix",
    "mix",
    "instrumental",
    "inst",
    "karaoke",
    "acoustic",
    "demo",
    "cover",
    "piano",
    "originally",
    "edit",
    "version",
];

/// How well a candidate fits the query (compared cleaned), about 0-90: title (40) and artist (25)
/// similarity, closeness of the length to the file's (25), the MusicBrainz search score, an
/// album match, and a penalty for other versions (live, remix, karaoke...). The caller adds the
/// release kind (up to 10).
pub fn rank(c: &Candidate, raw: &Query) -> f64 {
    let q = raw.cleaned();
    let mut r = 40.0 * similarity(&clean_title(&q.title), &clean_title(&c.title));
    r += match &q.artist {
        Some(a) => {
            let (a, ca) = (main_artist(a), main_artist(&c.artist));
            let s = similarity(&a, &ca);
            // "Mark Ronson" in "Mark Ronson & Bruno Mars".
            let part = !compact(&a).is_empty() && compact(&c.artist).contains(&compact(&a));
            25.0 * if part { s.max(0.9) } else { s }
        }
        None => 12.0,
    };
    r += match (c.length_ms, q.duration_ms.filter(|d| *d > 0)) {
        (Some(a), Some(b)) => {
            let diff = (a - b).abs() as f64 / 1000.0;
            (25.0 - (diff - 2.0).max(0.0) * 1.5).max(-40.0)
        }
        _ => 8.0,
    };
    if c.source == Source::MusicBrainz {
        r -= (100 - c.score.clamp(0, 100)) as f64 * 0.3;
    }
    if let (Some(a), Some(ca)) = (&q.album, &c.album) {
        if similarity(&clean_title(a), &clean_title(ca)) >= 0.8 {
            r += 5.0;
        }
    }
    let asked = norm(&raw.title);
    let extra = norm(&format!("{} {}", c.title, c.artist))
        .split(' ')
        .filter(|w| VERSIONS.contains(w) && !asked.split(' ').any(|x| x == *w))
        .count();
    r - 8.0 * extra.min(2) as f64
}

/// Parses a release search response, ranked by score and closeness of the track count.
pub fn parse_release_search(v: &Value, tracks: usize) -> Vec<ReleaseHit> {
    let empty = Vec::new();
    let mut out: Vec<(f64, ReleaseHit)> = v["releases"]
        .as_array()
        .unwrap_or(&empty)
        .iter()
        .filter_map(|r| {
            let id = r["id"].as_str().filter(|s| is_mbid(s))?;
            let h = ReleaseHit {
                id: id.into(),
                title: r["title"].as_str().unwrap_or_default().into(),
                artist: credit(&r["artist-credit"]),
                year: year_of(&r["date"]),
                track_count: r["track-count"].as_i64().unwrap_or(0),
                country: r["country"].as_str().unwrap_or_default().into(),
                score: r["score"].as_i64().unwrap_or(0),
            };
            let off = (h.track_count - tracks as i64).abs() as f64;
            let official = if r["status"].as_str() == Some("Official") {
                5.0
            } else {
                0.0
            };
            Some((h.score as f64 - off.min(20.0) * 3.0 + official, h))
        })
        .collect();
    out.sort_by(|a, b| b.0.total_cmp(&a.0));
    out.into_iter()
        .take(MAX_CANDIDATES)
        .map(|(_, h)| h)
        .collect()
}

/// Parses a release lookup (`inc=artist-credits+recordings+genres`).
pub fn parse_release(v: &Value) -> Option<Release> {
    let id = v["id"].as_str().filter(|s| is_mbid(s))?;
    let artist = credit(&v["artist-credit"]);
    let mut tracks = Vec::new();
    for m in v["media"].as_array().into_iter().flatten() {
        let disc = m["position"].as_u64().unwrap_or(1) as u32;
        for t in m["tracks"].as_array().into_iter().flatten() {
            let rec = &t["recording"];
            let Some(rid) = rec["id"].as_str().filter(|s| is_mbid(s)) else {
                continue;
            };
            let a = credit(&t["artist-credit"]);
            tracks.push(RelTrack {
                disc,
                no: t["position"].as_u64().unwrap_or(0) as u32,
                title: t["title"]
                    .as_str()
                    .or(rec["title"].as_str())
                    .unwrap_or_default()
                    .into(),
                artist: if a.is_empty() { artist.clone() } else { a },
                length_ms: t["length"].as_i64().or(rec["length"].as_i64()),
                recording_id: rid.into(),
                genre: top_genre(rec),
            });
        }
    }
    Some(Release {
        id: id.into(),
        title: v["title"].as_str().unwrap_or_default().into(),
        year: year_of(&v["date"]).or_else(|| year_of(&v["release-group"]["first-release-date"])),
        genre: top_genre(v).or_else(|| top_genre(&v["release-group"])),
        artist,
        tracks,
    })
}

impl Release {
    /// Tags for one recording of this release.
    pub fn candidate_for(&self, recording_id: &str) -> Option<Candidate> {
        let t = self
            .tracks
            .iter()
            .find(|t| t.recording_id == recording_id)?;
        Some(self.candidate(t))
    }

    pub fn candidate(&self, t: &RelTrack) -> Candidate {
        Candidate {
            recording_id: t.recording_id.clone(),
            release_id: Some(self.id.clone()),
            title: t.title.clone(),
            artist: t.artist.clone(),
            album: Some(self.title.clone()),
            album_artist: Some(self.artist.clone()).filter(|a| !a.is_empty()),
            year: self.year,
            track_no: Some(t.no).filter(|n| *n > 0),
            disc_no: Some(t.disc),
            genre: t.genre.clone().or_else(|| self.genre.clone()),
            length_ms: t.length_ms,
            score: 100,
            rank: 100.0,
            ..Default::default()
        }
    }

    /// Matches local tracks `(disc, track no, title, duration ms)` to release tracks: by track
    /// number first (when the title is close enough), then by title similarity and duration.
    /// Returns, per local track, the index of its release track.
    pub fn match_tracks(
        &self,
        local: &[(Option<u32>, Option<u32>, String, i64)],
    ) -> Vec<Option<usize>> {
        let mut used = vec![false; self.tracks.len()];
        let mut out = vec![None; local.len()];
        let multi_disc = self.tracks.iter().any(|t| t.disc > 1);
        for (i, (disc, no, title, _)) in local.iter().enumerate() {
            let Some(no) = no else { continue };
            let j = self
                .tracks
                .iter()
                .position(|t| t.no == *no && (!multi_disc || t.disc == disc.unwrap_or(1)));
            if let Some(j) = j.filter(|j| !used[*j]) {
                // A track number alone is trusted unless the title is clearly different.
                if similarity(title, &self.tracks[j].title) >= 0.3 {
                    used[j] = true;
                    out[i] = Some(j);
                }
            }
        }
        for (i, (_, _, title, dur)) in local.iter().enumerate() {
            if out[i].is_some() {
                continue;
            }
            let best = self
                .tracks
                .iter()
                .enumerate()
                .filter(|(j, _)| !used[*j])
                .map(|(j, t)| {
                    let mut s = similarity(title, &t.title) * 0.7;
                    if let Some(l) = t.length_ms.filter(|_| *dur > 0) {
                        let diff = (l - dur).abs() as f64 / 1000.0;
                        s += 0.3 * (1.0 - (diff / 20.0).min(1.0));
                    }
                    (j, s)
                })
                .max_by(|a, b| a.1.total_cmp(&b.1));
            if let Some((j, _)) = best.filter(|b| b.1 >= 0.5) {
                used[j] = true;
                out[i] = Some(j);
            }
        }
        out
    }
}

/// Tags guessed from a path relative to its library root.
#[derive(Debug, Default, Clone, PartialEq)]
pub struct Guess {
    pub artist: Option<String>,
    pub album: Option<String>,
    pub title: Option<String>,
    pub track_no: Option<u32>,
}

fn tidy(s: &str) -> String {
    s.replace('_', " ")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

fn placeholder(s: &str) -> bool {
    let l = s.to_ascii_lowercase();
    l.is_empty() || l == "unknown artist" || l == "unknown album"
}

/// Guesses tags from a relative path: `Artist/Album/NN - Title.ext`, `Artist - Title.ext`,
/// `NN Title.ext`, `NN. Title.ext`, `NN - Artist - Title.ext`; underscores count as spaces.
pub fn parse_path(rel: &str) -> Guess {
    let parts: Vec<&str> = rel.split('/').filter(|s| !s.is_empty()).collect();
    let Some(file) = parts.last() else {
        return Guess::default();
    };
    let stem = match file.rsplit_once('.') {
        Some((s, ext))
            if !s.is_empty()
                && ext.len() <= 4
                && ext.chars().all(|c| c.is_ascii_alphanumeric()) =>
        {
            s
        }
        _ => file,
    };
    let stem = tidy(stem);
    let mut g = Guess::default();
    let digits = stem.chars().take_while(|c| c.is_ascii_digit()).count();
    let mut rest = stem.as_str();
    if (1..=3).contains(&digits) {
        let after = &stem[digits..];
        let trimmed = after.trim_start_matches([' ', '.', '-', ')', '–']);
        if trimmed.len() < after.len() && !trimmed.is_empty() {
            g.track_no = stem[..digits].parse().ok();
            rest = trimmed;
        }
    }
    let split = rest
        .split_once(" - ")
        .or_else(|| rest.split_once(" – "))
        .map(|(a, t)| (a.trim(), t.trim()))
        .filter(|(a, t)| !a.is_empty() && !t.is_empty());
    match split {
        Some((a, t)) => {
            g.artist = Some(a.to_string());
            g.title = Some(t.to_string());
        }
        None => g.title = Some(rest.trim().to_string()).filter(|s| !s.is_empty()),
    }
    let dirs: Vec<String> = parts[..parts.len() - 1].iter().map(|d| tidy(d)).collect();
    if let Some(album_dir) = dirs.last().filter(|d| !placeholder(d)) {
        match (dirs.len() >= 2)
            .then(|| &dirs[dirs.len() - 2])
            .filter(|d| !placeholder(d))
        {
            Some(artist_dir) => {
                g.album = Some(album_dir.clone());
                if g.artist.is_none() {
                    g.artist = Some(artist_dir.clone());
                }
            }
            None => {
                // "Artist - Album" folder.
                if let Some((a, al)) = album_dir.split_once(" - ") {
                    g.album = Some(al.trim().to_string());
                    if g.artist.is_none() {
                        g.artist = Some(a.trim().to_string());
                    }
                } else if dirs.len() >= 2 {
                    g.album = Some(album_dir.clone());
                }
            }
        }
    }
    g
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn g(artist: Option<&str>, album: Option<&str>, title: &str, no: Option<u32>) -> Guess {
        Guess {
            artist: artist.map(String::from),
            album: album.map(String::from),
            title: Some(title.into()),
            track_no: no,
        }
    }

    #[test]
    fn file_name_parser() {
        let cases = [
            (
                "Daft Punk/Discovery/04 - Harder, Better, Faster, Stronger.mp3",
                g(
                    Some("Daft Punk"),
                    Some("Discovery"),
                    "Harder, Better, Faster, Stronger",
                    Some(4),
                ),
            ),
            (
                "Unknown Artist/Unknown Album/Daft Punk - Harder, Better, Faster, Stronger.mp3",
                g(
                    Some("Daft Punk"),
                    None,
                    "Harder, Better, Faster, Stronger",
                    None,
                ),
            ),
            ("07 Title Here.flac", g(None, None, "Title Here", Some(7))),
            ("03. Some_Song.ogg", g(None, None, "Some Song", Some(3))),
            (
                "12 - Artist_Name - Track_Title.wav",
                g(Some("Artist Name"), None, "Track Title", Some(12)),
            ),
            (
                "Boards_of_Canada_-_Roygbiv.mp3",
                g(Some("Boards of Canada"), None, "Roygbiv", None),
            ),
            ("1979.mp3", g(None, None, "1979", None)),
            (
                "Air - Moon Safari/01 La Femme d'Argent.flac",
                g(
                    Some("Air"),
                    Some("Moon Safari"),
                    "La Femme d'Argent",
                    Some(1),
                ),
            ),
            ("Song", g(None, None, "Song", None)),
        ];
        for (path, want) in cases {
            assert_eq!(parse_path(path), want, "{path}");
        }
    }

    #[test]
    fn query_escaping_and_ids() {
        let q = Query {
            title: "Say \"Hi\"".into(),
            artist: Some("AC/DC".into()),
            album: None,
            duration_ms: None,
        };
        assert_eq!(q.lucene(), r#"recording:"Say \"Hi\"" AND artist:"AC/DC""#);
        assert!(is_mbid("b1a9c0e9-d987-4042-ae91-78d6a3267d69"));
        assert!(!is_mbid("../../etc/passwd-aaaaaaaaaaaaaaaaaaaaaaa"));
        assert!(similarity("Harder, Better", "harder better") > 0.99);
        assert!(similarity("abc", "xyz") < 0.1);
    }

    #[test]
    fn release_track_matching() {
        let rel = Release {
            id: "x".into(),
            tracks: ["One More Time", "Aerodynamic", "Digital Love"]
                .iter()
                .enumerate()
                .map(|(i, t)| RelTrack {
                    disc: 1,
                    no: i as u32 + 1,
                    title: t.to_string(),
                    length_ms: Some(200_000 + i as i64 * 10_000),
                    recording_id: format!("r{i}"),
                    ..Default::default()
                })
                .collect(),
            ..Default::default()
        };
        let local = vec![
            (None, Some(2), "Aerodynamic".to_string(), 210_000),
            (None, None, "digital_love".to_string(), 220_500),
            (None, None, "Something else entirely".to_string(), 1_000),
        ];
        assert_eq!(rel.match_tracks(&local), vec![Some(1), Some(2), None]);
    }

    #[test]
    fn recording_ranking_prefers_duration() {
        let rec = |id: &str, len: i64, score: i64| {
            json!({"id": id, "score": score, "title": "Song", "length": len,
                   "artist-credit": [{"name": "Band", "joinphrase": ""}],
                   "releases": [{"id": "11111111-1111-1111-1111-111111111111", "title": "LP", "status": "Official",
                                 "date": "2001-03-12", "release-group": {"primary-type": "Album"},
                                 "media": [{"position": 1, "track": [{"number": "4", "title": "Song"}]}]}]})
        };
        let v = json!({"recordings": [
            rec("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa", 400_000, 100),
            rec("bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb", 224_000, 95),
        ]});
        let q = Query {
            title: "Song".into(),
            artist: Some("Band".into()),
            album: None,
            duration_ms: Some(224_500),
        };
        let c = parse_recordings(&v, &q);
        assert_eq!(c[0].recording_id, "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb");
        assert_eq!(c[0].track_no, Some(4));
        assert_eq!(c[0].year, Some(2001));
        assert_eq!(c[0].album.as_deref(), Some("LP"));
    }

    #[test]
    fn title_and_artist_cleaning() {
        let cases = [
            ("Here Comes The Sun (Remastered 2009)", "Here Comes The Sun"),
            ("Uptown Funk (feat. Bruno Mars)", "Uptown Funk"),
            ("Uptown Funk feat. Bruno Mars", "Uptown Funk"),
            ("Song [Official Music Video]", "Song"),
            ("Song (Official Audio) [HD]", "Song"),
            ("Paint It Black - Remastered 2011", "Paint It Black"),
            ("Song - 2011 Remaster", "Song"),
            ("Song - Live at Wembley", "Song"),
            ("Song - Single Version", "Song"),
            ("01 - Song", "Song"),
            ("07. Song", "Song"),
            // Kept: parts of the name and real versions.
            ("Love Me Do (Mono)", "Love Me Do"),
            ("Song (Radio Edit)", "Song (Radio Edit)"),
            ("Pt. 2 (Interlude)", "Pt. 2 (Interlude)"),
            ("1979", "1979"),
            ("99 Luftballons", "99 Luftballons"),
            (
                "Harder, Better, Faster, Stronger",
                "Harder, Better, Faster, Stronger",
            ),
            ("Lemon", "Lemon"),
            ("(Official Video)", "(Official Video)"),
        ];
        for (input, want) in cases {
            assert_eq!(clean_title(input), want, "{input}");
        }
        assert_eq!(main_artist("Mark Ronson feat. Bruno Mars"), "Mark Ronson");
        assert_eq!(main_artist("Daft Punk - Topic"), "Daft Punk");
        assert_eq!(main_artist("AdeleVEVO"), "Adele");
        assert_eq!(main_artist("Simon & Garfunkel"), "Simon & Garfunkel");
        assert_eq!(main_artist("米津玄師"), "米津玄師");

        // "Artist - Title (Official Video)" titles (downloaded videos) are split.
        let q = Query {
            title: "Daft Punk - One More Time (Official Video)".into(),
            artist: Some("DaftPunkVEVO".into()),
            album: None,
            duration_ms: None,
        }
        .cleaned();
        assert_eq!(
            (q.title.as_str(), q.artist.as_deref()),
            ("One More Time", Some("Daft Punk"))
        );
        // ...but not a title whose dash part is a version.
        let q = Query {
            title: "Yellow - Live".into(),
            ..Default::default()
        }
        .cleaned();
        assert_eq!((q.title.as_str(), q.artist), ("Yellow", None));
        let q = Query {
            title: "Here Comes The Sun (Remastered 2009)".into(),
            artist: Some("The Beatles".into()),
            album: Some("Abbey Road (Remastered)".into()),
            duration_ms: None,
        }
        .cleaned();
        assert_eq!(
            q.lucene(),
            r#"recording:"Here Comes The Sun" AND artist:"The Beatles" release:"Abbey Road""#
        );
        assert_eq!(
            q.lucene_loose(),
            r#"recording:"Here Comes The Sun" artist:"The Beatles" release:"Abbey Road""#
        );
        assert_eq!(q.terms(), "The Beatles Here Comes The Sun");
    }

    #[test]
    fn store_ids_and_cover_keys() {
        assert_eq!(StoreId::parse("itunes-123"), Some(StoreId::ITunes(123)));
        assert_eq!(StoreId::parse("deezer-9"), Some(StoreId::Deezer(9)));
        assert_eq!(
            StoreId::parse("deezer-album-7"),
            Some(StoreId::DeezerAlbum(7))
        );
        for bad in [
            "itunes-",
            "itunes-12a",
            "deezer-../x",
            "spotify-1",
            "itunes-1/2",
        ] {
            assert_eq!(StoreId::parse(bad), None, "{bad}");
            assert!(!is_cover_key(bad), "{bad}");
        }
        assert!(is_cover_key("b1a9c0e9-d987-4042-ae91-78d6a3267d69"));
        assert!(is_cover_key("deezer-album-7"));
    }

    fn itunes_fixture() -> Value {
        // Trimmed iTunes Search API response (entity=song).
        json!({"resultCount": 4, "results": [
            {"wrapperType": "track", "kind": "song", "trackId": 1, "collectionId": 10,
             "artistName": "Coldplay", "collectionName": "Live 2012", "trackName": "Yellow (Live)",
             "trackTimeMillis": 411973, "releaseDate": "2012-11-19T08:00:00Z", "trackNumber": 5,
             "discNumber": 1, "primaryGenreName": "Alternative",
             "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/a/b/100x100bb.jpg"},
            {"wrapperType": "track", "kind": "song", "trackId": 2, "collectionId": 20,
             "artistName": "Coldplay", "collectionName": "Parachutes", "trackName": "Yellow",
             "trackTimeMillis": 269208, "releaseDate": "2000-06-26T07:00:00Z", "trackNumber": 5,
             "discNumber": 1, "primaryGenreName": "Alternative",
             "artworkUrl100": "https://is1-ssl.mzstatic.com/image/thumb/c/d/100x100bb.jpg"},
            {"wrapperType": "track", "kind": "song", "trackId": 3, "collectionId": 30,
             "artistName": "Piano Covers", "collectionName": "Coldplay on Piano - EP",
             "trackName": "Yellow (Piano Instrumental)", "trackTimeMillis": 268000,
             "releaseDate": "2023-05-20T12:00:00Z", "trackNumber": 6, "primaryGenreName": "Pop",
             "artworkUrl100": "https://x/100x100bb.jpg"},
            {"wrapperType": "track", "kind": "music-video", "trackId": 4, "trackName": "Yellow",
             "artistName": "Coldplay"}
        ]})
    }

    #[test]
    fn itunes_parsing_and_ranking() {
        let q = Query {
            title: "Yellow".into(),
            artist: Some("Coldplay".into()),
            album: None,
            duration_ms: Some(266_773),
        };
        let c = parse_itunes(&itunes_fixture(), &q);
        assert_eq!(c.len(), 3, "music videos are skipped");
        let best = &c[0];
        assert_eq!(best.source, Source::ITunes);
        assert_eq!(best.recording_id, "itunes-2");
        assert_eq!(best.album.as_deref(), Some("Parachutes"));
        assert_eq!(
            (best.year, best.track_no, best.disc_no),
            (Some(2000), Some(5), Some(1))
        );
        assert_eq!(best.genre.as_deref(), Some("Alternative"));
        assert_eq!(
            best.art_url.as_deref(),
            Some("https://is1-ssl.mzstatic.com/image/thumb/c/d/1200x1200bb.jpg")
        );
        assert_eq!(best.cover_key().as_deref(), Some("itunes-2"));
        assert!(best.rank >= GOOD_RANK, "{}", best.rank);
        // The live version and the piano cover rank lower.
        assert!(
            c[1].rank < best.rank - 20.0 && c[2].rank < best.rank - 20.0,
            "{c:#?}"
        );

        let albums = json!({"results": [
            {"collectionId": 5, "collectionName": "Parachutes (Live)", "artistName": "Other",
             "artworkUrl100": "https://x/5/100x100bb.jpg"},
            {"collectionId": 20, "collectionName": "Parachutes", "artistName": "Coldplay",
             "artworkUrl100": "https://x/20/100x100bb.jpg"}
        ]});
        assert_eq!(
            parse_itunes_albums(&albums, "Parachutes", "Coldplay"),
            Some(("itunes-20".into(), "https://x/20/1200x1200bb.jpg".into()))
        );
        assert_eq!(parse_itunes_albums(&albums, "X&Y", "Coldplay"), None);
    }

    #[test]
    fn deezer_parsing() {
        let search = json!({"total": 2, "data": [
            {"id": 11, "title": "Uptown Funk (feat. Bruno Mars)", "duration": 270,
             "artist": {"name": "Mark Ronson"},
             "album": {"id": 1, "title": "Uptown Special", "cover_xl": "https://cdn/1/1000x1000.jpg"}},
            {"id": 12, "title": "Uptown Funk (Karaoke Version)", "duration": 271,
             "artist": {"name": "Party Tyme Karaoke"},
             "album": {"id": 2, "title": "Karaoke Hits", "cover_xl": "https://cdn/2/1000x1000.jpg"}}
        ]});
        let q = Query {
            title: "Uptown Funk (feat. Bruno Mars)".into(),
            artist: Some("Mark Ronson".into()),
            album: None,
            duration_ms: Some(269_000),
        };
        let c = parse_deezer_search(&search, &q);
        assert_eq!(c[0].recording_id, "deezer-11");
        assert_eq!(c[0].length_ms, Some(270_000));
        assert_eq!(c[0].art_url.as_deref(), Some("https://cdn/1/1000x1000.jpg"));
        assert!(
            c[0].rank >= GOOD_RANK && c[1].rank < c[0].rank - 30.0,
            "{c:#?}"
        );

        let track = json!({"id": 11, "title": "Uptown Funk (feat. Bruno Mars)", "duration": 270,
            "track_position": 4, "disk_number": 1, "release_date": "2015-01-12",
            "artist": {"name": "Mark Ronson"},
            "album": {"id": 1, "title": "Uptown Special", "cover_big": "https://cdn/1/500x500.jpg"}});
        let t = parse_deezer_track(&track).unwrap();
        assert_eq!(
            (t.track_no, t.disc_no, t.year),
            (Some(4), Some(1), Some(2015))
        );
        assert_eq!(t.art_url.as_deref(), Some("https://cdn/1/500x500.jpg"));
        assert_eq!(parse_deezer_track(&json!({"error": {"code": 800}})), None);

        let albums = json!({"data": [{"id": 77, "title": "Uptown Special",
            "artist": {"name": "Mark Ronson"}, "cover_xl": "https://cdn/77.jpg"}]});
        assert_eq!(
            parse_deezer_albums(&albums, "Uptown Special", "Mark Ronson"),
            Some(("deezer-album-77".into(), "https://cdn/77.jpg".into()))
        );
    }

    #[test]
    fn musicbrainz_prefers_official_album_over_compilations_and_bootlegs() {
        let rel = |id: &str, title: &str, status: &str, kind: &str, sec: Value, date: &str| {
            json!({"id": id, "title": title, "status": status, "date": date,
                   "release-group": {"primary-type": kind, "secondary-types": sec},
                   "media": [{"position": 1, "track": [{"number": "1"}]}]})
        };
        let rec = |id: &str, title: &str, releases: Value| {
            json!({"id": id, "score": 100, "title": title, "length": 185_000,
                   "artist-credit": [{"name": "The Beatles", "joinphrase": ""}],
                   "releases": releases})
        };
        let v = json!({"recordings": [
            rec("11111111-1111-1111-1111-111111111111", "Here Comes the Sun", json!([
                rel("aaaaaaaa-1111-1111-1111-111111111111", "Greatest Songs", "Bootleg", "Album", json!(["Compilation"]), "")])),
            rec("22222222-2222-2222-2222-222222222222", "Here Comes the Sun", json!([
                rel("bbbbbbbb-1111-1111-1111-111111111111", "Now 100", "Official", "Album", json!(["Compilation"]), "2018"),
                rel("cccccccc-1111-1111-1111-111111111111", "Abbey Road", "Official", "Album", json!([]), "1969-09-26")])),
            rec("33333333-3333-3333-3333-333333333333", "Here Comes the Sun", json!([])),
        ]});
        let q = Query {
            title: "Here Comes The Sun (Remastered 2009)".into(),
            artist: Some("The Beatles".into()),
            album: None,
            duration_ms: Some(185_500),
        };
        let c = parse_recordings(&v, &q);
        assert_eq!(c.len(), 2, "recordings without a release are dropped");
        assert_eq!(c[0].album.as_deref(), Some("Abbey Road"));
        assert_eq!(c[0].year, Some(1969));
        assert!(
            c[0].rank >= GOOD_RANK && c[1].rank < c[0].rank - 15.0,
            "{c:#?}"
        );

        // A "Various Artists" album loses to the artist's own album, even one without status.
        let mut va = rel(
            "dddddddd-1111-1111-1111-111111111111",
            "Hits of the 00s",
            "Official",
            "Album",
            json!([]),
            "2016",
        );
        va["artist-credit"] = json!([{"name": "Various Artists"}]);
        let mut own = rel(
            "eeeeeeee-1111-1111-1111-111111111111",
            "Abbey Road",
            "",
            "Album",
            json!([]),
            "1969",
        );
        own["status"] = Value::Null;
        let v = json!({"recordings": [rec("44444444-4444-4444-4444-444444444444",
            "Here Comes the Sun", json!([va, own]))]});
        assert_eq!(
            parse_recordings(&v, &q)[0].album.as_deref(),
            Some("Abbey Road")
        );
    }

    #[test]
    fn merged_ranking_across_sources() {
        let q = Query {
            title: "Yellow".into(),
            artist: Some("Coldplay".into()),
            album: None,
            duration_ms: Some(269_000),
        };
        let mut all = parse_itunes(&itunes_fixture(), &q);
        // A Deezer duplicate of the best iTunes hit, and a same-source duplicate.
        let dz = json!({"data": [
            {"id": 5, "title": "Yellow", "duration": 266, "artist": {"name": "Coldplay"},
             "album": {"title": "Parachutes", "cover_xl": "https://cdn/p.jpg"}},
            {"id": 6, "title": "Yellow", "duration": 266, "artist": {"name": "Coldplay"},
             "album": {"title": "Parachutes", "cover_xl": "https://cdn/p.jpg"}},
            {"id": 7, "title": "Yellow Submarine", "duration": 160, "artist": {"name": "The Beatles"},
             "album": {"title": "Revolver"}}
        ]});
        all.extend(parse_deezer_search(&dz, &q));
        let m = merge(all);
        let ids: Vec<&str> = m.iter().map(|c| c.recording_id.as_str()).collect();
        assert_eq!(&ids[..2], ["itunes-2", "deezer-5"], "{m:#?}");
        assert!(!ids.contains(&"deezer-6"), "same-source duplicate dropped");
        assert_eq!(ids.last(), Some(&"deezer-7"), "{m:#?}");
        assert!(m.windows(2).all(|w| w[0].rank >= w[1].rank));
    }

    /// The limiter spaces calls at least one second apart (virtual time).
    #[tokio::test(start_paused = true)]
    async fn limiter_spaces_calls() {
        let c = Client::default();
        let t0 = Instant::now();
        c.throttle().await;
        let t1 = Instant::now();
        c.throttle().await;
        let t2 = Instant::now();
        c.throttle().await;
        let t3 = Instant::now();
        assert!(t1 - t0 < Duration::from_millis(10));
        assert!(t2 - t1 >= Duration::from_secs(1));
        assert!(t3 - t2 >= Duration::from_secs(1));
    }
}
