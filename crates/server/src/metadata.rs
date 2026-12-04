//! Online metadata lookup: MusicBrainz WS/2 (recording/release search, release lookups) and the
//! Cover Art Archive, plus a file name parser that builds queries for untagged files.
//!
//! All MusicBrainz requests share one limiter (1 request per second, as MusicBrainz asks) and
//! a short in-memory response cache. `MUSICBRAINZ_URL` / `COVERART_URL` override the services.
use serde_json::Value;
use std::collections::HashMap;
use std::sync::Mutex;
use std::time::Duration;
use tokio::time::Instant;

/// User-Agent MusicBrainz requires (application/version and a contact URL).
pub const USER_AGENT: &str = concat!(
    "Mesic/",
    env!("CARGO_PKG_VERSION"),
    " ( https://github.com/aka-nahal/mesic )"
);
/// Candidates shown for one lookup.
pub const MAX_CANDIDATES: usize = 5;
/// Largest cover image accepted from the Cover Art Archive.
const MAX_IMAGE: usize = 8 * 1024 * 1024;
const CACHE_TTL: Duration = Duration::from_secs(600);
const CACHE_MAX: usize = 300;
const MIN_INTERVAL: Duration = Duration::from_secs(1);

#[derive(Debug, Clone)]
pub struct MetaConfig {
    pub musicbrainz_url: String,
    pub coverart_url: String,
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
        }
    }
}

/// MusicBrainz / Cover Art Archive client state, held in `AppState`.
pub struct Client {
    cfg: Mutex<MetaConfig>,
    /// Time of the last MusicBrainz request; held across the wait so callers queue up.
    last: tokio::sync::Mutex<Option<Instant>>,
    cache: Mutex<HashMap<String, (std::time::Instant, Value)>>,
}

impl Default for Client {
    fn default() -> Self {
        Client {
            cfg: Mutex::new(MetaConfig::from_env()),
            last: tokio::sync::Mutex::new(None),
            cache: Mutex::default(),
        }
    }
}

/// What we know about a file, used to search MusicBrainz.
#[derive(Debug, Default, Clone, PartialEq)]
pub struct Query {
    pub title: String,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub duration_ms: Option<i64>,
}

/// One proposed set of tags (a recording on one release).
#[derive(Debug, Default, Clone, PartialEq)]
pub struct Candidate {
    pub recording_id: String,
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
    /// MusicBrainz search score (0-100).
    pub score: i64,
    /// Our ranking (score adjusted by duration and artist match).
    pub rank: f64,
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

impl Client {
    /// Replaces the service URLs (tests).
    pub fn set_config(&self, c: MetaConfig) {
        *self.cfg.lock().unwrap() = c;
        self.cache.lock().unwrap().clear();
    }

    pub fn config(&self) -> MetaConfig {
        self.cfg.lock().unwrap().clone()
    }

    /// Waits until at least one second has passed since the previous MusicBrainz request.
    /// Every caller goes through the same lock, so the limit is global.
    pub async fn throttle(&self) {
        let mut last = self.last.lock().await;
        if let Some(t) = *last {
            tokio::time::sleep_until(t + MIN_INTERVAL).await;
        }
        *last = Some(Instant::now());
    }

    async fn mb_get(&self, http: &reqwest::Client, path: &str) -> anyhow::Result<Value> {
        let url = format!("{}{path}", self.config().musicbrainz_url);
        if let Some((t, v)) = self.cache.lock().unwrap().get(&url) {
            if t.elapsed() < CACHE_TTL {
                return Ok(v.clone());
            }
        }
        // MusicBrainz answers 503 when it is overloaded or we went too fast: retry once.
        let mut attempt = 0;
        let res = loop {
            self.throttle().await;
            let res = http
                .get(&url)
                .header(reqwest::header::USER_AGENT, USER_AGENT)
                .header(reqwest::header::ACCEPT, "application/json")
                .timeout(Duration::from_secs(15))
                .send()
                .await?;
            match res.status().as_u16() {
                503 if attempt == 0 => {
                    attempt += 1;
                    tokio::time::sleep(Duration::from_secs(1)).await;
                }
                503 => anyhow::bail!("MusicBrainz is busy; try again in a moment"),
                404 => anyhow::bail!("not found on MusicBrainz"),
                _ => break res,
            }
        };
        let v: Value = res.error_for_status()?.json().await?;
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

    /// Recording search, ranked best first (at most [`MAX_CANDIDATES`]).
    pub async fn search_recordings(
        &self,
        http: &reqwest::Client,
        q: &Query,
    ) -> anyhow::Result<Vec<Candidate>> {
        let path = format!(
            "/ws/2/recording?query={}&fmt=json&limit=15",
            enc(&q.lucene())
        );
        Ok(parse_recordings(&self.mb_get(http, &path).await?, q))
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

    /// Front cover (500 px) of a release from the Cover Art Archive; `None` when it has none.
    /// Redirects (to the image host) are followed here, on the server.
    pub async fn front_cover(
        &self,
        http: &reqwest::Client,
        mbid: &str,
    ) -> anyhow::Result<Option<Vec<u8>>> {
        anyhow::ensure!(is_mbid(mbid), "invalid MusicBrainz id");
        let url = format!("{}/release/{mbid}/front-500", self.config().coverart_url);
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
        if r["status"].as_str() == Some("Official") {
            s += 20;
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
        // Earlier releases win ties (original album over reissues).
        s * 10_000 - year_of(&r["date"]).map(i64::from).unwrap_or(9999)
    })
}

/// Ranking bonus of the release a candidate would be tagged with.
fn release_quality(r: &Value) -> f64 {
    let mut q = 0.0;
    if r["status"].as_str() == Some("Official") {
        q += 2.0;
    }
    if r["release-group"]["primary-type"].as_str() == Some("Album") {
        q += 3.0;
    }
    if r["release-group"]["secondary-types"]
        .as_array()
        .is_some_and(|a| !a.is_empty())
    {
        q -= 6.0;
    }
    q
}

/// Parses a recording search response into ranked candidates.
pub fn parse_recordings(v: &Value, q: &Query) -> Vec<Candidate> {
    let empty = Vec::new();
    let recs = v["recordings"].as_array().unwrap_or(&empty);
    let mut out: Vec<Candidate> = recs
        .iter()
        .filter_map(|r| {
            let id = r["id"].as_str().filter(|s| is_mbid(s))?;
            let releases = r["releases"].as_array().unwrap_or(&empty);
            let rel = pick_release(releases, q.album.as_deref());
            let medium = rel.and_then(|r| r["media"].as_array()?.first());
            let track = medium.and_then(|m| m["track"].as_array()?.first());
            let mut c = Candidate {
                recording_id: id.to_string(),
                release_id: rel
                    .and_then(|r| r["id"].as_str())
                    .filter(|s| is_mbid(s))
                    .map(String::from),
                title: r["title"].as_str().unwrap_or_default().to_string(),
                artist: credit(&r["artist-credit"]),
                album: rel.and_then(|r| r["title"].as_str()).map(String::from),
                album_artist: rel
                    .map(|r| credit(&r["artist-credit"]))
                    .filter(|s| !s.is_empty()),
                year: rel
                    .and_then(|r| year_of(&r["date"]))
                    .or_else(|| year_of(&r["first-release-date"])),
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
                score: r["score"].as_i64().unwrap_or(0),
                rank: 0.0,
            };
            // Prefer the original album over compilations, live albums and singles.
            c.rank = rank(&c, q) + rel.map(release_quality).unwrap_or(0.0);
            Some(c)
        })
        .collect();
    out.sort_by(|a, b| b.rank.total_cmp(&a.rank));
    out.truncate(MAX_CANDIDATES);
    out
}

/// Search score adjusted by how close the length is to the file's duration and whether the
/// artist matches.
pub fn rank(c: &Candidate, q: &Query) -> f64 {
    let mut r = c.score as f64;
    if let (Some(a), Some(b)) = (c.length_ms, q.duration_ms.filter(|d| *d > 0)) {
        let diff = (a - b).abs() as f64 / 1000.0;
        r += if diff <= 3.0 { 15.0 } else { -diff.min(60.0) };
    }
    if let Some(a) = &q.artist {
        if norm(a) == norm(&c.artist) {
            r += 5.0;
        }
    }
    if q.title.is_empty() || similarity(&q.title, &c.title) >= 0.8 {
        r += 5.0;
    }
    r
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
