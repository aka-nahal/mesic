//! Pure scoring code: the in-memory library index, profile scoring, diverse picking and k-means.
//! Nothing here touches the database, so it runs inside `spawn_blocking` and in unit tests.
use super::Weights;
use mesic_core::Id;
use std::collections::{HashMap, HashSet};
use std::sync::OnceLock;
use std::time::Instant;

/// Length of a bliss feature vector (latest features version).
pub const DIM: usize = bliss_audio::NUMBER_FEATURES;
const NONE: u32 = u32::MAX;

/// Per-feature scale (sqrt of bliss' tuned feature weights) applied when loading vectors,
/// so a plain euclidean distance equals bliss' weighted distance.
fn scale() -> &'static [f32] {
    static S: OnceLock<Vec<f32>> = OnceLock::new();
    S.get_or_init(|| {
        let w = bliss_audio::FeaturesVersion::LATEST.feature_weights();
        let d: Vec<f32> = w.diag().iter().map(|v| v.max(0.0).sqrt()).collect();
        if d.len() == DIM {
            d
        } else {
            vec![1.0; DIM]
        }
    })
}

pub fn encode(v: &[f32]) -> Vec<u8> {
    v.iter().flat_map(|f| f.to_le_bytes()).collect()
}

pub fn decode(b: &[u8]) -> Option<Vec<f32>> {
    (b.len() == DIM * 4).then(|| {
        b.as_chunks::<4>()
            .0
            .iter()
            .map(|c| f32::from_le_bytes(*c))
            .collect()
    })
}

/// Compact column-wise view of the library (~60 bytes + 92 bytes of vector per track,
/// so ~15 MB for 100k tracks). Built lazily, shared through an `Arc`, dropped when idle.
pub struct Index {
    pub ids: Vec<Id>,
    pub artist: Vec<Id>,
    pub album: Vec<Id>,
    genre: Vec<u32>,
    year: Vec<i32>,
    vec_of: Vec<u32>,
    vecs: Vec<f32>,
    pos: HashMap<Id, u32>,
    genres: HashMap<String, u32>,
    pub fingerprint: (i64, i64, i64),
    pub built: Instant,
}

impl Index {
    pub fn new(fingerprint: (i64, i64, i64)) -> Self {
        Index {
            ids: vec![],
            artist: vec![],
            album: vec![],
            genre: vec![],
            year: vec![],
            vec_of: vec![],
            vecs: vec![],
            pos: HashMap::new(),
            genres: HashMap::new(),
            fingerprint,
            built: Instant::now(),
        }
    }

    pub fn push(
        &mut self,
        id: Id,
        artist: Id,
        album: Id,
        genre: Option<&str>,
        year: Option<i64>,
        blob: Option<&[u8]>,
    ) {
        let i = self.ids.len() as u32;
        self.pos.insert(id, i);
        self.ids.push(id);
        self.artist.push(artist);
        self.album.push(album);
        let g = match genre.map(|g| g.trim().to_lowercase()) {
            Some(g) if !g.is_empty() => {
                let n = self.genres.len() as u32;
                *self.genres.entry(g).or_insert(n)
            }
            _ => NONE,
        };
        self.genre.push(g);
        self.year.push(year.unwrap_or(0) as i32);
        match blob.and_then(decode) {
            Some(v) if v.iter().all(|x| x.is_finite()) => {
                self.vec_of.push((self.vecs.len() / DIM) as u32);
                self.vecs.extend(v.iter().zip(scale()).map(|(x, s)| x * s));
            }
            _ => self.vec_of.push(NONE),
        }
    }

    pub fn finish(&mut self) {
        self.vecs.shrink_to_fit();
        self.pos.shrink_to_fit();
        self.built = Instant::now();
    }

    pub fn len(&self) -> usize {
        self.ids.len()
    }

    pub fn is_empty(&self) -> bool {
        self.ids.is_empty()
    }

    pub fn idx(&self, id: Id) -> Option<usize> {
        self.pos.get(&id).map(|&i| i as usize)
    }

    pub fn vector(&self, i: usize) -> Option<&[f32]> {
        let o = self.vec_of[i];
        (o != NONE).then(|| &self.vecs[o as usize * DIM..(o as usize + 1) * DIM])
    }

    pub fn genre(&self, i: usize) -> Option<u32> {
        (self.genre[i] != NONE).then_some(self.genre[i])
    }

    pub fn analyzed(&self) -> usize {
        self.vecs.len() / DIM
    }
}

pub fn dist(a: &[f32], b: &[f32]) -> f32 {
    a.iter()
        .zip(b)
        .map(|(x, y)| (x - y) * (x - y))
        .sum::<f32>()
        .sqrt()
}

/// One user's listening signals.
#[derive(Default)]
pub struct Signals {
    pub plays: HashMap<Id, PlayStat>,
    pub likes: HashSet<Id>,
    /// Tracks played within 30 min of a seed by any user (co-listen counts).
    pub colisten: HashMap<Id, u32>,
}

#[derive(Default, Clone, Copy, Debug)]
pub struct PlayStat {
    /// Plays not skipped.
    pub full: u32,
    /// Skipped in the first 30 s.
    pub early_skips: u32,
    /// Skipped later.
    pub late_skips: u32,
}

impl PlayStat {
    /// Early-skipped more often than played through: never recommend it to this user.
    pub fn banned(&self) -> bool {
        self.early_skips > self.full
    }
}

#[derive(Clone, Copy, PartialEq)]
pub enum Mode {
    /// Familiar tracks allowed (radio, autoplay, smart shuffle).
    Radio,
    /// Only tracks played at most `max_plays` times, liked tracks excluded (mix fill, discover).
    Discover { max_plays: u32 },
}

/// What we are looking for: weighted seed tracks (index positions).
#[derive(Default, Clone)]
pub struct Profile {
    pub seeds: Vec<(usize, f32)>,
}

/// Scores every eligible track against `p`; returns (index, score), best first.
pub fn score(
    ix: &Index,
    p: &Profile,
    sig: &Signals,
    w: &Weights,
    mode: Mode,
    exclude: &HashSet<Id>,
) -> Vec<(usize, f32)> {
    let total: f32 = p.seeds.iter().map(|s| s.1).sum::<f32>().max(1e-6);
    let mut genre_w: HashMap<u32, f32> = HashMap::new();
    let mut artist_w: HashMap<Id, f32> = HashMap::new();
    let mut albums = HashSet::new();
    let mut years = HashSet::new();
    for &(i, wt) in &p.seeds {
        if let Some(g) = ix.genre(i) {
            *genre_w.entry(g).or_default() += wt / total;
        }
        *artist_w.entry(ix.artist[i]).or_default() += wt / total;
        albums.insert(ix.album[i]);
        if ix.year[i] > 0 {
            years.insert(ix.year[i]);
        }
    }
    // Strongest 32 seed vectors (min distance to any of them = "sounds like one of these").
    let mut sv: Vec<(f32, &[f32])> = p
        .seeds
        .iter()
        .filter_map(|&(i, wt)| ix.vector(i).map(|v| (wt, v)))
        .collect();
    sv.sort_by(|a, b| b.0.total_cmp(&a.0));
    sv.truncate(32);
    let co_max = sig.colisten.values().copied().max().unwrap_or(0) as f32;

    let mut cands: Vec<(usize, Option<f32>)> = Vec::new();
    for i in 0..ix.len() {
        let id = ix.ids[i];
        if exclude.contains(&id) {
            continue;
        }
        let ps = sig.plays.get(&id).copied().unwrap_or_default();
        if ps.banned() {
            continue;
        }
        if let Mode::Discover { max_plays } = mode {
            if ps.full > max_plays || sig.likes.contains(&id) {
                continue;
            }
        }
        let d = match ix.vector(i) {
            Some(v) if !sv.is_empty() => Some(
                sv.iter()
                    .map(|(_, s)| dist(v, s))
                    .fold(f32::INFINITY, f32::min),
            ),
            _ => None,
        };
        cands.push((i, d));
    }
    // Distances are turned into 0..1 relative to the median, so the blend does not depend on scale.
    let mut ds: Vec<f32> = cands.iter().filter_map(|c| c.1).collect();
    let median = if ds.is_empty() {
        1.0
    } else {
        let m = ds.len() / 2;
        *ds.select_nth_unstable_by(m, f32::total_cmp).1
    }
    .max(1e-4);

    let mut out: Vec<(usize, f32)> = cands
        .into_iter()
        .map(|(i, d)| {
            let id = ix.ids[i];
            let sound = match d {
                Some(d) => (-d / median).exp(),
                None if !sv.is_empty() => w.unanalyzed,
                None => 0.0,
            };
            let mut s = w.sound * sound;
            s += w.artist * artist_w.get(&ix.artist[i]).copied().unwrap_or(0.0);
            if let Some(g) = ix.genre(i) {
                s += w.genre * genre_w.get(&g).copied().unwrap_or(0.0);
            }
            if albums.contains(&ix.album[i]) {
                s += w.album;
            }
            if ix.year[i] > 0 {
                let near = years
                    .iter()
                    .map(|y| (ix.year[i] - y).abs())
                    .min()
                    .unwrap_or(i32::MAX);
                s += w.year * (1.0 - near as f32 / 10.0).max(0.0);
            }
            if co_max > 0.0 {
                let c = sig.colisten.get(&id).copied().unwrap_or(0) as f32;
                s += w.colisten * (1.0 + c).ln() / (1.0 + co_max).ln();
            }
            if sig.likes.contains(&id) {
                s += w.like;
            }
            let ps = sig.plays.get(&id).copied().unwrap_or_default();
            match mode {
                Mode::Radio => s += w.plays * ((1.0 + ps.full as f32).ln() / 3.0).min(1.0),
                Mode::Discover { .. } => s -= w.plays * ps.full as f32,
            }
            let n = (ps.full + ps.early_skips + ps.late_skips) as f32;
            if n > 0.0 {
                s -= w.skip * (ps.early_skips as f32 + 0.5 * ps.late_skips as f32) / n;
            }
            (i, s)
        })
        .collect();
    out.sort_by(|a, b| b.1.total_cmp(&a.1));
    out
}

/// Caps that keep a list varied.
pub struct Caps {
    pub per_artist: usize,
    pub per_album: usize,
    /// A different cap for one artist (artist radio).
    pub artist_override: Option<(Id, usize)>,
}

/// Picks up to `limit` tracks from `scored` (best first, plus `jitter` noise), honouring the caps
/// first and relaxing them only if the library is too small; then spreads same-artist neighbours.
pub fn pick(
    ix: &Index,
    mut scored: Vec<(usize, f32)>,
    limit: usize,
    caps: &Caps,
    jitter: f32,
    rng: &mut Rng,
) -> Vec<usize> {
    if jitter > 0.0 {
        for s in &mut scored {
            s.1 += rng.f32() * jitter;
        }
        scored.sort_by(|a, b| b.1.total_cmp(&a.1));
    }
    let mut out = Vec::with_capacity(limit);
    let mut taken = HashSet::new();
    let mut per_artist: HashMap<Id, usize> = HashMap::new();
    let mut per_album: HashMap<Id, usize> = HashMap::new();
    for &(i, _) in &scored {
        if out.len() >= limit {
            break;
        }
        let (a, al) = (ix.artist[i], ix.album[i]);
        let cap = match caps.artist_override {
            Some((id, c)) if id == a => c,
            _ => caps.per_artist,
        };
        if per_artist.get(&a).copied().unwrap_or(0) >= cap
            || per_album.get(&al).copied().unwrap_or(0) >= caps.per_album
        {
            continue;
        }
        *per_artist.entry(a).or_default() += 1;
        *per_album.entry(al).or_default() += 1;
        taken.insert(i);
        out.push(i);
    }
    for &(i, _) in &scored {
        if out.len() >= limit {
            break;
        }
        if taken.insert(i) {
            out.push(i);
        }
    }
    // Avoid the same artist twice in a row where a later track can be swapped in.
    for k in 1..out.len() {
        if ix.artist[out[k]] == ix.artist[out[k - 1]] {
            if let Some(j) =
                (k + 1..out.len()).find(|&j| ix.artist[out[j]] != ix.artist[out[k - 1]])
            {
                out.swap(k, j);
            }
        }
    }
    out
}

/// Small deterministic PRNG (xorshift64*), so mixes and k-means are reproducible per seed.
pub struct Rng(u64);

impl Rng {
    pub fn new(seed: u64) -> Self {
        Rng(seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1)
    }
    pub fn from_time() -> Self {
        let t = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default();
        Rng::new(t.as_nanos() as u64)
    }
    pub fn next_u64(&mut self) -> u64 {
        self.0 ^= self.0 >> 12;
        self.0 ^= self.0 << 25;
        self.0 ^= self.0 >> 27;
        self.0.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }
    pub fn f32(&mut self) -> f32 {
        (self.next_u64() >> 40) as f32 / (1u64 << 24) as f32
    }
    pub fn below(&mut self, n: usize) -> usize {
        (self.next_u64() % n.max(1) as u64) as usize
    }
    pub fn shuffle<T>(&mut self, v: &mut [T]) {
        for i in (1..v.len()).rev() {
            v.swap(i, self.below(i + 1));
        }
    }
}

/// k-means (k-means++ init, Lloyd iterations); returns the cluster of each point.
/// Deterministic for a given `seed`. `k` is clamped to the number of points.
pub fn kmeans(points: &[&[f32]], k: usize, iters: usize, seed: u64) -> Vec<usize> {
    let n = points.len();
    let k = k.min(n);
    if n == 0 || k == 0 {
        return vec![0; n];
    }
    let dim = points[0].len();
    let mut rng = Rng::new(seed);
    let mut centers: Vec<Vec<f32>> = vec![points[rng.below(n)].to_vec()];
    let mut d2 = vec![0f32; n];
    while centers.len() < k {
        for (i, p) in points.iter().enumerate() {
            d2[i] = centers
                .iter()
                .map(|c| dist(p, c).powi(2))
                .fold(f32::INFINITY, f32::min);
        }
        let sum: f32 = d2.iter().sum();
        let next = if sum <= 0.0 {
            rng.below(n)
        } else {
            let mut r = rng.f32() * sum;
            d2.iter()
                .position(|&d| {
                    r -= d;
                    r <= 0.0
                })
                .unwrap_or(n - 1)
        };
        centers.push(points[next].to_vec());
    }
    let mut assign = vec![usize::MAX; n];
    for _ in 0..iters {
        let mut changed = false;
        for (i, p) in points.iter().enumerate() {
            let best = (0..k)
                .min_by(|&a, &b| dist(p, &centers[a]).total_cmp(&dist(p, &centers[b])))
                .unwrap_or(0);
            if assign[i] != best {
                assign[i] = best;
                changed = true;
            }
        }
        if !changed {
            break;
        }
        let mut sums = vec![vec![0f32; dim]; k];
        let mut counts = vec![0usize; k];
        for (i, p) in points.iter().enumerate() {
            counts[assign[i]] += 1;
            for (s, x) in sums[assign[i]].iter_mut().zip(p.iter()) {
                *s += x;
            }
        }
        for c in 0..k {
            if counts[c] > 0 {
                centers[c] = sums[c].iter().map(|s| s / counts[c] as f32).collect();
            } else {
                // Empty cluster: move it to the point farthest from its center.
                let far = (0..n)
                    .max_by(|&a, &b| {
                        dist(points[a], &centers[assign[a]])
                            .total_cmp(&dist(points[b], &centers[assign[b]]))
                    })
                    .unwrap_or(0);
                centers[c] = points[far].to_vec();
            }
        }
    }
    assign
}
