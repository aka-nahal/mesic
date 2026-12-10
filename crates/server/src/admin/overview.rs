//! Overview pages: the dashboard, listening stats, the library scan page, and the live fragments
//! (scan progress, live activity, analysis progress) streamed to them over one SSE connection.
use super::{fmt_bytes, fmt_time, render, Admin, Ctx, FlashQ, OrFail, PageResult};
use crate::db::now;
use crate::state::AppState;
use crate::{recommend, scanner, transcode, update, ws};
use askama::Template;
use axum::extract::{Query, State};
use axum::http::HeaderMap;
use axum::response::sse::{Event, KeepAlive, Sse};
use axum::response::{IntoResponse, Response};
use mesic_core::{Id, ScanStatus};
use serde::Deserialize;
use std::convert::Infallible;
use std::sync::atomic::Ordering;
use std::time::Duration;

const DAY: i64 = 86_400;
const MONTHS: [&str; 12] = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
];
const WEEKDAYS: [&str; 7] = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];

// ---------- formatting ----------

/// 1234567 -> "1,234,567"
pub(crate) fn fmt_num(n: i64) -> String {
    let s = n.unsigned_abs().to_string();
    let mut out = String::with_capacity(s.len() + s.len() / 3 + 1);
    if n < 0 {
        out.push('-');
    }
    for (i, c) in s.chars().enumerate() {
        if i > 0 && (s.len() - i).is_multiple_of(3) {
            out.push(',');
        }
        out.push(c);
    }
    out
}

/// Relative time: "just now", "5 min ago", "3 h ago", "2 d ago", else the date.
pub(crate) fn fmt_ago(t: Option<i64>, now: i64) -> String {
    let Some(t) = t else { return "never".into() };
    match (now - t).max(0) {
        0..60 => "just now".into(),
        d @ 60..3600 => format!("{} min ago", d / 60),
        d @ 3600..DAY => format!("{} h ago", d / 3600),
        d @ DAY..2_592_000 => format!("{} d ago", d / DAY),
        _ => day_label(t.div_euclid(DAY), true),
    }
}

/// Listening time: "45 min", "12.5 h", "340 h".
pub(crate) fn fmt_listen(ms: i64) -> String {
    let min = ms.max(0) / 60_000;
    match min {
        0..60 => format!("{min} min"),
        60..6000 => format!("{:.1} h", min as f64 / 60.0),
        _ => format!("{} h", fmt_num(min / 60)),
    }
}

/// Unix day -> "10 Dec" (or "10 Dec 2026").
fn day_label(day: i64, year: bool) -> String {
    let s = fmt_time(Some(day * DAY));
    let m: usize = s[5..7].parse().unwrap_or(1);
    let d = s[8..10].trim_start_matches('0');
    if year {
        format!("{d} {} {}", MONTHS[m - 1], &s[..4])
    } else {
        format!("{d} {}", MONTHS[m - 1])
    }
}

/// First letter, upper-cased (avatars).
fn initial(name: &str) -> String {
    name.chars()
        .next()
        .map_or_else(String::new, |c| c.to_uppercase().collect())
}

fn weekday(day: i64) -> &'static str {
    WEEKDAYS[(day + 4).rem_euclid(7) as usize]
}

/// `n` as a whole percentage of `total` (0 when total is 0).
fn pct(n: i64, total: i64) -> i64 {
    if total <= 0 {
        0
    } else {
        (n * 100 / total).clamp(0, 100)
    }
}

// ---------- small view models ----------

/// Change against the previous period, e.g. "+12%".
pub(crate) struct Trend {
    pub text: String,
    /// "pos" / "neg" / "" (unchanged).
    pub class: &'static str,
}

fn trend(cur: i64, prev: i64) -> Option<Trend> {
    match (cur, prev) {
        (0, 0) => None,
        (_, 0) => Some(Trend {
            text: "new".into(),
            class: "pos",
        }),
        _ => {
            let p = (cur - prev) * 100 / prev;
            Some(Trend {
                text: if p == 0 {
                    "±0%".into()
                } else {
                    format!("{p:+}%")
                },
                class: match p {
                    1.. => "pos",
                    0 => "",
                    _ => "neg",
                },
            })
        }
    }
}

/// A stat tile.
pub(crate) struct Tile {
    pub label: &'static str,
    pub icon: &'static str,
    pub value: String,
    pub sub: String,
    pub href: &'static str,
    pub trend: Option<Trend>,
    pub accent: bool,
}

/// One bar of a ranked list (formats, genres, top tracks…).
pub(crate) struct Share {
    pub name: String,
    pub sub: String,
    pub href: String,
    pub count: String,
    /// Bar length, 0-100.
    pub pct: i64,
}

/// Plain SVG bar chart: bars in a 100-high viewBox stretched to the box, labels in HTML.
pub(crate) struct Chart {
    pub bars: Vec<Bar>,
    /// viewBox width (10 units per bar).
    pub w: usize,
    /// Value at the top grid line.
    pub max: String,
    /// X axis labels, one cell per bar ("" for most).
    pub ticks: Vec<String>,
    /// (label, value) for the screen-reader table.
    pub rows: Vec<(String, String)>,
    pub total: i64,
    pub summary: String,
}

pub(crate) struct Bar {
    pub x: String,
    pub y: String,
    pub h: String,
    pub tip: String,
    pub class: &'static str,
}

/// A round axis maximum just above `v` (at least 4): 4, 6, 8, 10, 12, 15, 20, 25, 30, 40, 50, 60, 80, 100, 120…
fn nice_max(v: i64) -> i64 {
    if v <= 10 {
        return (v.max(4) + 1) / 2 * 2;
    }
    let mut m = 1;
    while m * 100 < v {
        m *= 10;
    }
    [10, 12, 15, 20, 25, 30, 40, 50, 60, 80, 100]
        .into_iter()
        .map(|k| k * m)
        .find(|n| *n >= v)
        .unwrap_or(v)
}

/// `points`: (tooltip label, axis tick or "", value, highlighted).
fn chart(points: Vec<(String, String, i64, bool)>, unit: &str, what: &str) -> Chart {
    let peak = points.iter().map(|p| p.2).max().unwrap_or(0);
    let max = nice_max(peak);
    let total: i64 = points.iter().map(|p| p.2).sum();
    let unit_of = |n: i64| {
        if n == 1 {
            unit.to_string()
        } else {
            format!("{unit}s")
        }
    };
    let bars = points
        .iter()
        .enumerate()
        .map(|(i, (label, _, v, cur))| {
            let h = if *v > 0 {
                (*v as f64 * 100.0 / max as f64).max(2.5)
            } else {
                1.0
            };
            Bar {
                x: format!("{}", i * 10 + 2),
                y: format!("{:.2}", 100.0 - h),
                h: format!("{h:.2}"),
                tip: format!("{label}: {} {}", fmt_num(*v), unit_of(*v)),
                class: match (*v, *cur) {
                    (0, _) => "z",
                    (_, true) => "cur",
                    _ => "",
                },
            }
        })
        .collect();
    let best = points.iter().max_by_key(|p| p.2).filter(|p| p.2 > 0);
    Chart {
        w: points.len() * 10,
        max: fmt_num(max),
        ticks: points.iter().map(|p| p.1.clone()).collect(),
        rows: points.iter().map(|p| (p.0.clone(), fmt_num(p.2))).collect(),
        total,
        summary: match best {
            Some(b) => format!(
                "{what}: {} {} in total, most on {} ({}).",
                fmt_num(total),
                unit_of(total),
                b.0,
                fmt_num(b.2)
            ),
            None => format!("{what}: none yet."),
        },
        bars,
    }
}

/// Plays per day for the `days` days up to today (UTC).
async fn plays_per_day(st: &AppState, days: i64, now: i64) -> sqlx::Result<Chart> {
    let today = now.div_euclid(DAY);
    let first = today - days + 1;
    let rows: Vec<(i64, i64)> = sqlx::query_as(
        "SELECT played_at / 86400 AS d, COUNT(*) FROM plays WHERE played_at >= ? GROUP BY d",
    )
    .bind(first * DAY)
    .fetch_all(&st.db)
    .await?;
    let every = match days {
        ..=8 => 1,
        9..=16 => 2,
        17..=31 => 5,
        _ => 14,
    };
    let points = (first..=today)
        .map(|d| {
            let n = rows.iter().find(|r| r.0 == d).map_or(0, |r| r.1);
            let tick = if (today - d) % every == 0 {
                if days <= 8 {
                    weekday(d).to_string()
                } else {
                    day_label(d, false)
                }
            } else {
                String::new()
            };
            (
                format!("{} {}", weekday(d), day_label(d, false)),
                tick,
                n,
                d == today,
            )
        })
        .collect();
    Ok(chart(points, "play", "Plays per day"))
}

/// Plays per week for the last 52 weeks (the last bucket ends today).
async fn plays_per_week(st: &AppState, now: i64) -> sqlx::Result<Chart> {
    let today = now.div_euclid(DAY);
    let origin = (today + 1 - 52 * 7) * DAY;
    let rows: Vec<(i64, i64)> = sqlx::query_as(
        "SELECT (played_at - ?1) / 604800 AS w, COUNT(*) FROM plays WHERE played_at >= ?1 GROUP BY w",
    )
    .bind(origin)
    .fetch_all(&st.db)
    .await?;
    let points = (0..52)
        .map(|w| {
            let start = origin / DAY + w * 7;
            let n = rows.iter().find(|r| r.0 == w).map_or(0, |r| r.1);
            let tick = if (51 - w) % 8 == 0 {
                day_label(start, false)
            } else {
                String::new()
            };
            (
                format!("Week of {}", day_label(start, true)),
                tick,
                n,
                w == 51,
            )
        })
        .collect();
    Ok(chart(points, "play", "Plays per week"))
}

// ---------- scan ----------

pub(crate) struct ScanView {
    pub running: bool,
    pub scanned: u64,
    pub total: u64,
    pub added: u64,
    pub updated: u64,
    pub removed: u64,
    pub percent: u64,
    pub last: String,
    /// "5 min ago"
    pub last_ago: String,
}

impl From<ScanStatus> for ScanView {
    fn from(s: ScanStatus) -> Self {
        ScanView {
            running: s.running,
            scanned: s.scanned,
            total: s.total,
            added: s.added,
            updated: s.updated,
            removed: s.removed,
            percent: (s.scanned * 100)
                .checked_div(s.total)
                .map_or(if s.running { 0 } else { 100 }, |p| p.min(100)),
            last: fmt_time(s.last_finished),
            last_ago: fmt_ago(s.last_finished, now()),
        }
    }
}

#[derive(Template)]
#[template(path = "admin/scan_status.html")]
struct ScanFragment {
    scan: ScanView,
}

pub(crate) struct RootRow {
    pub path: String,
    pub ok: bool,
    pub uploads: bool,
    pub tracks: String,
    pub size: String,
}

pub(crate) struct SkippedRow {
    pub path: String,
    pub size: String,
}

pub(crate) struct NewTrack {
    pub id: Id,
    pub title: String,
    pub artist: String,
    pub format: String,
    pub when: String,
    pub when_full: String,
}

#[derive(Template)]
#[template(path = "admin/scan.html")]
struct ScanPage {
    c: Ctx,
    scan: ScanView,
    roots: Vec<RootRow>,
    /// A scan root is not a directory (volume not mounted?).
    missing: bool,
    tracks: String,
    size: String,
    hours: String,
    skipped: Vec<SkippedRow>,
    skipped_total: i64,
    recent: Vec<NewTrack>,
}

/// Path relative to the first scan root that contains it.
fn short_path(st: &AppState, p: &str) -> String {
    st.config
        .scan_roots()
        .iter()
        .find_map(|r| {
            std::path::Path::new(p)
                .strip_prefix(r)
                .ok()
                .map(|x| x.to_string_lossy().into_owned())
        })
        .unwrap_or_else(|| p.to_string())
}

async fn recent_tracks(st: &AppState, limit: i64) -> sqlx::Result<Vec<NewTrack>> {
    let t = now();
    let rows: Vec<(Id, String, String, Option<String>, i64)> = sqlx::query_as(
        "SELECT t.id, t.title, ar.name, t.format, t.added_at FROM tracks t \
         JOIN artists ar ON ar.id = t.artist_id ORDER BY t.added_at DESC, t.id DESC LIMIT ?",
    )
    .bind(limit)
    .fetch_all(&st.db)
    .await?;
    Ok(rows
        .into_iter()
        .map(|(id, title, artist, format, at)| NewTrack {
            id,
            title,
            artist,
            format: format.unwrap_or_default().to_uppercase(),
            when: fmt_ago(Some(at), t),
            when_full: fmt_time(Some(at)),
        })
        .collect())
}

pub(crate) async fn scan_page(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> PageResult {
    let uploads = st.config.uploads_dir();
    let mut roots = Vec::new();
    for r in st.config.scan_roots() {
        let path = r.to_string_lossy().into_owned();
        let prefix = format!("{}/", path.trim_end_matches('/'));
        let (n, bytes): (i64, i64) = sqlx::query_as(
            "SELECT COUNT(*), COALESCE(SUM(size), 0) FROM tracks WHERE substr(path, 1, length(?1)) = ?1",
        )
        .bind(&prefix)
        .fetch_one(&st.db)
        .await
        .or_fail()?;
        roots.push(RootRow {
            ok: r.is_dir(),
            uploads: r == uploads,
            tracks: fmt_num(n),
            size: fmt_bytes(bytes),
            path,
        });
    }
    let (tracks, bytes, ms): (i64, i64, i64) = sqlx::query_as(
        "SELECT COUNT(*), COALESCE(SUM(size), 0), COALESCE(SUM(duration_ms), 0) FROM tracks",
    )
    .fetch_one(&st.db)
    .await
    .or_fail()?;
    let skipped_total: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM scan_skipped")
        .fetch_one(&st.db)
        .await
        .or_fail()?;
    let skipped: Vec<(String, i64)> =
        sqlx::query_as("SELECT path, size FROM scan_skipped ORDER BY path LIMIT 50")
            .fetch_all(&st.db)
            .await
            .or_fail()?;
    Ok(render(&ScanPage {
        c: Ctx::new(&st, &a, "scan", &f),
        scan: ScanView::from(st.scan_status()),
        missing: roots.iter().any(|r| !r.ok),
        roots,
        tracks: fmt_num(tracks),
        size: fmt_bytes(bytes),
        hours: fmt_listen(ms),
        skipped: skipped
            .into_iter()
            .map(|(p, size)| SkippedRow {
                path: short_path(&st, &p),
                size: fmt_bytes(size),
            })
            .collect(),
        skipped_total,
        recent: recent_tracks(&st, 8).await.or_fail()?,
    }))
}

pub(crate) async fn start_scan(State(st): State<AppState>, a: Admin) -> Response {
    tracing::info!("scan started by {}", a.0.username);
    scanner::trigger_scan(&st).await;
    super::flash(&st, "/admin/scan", "Scan started.")
}

// ---------- live fragments (SSE) ----------

/// Audio analysis progress (analysis page, dashboard).
pub(crate) struct AnalysisView {
    pub paused: bool,
    pub analyzed: u64,
    pub total: u64,
    pub failed: u64,
    pub remaining: u64,
    pub percent: u64,
    pub workers: u32,
    /// "Analysing", "Paused", "Up to date", "No tracks"
    pub state: &'static str,
    /// badge tone: live / warn / ok / ""
    pub tone: &'static str,
}

impl AnalysisView {
    pub(crate) fn load(st: &AppState) -> Self {
        let s = recommend::status(st);
        let done = s.analyzed + s.failed;
        let remaining = s.total.saturating_sub(done);
        let (state, tone) = if s.paused {
            ("Paused", "warn")
        } else if s.total == 0 {
            ("No tracks", "")
        } else if remaining == 0 && !s.running {
            ("Up to date", "ok")
        } else {
            ("Analysing", "live")
        };
        AnalysisView {
            paused: s.paused,
            analyzed: s.analyzed,
            total: s.total,
            failed: s.failed,
            remaining,
            percent: (done * 100)
                .checked_div(s.total)
                .map_or(100, |p| p.min(100)),
            workers: s.workers,
            state,
            tone,
        }
    }
}

#[derive(Template)]
#[template(path = "admin/_analysis_status.html")]
pub(crate) struct AnalysisFragment {
    pub an: AnalysisView,
}

/// Live numbers for the dashboard (atomics and in-memory state only: re-rendered every 500 ms).
pub(crate) struct Pulse {
    pub streams: usize,
    pub groups: usize,
    pub listeners: usize,
    pub transcode_paused: bool,
    pub an: AnalysisView,
}

impl Pulse {
    fn load(st: &AppState) -> Self {
        let sessions = ws::list_sessions(&st.hub);
        Pulse {
            streams: st.active_streams.load(Ordering::Relaxed),
            groups: sessions.len(),
            listeners: sessions.iter().map(|s| s.member_count).sum(),
            transcode_paused: st.transcode.paused.load(Ordering::Relaxed),
            an: AnalysisView::load(st),
        }
    }
}

#[derive(Template)]
#[template(path = "admin/_live.html")]
struct PulseFragment {
    p: Pulse,
}

/// (SSE event name, rendered fragment) for every live region.
fn live_fragments(st: &AppState) -> [(&'static str, String); 3] {
    let clean = |s: askama::Result<String>| s.unwrap_or_default().replace('\r', "");
    [
        (
            "status",
            clean(
                ScanFragment {
                    scan: ScanView::from(st.scan_status()),
                }
                .render(),
            ),
        ),
        (
            "pulse",
            clean(PulseFragment { p: Pulse::load(st) }.render()),
        ),
        (
            "analysis",
            clean(
                AnalysisFragment {
                    an: AnalysisView::load(st),
                }
                .render(),
            ),
        ),
    ]
}

/// How often an open event stream re-checks the admin session (sooner after a revocation).
const SSE_AUTH_RECHECK: Duration = Duration::from_secs(5);

/// Whether the admin session with this token hash is still valid (not signed out, not expired,
/// account not suspended and still an admin).
async fn admin_session_valid(st: &AppState, token_hash: &str) -> bool {
    sqlx::query_scalar::<_, i64>(
        "SELECT 1 FROM sessions s JOIN users u ON u.id = s.user_id \
         WHERE s.token_hash = ? AND s.kind = 'admin' AND s.expires_at > ? AND u.disabled = 0 \
         AND u.role = 'admin'",
    )
    .bind(token_hash)
    .bind(now())
    .fetch_optional(&st.db)
    .await
    .ok()
    .flatten()
    .is_some()
}

/// State of one event stream: last fragment sent per region, and the session re-check.
struct SseState {
    st: AppState,
    last: [Option<String>; 3],
    token_hash: String,
    epoch: u64,
    checked: std::time::Instant,
}

/// Server-sent events: each live fragment (`status` = scan progress, `pulse` = dashboard live
/// numbers, `analysis` = analysis progress), re-sent whenever it changes (checked every 500 ms).
/// The admin session is re-checked while the stream is open (every few seconds, and at once
/// after a sign-out / suspension); the stream ends when it is no longer valid.
pub(crate) async fn scan_events(
    State(st): State<AppState>,
    _a: Admin,
    headers: HeaderMap,
) -> Response {
    let token_hash = crate::auth::session_token(&headers)
        .map(|t| crate::auth::sha256_hex(&t))
        .unwrap_or_default();
    let init = SseState {
        epoch: st.auth_epoch.load(Ordering::Relaxed),
        st,
        last: [None, None, None],
        token_hash,
        checked: std::time::Instant::now(),
    };
    let stream = futures_util::stream::unfold(init, |mut s: SseState| async move {
        loop {
            let epoch = s.st.auth_epoch.load(Ordering::Relaxed);
            if epoch != s.epoch || s.checked.elapsed() >= SSE_AUTH_RECHECK {
                if !admin_session_valid(&s.st, &s.token_hash).await {
                    return None;
                }
                s.epoch = epoch;
                s.checked = std::time::Instant::now();
            }
            for (i, (name, html)) in live_fragments(&s.st).into_iter().enumerate() {
                if s.last[i].as_deref() != Some(html.as_str()) {
                    let ev = Event::default().event(name).data(html.clone());
                    s.last[i] = Some(html);
                    return Some((Ok::<_, Infallible>(ev), s));
                }
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
    });
    Sse::new(stream)
        .keep_alive(KeepAlive::default())
        .into_response()
}

// ---------- dashboard ----------

/// Update banner / last deploy result on the dashboard.
pub(crate) struct UpdateView {
    pub current: &'static str,
    /// (version, release page URL) when a newer release exists.
    pub available: Option<(String, String)>,
    pub webhook: bool,
    /// (when, version, ok, message) of the last deploy trigger.
    pub last: Option<(String, String, bool, String)>,
}

impl UpdateView {
    pub(crate) async fn load(st: &AppState) -> Self {
        UpdateView {
            current: update::VERSION,
            available: update::available(st).await.map(|r| (r.version, r.url)),
            webhook: update::webhook_configured(st).await,
            last: update::last_deploy(st)
                .await
                .map(|d| (fmt_time(Some(d.at)), d.version, d.ok, d.message)),
        }
    }
}

/// Free/total bytes of the filesystem holding `path`.
fn disk_space(path: &std::path::Path) -> Option<(u64, u64)> {
    use std::os::unix::ffi::OsStrExt;
    let c = std::ffi::CString::new(path.as_os_str().as_bytes()).ok()?;
    let mut s: libc::statvfs = unsafe { std::mem::zeroed() };
    // SAFETY: valid NUL-terminated path and a properly sized out struct.
    if unsafe { libc::statvfs(c.as_ptr(), &mut s) } != 0 {
        return None;
    }
    let f = s.f_frsize as u64;
    Some((s.f_bavail as u64 * f, s.f_blocks as u64 * f))
}

pub(crate) struct RecentPlay {
    pub initial: String,
    pub user_id: Id,
    pub user: String,
    pub track_id: Id,
    pub title: String,
    pub artist: String,
    pub when: String,
    pub when_full: String,
    pub skipped: bool,
}

pub(crate) struct NewAlbum {
    pub id: Id,
    pub title: String,
    pub artist: String,
    pub cover: Option<String>,
    pub tracks: i64,
    pub when: String,
}

/// A segment of the storage bar (and its legend row).
pub(crate) struct Store {
    pub label: &'static str,
    pub value: String,
    pub sub: String,
    /// Share of the disk in percent ("12.50").
    pub w: String,
    /// Segment colour: lib / cache / other / free.
    pub tone: &'static str,
}

#[derive(Template)]
#[template(path = "admin/dashboard.html")]
struct Dashboard {
    c: Ctx,
    checklist: Option<Vec<super::setup::CheckItem>>,
    checklist_done: usize,
    checklist_pct: i64,
    tiles: Vec<Tile>,
    activity: Chart,
    recent: Vec<RecentPlay>,
    albums: Vec<NewAlbum>,
    formats: Vec<Share>,
    genres: Vec<Share>,
    untagged: i64,
    storage: Vec<Store>,
    /// Used share of the data disk (None when unknown).
    disk: Option<(i64, String)>,
    data_dir: String,
    scan: ScanView,
    p: Pulse,
    update: UpdateView,
}

pub(crate) async fn dashboard(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> PageResult {
    let db = &st.db;
    let t = now();
    let (tracks, albums, artists, users, playlists): (i64, i64, i64, i64, i64) = sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM tracks), (SELECT COUNT(*) FROM albums), (SELECT COUNT(*) FROM artists), \
         (SELECT COUNT(*) FROM users), (SELECT COUNT(*) FROM playlists)",
    )
    .fetch_one(db)
    .await
    .or_fail()?;
    let uploads = format!("{}/", st.config.uploads_dir().to_string_lossy());
    let (lib_bytes, up_bytes, dur_ms): (i64, i64, i64) = sqlx::query_as(
        "SELECT COALESCE(SUM(size), 0), \
         COALESCE(SUM(CASE WHEN substr(path, 1, length(?1)) = ?1 THEN size END), 0), \
         COALESCE(SUM(duration_ms), 0) FROM tracks",
    )
    .bind(uploads)
    .fetch_one(db)
    .await
    .or_fail()?;
    let cache = transcode::cache_size(&st)
        .await
        .map_err(|e| super::fail(format!("{e:?}")))?;
    let pending = transcode::pending(&st).await.unwrap_or(0);
    let (plays_24h, plays_prev, listeners_7d, added_7d): (i64, i64, i64, i64) = sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM plays WHERE played_at > ?1), \
         (SELECT COUNT(*) FROM plays WHERE played_at > ?2 AND played_at <= ?1), \
         (SELECT COUNT(DISTINCT user_id) FROM plays WHERE played_at > ?3), \
         (SELECT COUNT(*) FROM tracks WHERE added_at > ?3)",
    )
    .bind(t - DAY)
    .bind(t - 2 * DAY)
    .bind(t - 7 * DAY)
    .fetch_one(db)
    .await
    .or_fail()?;

    let tiles = vec![
        Tile {
            label: "Tracks",
            icon: "note",
            value: fmt_num(tracks),
            sub: format!("{} of music", fmt_listen(dur_ms)),
            href: "/admin/library",
            trend: (added_7d > 0).then(|| Trend {
                text: format!("+{} this week", fmt_num(added_7d)),
                class: "pos",
            }),
            accent: true,
        },
        Tile {
            label: "Albums",
            icon: "album",
            value: fmt_num(albums),
            sub: format!("{} artists", fmt_num(artists)),
            href: "/admin/library",
            trend: None,
            accent: false,
        },
        Tile {
            label: "Listeners",
            icon: "users",
            value: fmt_num(users),
            sub: format!(
                "{} active this week · {} playlists",
                fmt_num(listeners_7d),
                fmt_num(playlists)
            ),
            href: "/admin/users",
            trend: None,
            accent: false,
        },
        Tile {
            label: "Plays, 24 h",
            icon: "play",
            value: fmt_num(plays_24h),
            sub: "vs the day before".into(),
            href: "/admin/stats",
            trend: trend(plays_24h, plays_prev),
            accent: false,
        },
    ];

    let recent: Vec<(i64, bool, Id, String, Id, String, String)> = sqlx::query_as(
        "SELECT p.played_at, p.skipped, u.id, u.username, t.id, t.title, ar.name FROM plays p \
         JOIN users u ON u.id = p.user_id JOIN tracks t ON t.id = p.track_id \
         JOIN artists ar ON ar.id = t.artist_id ORDER BY p.played_at DESC, p.id DESC LIMIT 8",
    )
    .fetch_all(db)
    .await
    .or_fail()?;
    let recent = recent
        .into_iter()
        .map(
            |(at, skipped, user_id, user, track_id, title, artist)| RecentPlay {
                initial: initial(&user),
                user_id,
                user,
                track_id,
                title,
                artist,
                when: fmt_ago(Some(at), t),
                when_full: fmt_time(Some(at)),
                skipped,
            },
        )
        .collect();

    let new_albums: Vec<(Id, String, String, Option<String>, i64, i64)> = sqlx::query_as(
        "SELECT al.id, al.title, ar.name, al.cover_id, al.added_at, \
         (SELECT COUNT(*) FROM tracks t WHERE t.album_id = al.id) AS n \
         FROM albums al JOIN artists ar ON ar.id = al.artist_id WHERE n > 0 \
         ORDER BY al.added_at DESC, al.id DESC LIMIT 6",
    )
    .fetch_all(db)
    .await
    .or_fail()?;
    let albums_view = new_albums
        .into_iter()
        .map(|(id, title, artist, cover, at, n)| NewAlbum {
            id,
            title,
            artist,
            cover,
            tracks: n,
            when: fmt_ago(Some(at), t),
        })
        .collect();

    let fmts: Vec<(String, i64, i64)> = sqlx::query_as(
        "SELECT COALESCE(NULLIF(UPPER(format), ''), 'Unknown') AS f, COUNT(*), COALESCE(SUM(size), 0) \
         FROM tracks GROUP BY f ORDER BY 2 DESC, f",
    )
    .fetch_all(db)
    .await
    .or_fail()?;
    let formats = fmts
        .into_iter()
        .map(|(name, n, bytes)| Share {
            sub: fmt_bytes(bytes),
            href: String::new(),
            count: format!("{} · {}%", fmt_num(n), pct(n, tracks)),
            pct: pct(n, tracks),
            name,
        })
        .collect();
    let gen: Vec<(String, i64)> = sqlx::query_as(
        "SELECT MIN(genre), COUNT(*) FROM tracks WHERE TRIM(COALESCE(genre, '')) <> '' \
         GROUP BY genre COLLATE NOCASE ORDER BY 2 DESC, 1 LIMIT 6",
    )
    .fetch_all(db)
    .await
    .or_fail()?;
    let untagged: i64 =
        sqlx::query_scalar("SELECT COUNT(*) FROM tracks WHERE TRIM(COALESCE(genre, '')) = ''")
            .fetch_one(db)
            .await
            .or_fail()?;
    let top_genre = gen.first().map_or(0, |g| g.1);
    let genres = gen
        .into_iter()
        .map(|(name, n)| Share {
            sub: String::new(),
            href: String::new(),
            count: fmt_num(n),
            pct: pct(n, top_genre),
            name,
        })
        .collect();

    // Storage: one stacked bar for the disk holding DATA_DIR (library only when it shares it).
    let disk = disk_space(&st.config.data_dir);
    let same_disk = {
        use std::os::unix::fs::MetadataExt;
        let dev = |p: &std::path::Path| std::fs::metadata(p).map(|m| m.dev()).ok();
        dev(&st.config.data_dir).is_some() && dev(&st.config.data_dir) == dev(&st.config.music_dir)
    };
    let (free, total) = disk.map_or((0, 0), |(f, t)| (f as i64, t as i64));
    let used = (total - free).max(0);
    let lib_on_disk = if same_disk { lib_bytes } else { up_bytes };
    let share = |n: i64| -> String {
        if total <= 0 || n <= 0 {
            "0".into()
        } else {
            format!("{:.2}", n as f64 * 100.0 / total as f64)
        }
    };
    let storage = vec![
        Store {
            label: "Music library",
            value: fmt_bytes(lib_bytes),
            sub: if same_disk {
                format!("{} uploaded here", fmt_bytes(up_bytes))
            } else {
                format!(
                    "music folder on another disk · {} uploaded",
                    fmt_bytes(up_bytes)
                )
            },
            w: share(lib_on_disk),
            tone: "lib",
        },
        Store {
            label: "Transcode cache",
            value: fmt_bytes(cache),
            sub: if pending > 0 {
                format!("{} tracks waiting", fmt_num(pending))
            } else {
                "everything transcoded".into()
            },
            w: share(cache),
            tone: "cache",
        },
        Store {
            label: "Other files",
            value: fmt_bytes((used - lib_on_disk - cache).max(0)),
            sub: String::new(),
            w: share((used - lib_on_disk - cache).max(0)),
            tone: "other",
        },
        Store {
            label: "Free",
            value: fmt_bytes(free),
            sub: String::new(),
            w: String::new(),
            tone: "free",
        },
    ];
    let disk_pct = pct(used, total);

    let checklist = super::setup::checklist(&st, &a).await?;
    Ok(render(&Dashboard {
        c: Ctx::new(&st, &a, "dashboard", &f),
        checklist_done: checklist
            .as_ref()
            .map_or(0, |c| c.iter().filter(|i| i.done).count()),
        checklist_pct: checklist.as_ref().map_or(0, |c| {
            pct(c.iter().filter(|i| i.done).count() as i64, c.len() as i64)
        }),
        checklist,
        tiles,
        activity: plays_per_day(&st, 14, t).await.or_fail()?,
        recent,
        albums: albums_view,
        formats,
        genres,
        untagged,
        storage,
        disk: disk.map(|_| {
            (
                disk_pct,
                format!("{} free of {}", fmt_bytes(free), fmt_bytes(total)),
            )
        }),
        data_dir: st.config.data_dir.to_string_lossy().into_owned(),
        scan: ScanView::from(st.scan_status()),
        p: Pulse::load(&st),
        update: UpdateView::load(&st).await,
    }))
}

// ---------- listening stats ----------

#[derive(Deserialize, Default)]
pub(crate) struct StatsQ {
    range: Option<String>,
}

/// (key, button label, description, days)
const RANGES: &[(&str, &str, &str, i64)] = &[
    ("7d", "7 days", "the last 7 days", 7),
    ("30d", "30 days", "the last 30 days", 30),
    ("90d", "90 days", "the last 90 days", 90),
    ("1y", "1 year", "the last 12 months", 364),
];

pub(crate) struct Listener {
    pub initial: String,
    pub id: Id,
    pub username: String,
    pub plays: String,
    pub time: String,
    pub skip_pct: i64,
    pub share: i64,
    pub top: String,
    pub last: String,
    pub last_full: String,
    pub idle: bool,
}

#[derive(Template)]
#[template(path = "admin/stats.html")]
struct StatsPage {
    c: Ctx,
    range: &'static str,
    ranges: &'static [(&'static str, &'static str, &'static str, i64)],
    period: &'static str,
    any: bool,
    tiles: Vec<Tile>,
    chart: Chart,
    hours: Chart,
    top_tracks: Vec<Share>,
    top_artists: Vec<Share>,
    rows: Vec<Listener>,
}

pub(crate) async fn stats(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
    Query(q): Query<StatsQ>,
) -> PageResult {
    let db = &st.db;
    let t = now();
    let &(range, _, period, days) = RANGES
        .iter()
        .find(|r| Some(r.0) == q.range.as_deref())
        .unwrap_or(&RANGES[1]);
    let from = (t.div_euclid(DAY) - days + 1) * DAY;
    let prev_from = from - days * DAY;

    let (plays, ms, skips, listeners, distinct): (i64, i64, i64, i64, i64) = sqlx::query_as(
        "SELECT COUNT(*), COALESCE(SUM(listened_ms), 0), COALESCE(SUM(skipped), 0), \
         COUNT(DISTINCT user_id), COUNT(DISTINCT track_id) FROM plays WHERE played_at >= ?",
    )
    .bind(from)
    .fetch_one(db)
    .await
    .or_fail()?;
    let (prev_plays, prev_ms, prev_listeners): (i64, i64, i64) = sqlx::query_as(
        "SELECT COUNT(*), COALESCE(SUM(listened_ms), 0), COUNT(DISTINCT user_id) FROM plays \
         WHERE played_at >= ? AND played_at < ?",
    )
    .bind(prev_from)
    .bind(from)
    .fetch_one(db)
    .await
    .or_fail()?;
    let (users, tracks, ever): (i64, i64, i64) = sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM users), (SELECT COUNT(*) FROM tracks), (SELECT COUNT(*) FROM plays)",
    )
    .fetch_one(db)
    .await
    .or_fail()?;

    let tiles = vec![
        Tile {
            label: "Plays",
            icon: "play",
            value: fmt_num(plays),
            sub: format!("{} skipped", fmt_num(skips)),
            href: "",
            trend: trend(plays, prev_plays),
            accent: true,
        },
        Tile {
            label: "Listening time",
            icon: "clock",
            value: fmt_listen(ms),
            sub: if plays > 0 {
                format!("{} per play", super::fmt_dur(ms / plays))
            } else {
                "nothing played".into()
            },
            href: "",
            trend: trend(ms / 60_000, prev_ms / 60_000),
            accent: false,
        },
        Tile {
            label: "Active listeners",
            icon: "users",
            value: fmt_num(listeners),
            sub: format!("of {} accounts", fmt_num(users)),
            href: "",
            trend: trend(listeners, prev_listeners),
            accent: false,
        },
        Tile {
            label: "Skip rate",
            icon: "arrow-right",
            value: format!("{}%", pct(skips, plays)),
            sub: "plays skipped early".into(),
            href: "",
            trend: None,
            accent: false,
        },
        Tile {
            label: "Tracks played",
            icon: "note",
            value: fmt_num(distinct),
            sub: format!("{}% of the library", pct(distinct, tracks)),
            href: "",
            trend: None,
            accent: false,
        },
    ];

    let per_period = if days > 90 {
        plays_per_week(&st, t).await
    } else {
        plays_per_day(&st, days, t).await
    }
    .or_fail()?;

    let by_hour: Vec<(i64, i64)> = sqlx::query_as(
        "SELECT (played_at % 86400) / 3600 AS h, COUNT(*) FROM plays WHERE played_at >= ? GROUP BY h",
    )
    .bind(from)
    .fetch_all(db)
    .await
    .or_fail()?;
    let hours = chart(
        (0..24)
            .map(|h| {
                (
                    format!("{h:02}:00–{h:02}:59 UTC"),
                    if h % 6 == 0 {
                        format!("{h:02}:00")
                    } else {
                        String::new()
                    },
                    by_hour.iter().find(|r| r.0 == h).map_or(0, |r| r.1),
                    false,
                )
            })
            .collect(),
        "play",
        "Plays by hour of day",
    );

    let tt: Vec<(Id, String, String, i64)> = sqlx::query_as(
        "SELECT t.id, t.title, ar.name, COUNT(*) AS n FROM plays p JOIN tracks t ON t.id = p.track_id \
         JOIN artists ar ON ar.id = t.artist_id WHERE p.played_at >= ? \
         GROUP BY t.id ORDER BY n DESC, t.title LIMIT 8",
    )
    .bind(from)
    .fetch_all(db)
    .await
    .or_fail()?;
    let top = tt.first().map_or(0, |r| r.3);
    let top_tracks = tt
        .into_iter()
        .map(|(id, title, artist, n)| Share {
            name: title,
            sub: artist,
            href: format!("/admin/library/track/{id}"),
            count: fmt_num(n),
            pct: pct(n, top),
        })
        .collect();
    let ta: Vec<(Id, String, i64, i64)> = sqlx::query_as(
        "SELECT ar.id, ar.name, COUNT(*) AS n, COUNT(DISTINCT p.user_id) FROM plays p \
         JOIN tracks t ON t.id = p.track_id JOIN artists ar ON ar.id = t.artist_id \
         WHERE p.played_at >= ? GROUP BY ar.id ORDER BY n DESC, ar.name LIMIT 8",
    )
    .bind(from)
    .fetch_all(db)
    .await
    .or_fail()?;
    let top = ta.first().map_or(0, |r| r.2);
    let top_artists = ta
        .into_iter()
        .map(|(id, name, n, people)| Share {
            name,
            sub: format!(
                "{} {}",
                people,
                if people == 1 { "listener" } else { "listeners" }
            ),
            href: format!("/admin/library/artist/{id}"),
            count: fmt_num(n),
            pct: pct(n, top),
        })
        .collect();

    type UserRow = (Id, String, i64, i64, i64, Option<i64>, Option<String>);
    let per_user: Vec<UserRow> = sqlx::query_as(
        "SELECT u.id, u.username, COUNT(p.id), COALESCE(SUM(p.listened_ms), 0), COALESCE(SUM(p.skipped), 0), \
         (SELECT MAX(played_at) FROM plays WHERE user_id = u.id), \
         (SELECT ar.name FROM plays p2 JOIN tracks t ON t.id = p2.track_id JOIN artists ar ON ar.id = t.artist_id \
          WHERE p2.user_id = u.id AND p2.played_at >= ?1 GROUP BY ar.id ORDER BY COUNT(*) DESC, ar.name LIMIT 1) \
         FROM users u LEFT JOIN plays p ON p.user_id = u.id AND p.played_at >= ?1 \
         GROUP BY u.id",
    )
    .bind(from)
    .fetch_all(db)
    .await
    .or_fail()?;
    let mut per_user = per_user;
    per_user.sort_by(|a, b| b.3.cmp(&a.3).then(b.2.cmp(&a.2)).then(a.1.cmp(&b.1)));
    let rows = per_user
        .into_iter()
        .map(|(id, username, n, ms, sk, last, top)| Listener {
            initial: initial(&username),
            id,
            username,
            plays: fmt_num(n),
            time: fmt_listen(ms),
            skip_pct: pct(sk, n),
            share: pct(n, plays),
            top: top.unwrap_or_default(),
            last: fmt_ago(last, t),
            last_full: fmt_time(last),
            idle: n == 0,
        })
        .collect();

    Ok(render(&StatsPage {
        c: Ctx::new(&st, &a, "stats", &f),
        range,
        ranges: RANGES,
        period,
        any: ever > 0,
        tiles,
        chart: per_period,
        hours,
        top_tracks,
        top_artists,
        rows,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn formatting() {
        assert_eq!(fmt_num(0), "0");
        assert_eq!(fmt_num(999), "999");
        assert_eq!(fmt_num(1234567), "1,234,567");
        assert_eq!(fmt_num(-1000), "-1,000");
        let t = 1_765_000_000;
        assert_eq!(fmt_ago(None, t), "never");
        assert_eq!(fmt_ago(Some(t - 5), t), "just now");
        assert_eq!(fmt_ago(Some(t - 300), t), "5 min ago");
        assert_eq!(fmt_ago(Some(t - 3 * 3600), t), "3 h ago");
        assert_eq!(fmt_ago(Some(t - 2 * DAY), t), "2 d ago");
        assert_eq!(fmt_ago(Some(0), t), "1 Jan 1970");
        assert_eq!(fmt_listen(59_000), "0 min");
        assert_eq!(fmt_listen(45 * 60_000), "45 min");
        assert_eq!(fmt_listen(90 * 60_000), "1.5 h");
        assert_eq!(fmt_listen(200 * 3_600_000), "200 h");
        assert_eq!(day_label(0, false), "1 Jan");
        assert_eq!(weekday(0), "Thu");
        assert_eq!(nice_max(0), 4);
        assert_eq!(nice_max(7), 8);
        assert_eq!(nice_max(11), 12);
        assert_eq!(nice_max(68), 80);
        assert_eq!(nice_max(113), 120);
        assert_eq!(nice_max(260), 300);
        assert_eq!(nice_max(1234), 1500);
        assert_eq!(pct(1, 3), 33);
        assert_eq!(pct(5, 0), 0);
    }

    #[test]
    fn trends_and_charts() {
        assert!(trend(0, 0).is_none());
        assert_eq!(trend(3, 0).unwrap().text, "new");
        let up = trend(15, 10).unwrap();
        assert_eq!((up.text.as_str(), up.class), ("+50%", "pos"));
        let down = trend(5, 10).unwrap();
        assert_eq!((down.text.as_str(), down.class), ("-50%", "neg"));
        assert_eq!(trend(10, 10).unwrap().text, "±0%");
        let c = chart(
            vec![
                ("a".into(), "A".into(), 0, false),
                ("b".into(), String::new(), 10, false),
                ("c".into(), String::new(), 5, true),
            ],
            "play",
            "Plays",
        );
        assert_eq!((c.w, c.total, c.max.as_str()), (30, 15, "10"));
        assert_eq!(c.bars[0].class, "z");
        assert_eq!(
            (c.bars[1].y.as_str(), c.bars[1].h.as_str()),
            ("0.00", "100.00")
        );
        assert_eq!(c.bars[2].class, "cur");
        assert_eq!(c.bars[1].tip, "b: 10 plays");
        assert!(c.summary.contains("15 plays in total, most on b (10)"));
    }

    use crate::admin::tests::{add_track, call, get, post_form, session, setup, users};
    use axum::http::{header, StatusCode};

    async fn play(st: &AppState, user: Id, track: Id, at: i64, skipped: bool) {
        sqlx::query(
            "INSERT INTO plays(user_id, track_id, played_at, listened_ms, skipped) VALUES (?, ?, ?, 120000, ?)",
        )
        .bind(user)
        .bind(track)
        .bind(at)
        .bind(skipped)
        .execute(&st.db)
        .await
        .unwrap();
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn dashboard_and_stats_show_listening() {
        let (_d, st) = setup().await;
        let (admin, _, bob) = users(&st).await;
        // Empty: helpful empty states, no chart.
        let (s, _, body) = call(&st, get("/admin", Some(&admin))).await;
        assert_eq!(s, StatusCode::OK);
        assert!(body.contains("No plays in the last two weeks"), "{body}");
        assert!(body.contains("The library is empty"));
        let (_, _, body) = call(&st, get("/admin/stats", Some(&admin))).await;
        assert!(body.contains("No listening data yet"), "{body}");

        add_track(&st, 1, "Morning Tune").await;
        add_track(&st, 2, "Night Song").await;
        let t = now();
        for i in 0..3 {
            play(&st, bob, 1, t - 60 - i, false).await;
        }
        play(&st, bob, 2, t - 3 * DAY, true).await;
        play(&st, bob, 2, t - 40 * DAY, false).await;
        let (_, _, body) = call(&st, get("/admin", Some(&admin))).await;
        assert!(
            body.contains("Recent plays") && body.contains("Morning Tune"),
            "{body}"
        );
        assert!(
            body.contains("4 plays in 14 days") || body.contains(">4</span> plays in 14 days"),
            "{body}"
        );
        assert!(body.contains("sse-swap=\"pulse\"") && body.contains("streams playing right now"));
        assert!(
            body.contains("<rect class=\"cur\""),
            "today's bar is highlighted"
        );

        let (_, _, body) = call(&st, get("/admin/stats?range=7d", Some(&admin))).await;
        assert!(body.contains("over the last 7 days"), "{body}");
        assert!(body.contains("class=\"on\" aria-current=\"page\">7 days"));
        assert!(body.contains("/admin/library/track/1") && body.contains("Morning Tune"));
        assert!(body.contains("/admin/users/") && body.contains("bob"));
        // 4 plays in 7 days, one skipped.
        assert!(body.contains("25%"), "skip rate: {body}");
        // The 40-day-old play only counts in the longer ranges; unknown ranges mean 30 days.
        let (_, _, y) = call(&st, get("/admin/stats?range=1y", Some(&admin))).await;
        assert!(y.contains("Plays per week") && y.contains("over the last 12 months"));
        let (_, _, d) = call(&st, get("/admin/stats?range=bogus", Some(&admin))).await;
        assert!(d.contains("over the last 30 days"));
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn scan_page_and_live_fragments() {
        let (_d, st) = setup().await;
        let (admin, _, _) = users(&st).await;
        add_track(&st, 1, "Fresh Track").await;
        let bad = st.config.music_dir.join("bad.mp3");
        sqlx::query("INSERT INTO scan_skipped(path, mtime, size) VALUES (?, 0, 3)")
            .bind(bad.to_string_lossy().as_ref())
            .execute(&st.db)
            .await
            .unwrap();
        let (s, _, body) = call(&st, get("/admin/scan", Some(&admin))).await;
        assert_eq!(s, StatusCode::OK);
        assert!(
            body.contains("Scanned folders") && body.contains("Fresh Track"),
            "{body}"
        );
        assert!(
            body.contains(">bad.mp3</code>"),
            "skipped path is shown relative: {body}"
        );
        assert!(body.contains("No scan has finished yet"));

        // Running scan: live badge, counting phase, then file progress.
        {
            let mut s = st.scan.lock().unwrap();
            s.running = true;
        }
        let html = live_fragments(&st)[0].1.clone();
        assert!(
            html.contains("Scanning") && html.contains("Counting files"),
            "{html}"
        );
        {
            let mut s = st.scan.lock().unwrap();
            s.total = 4;
            s.scanned = 1;
        }
        let html = live_fragments(&st)[0].1.clone();
        assert!(
            html.contains("1 of 4 files") && html.contains("value=\"25\""),
            "{html}"
        );

        // One SSE connection carries all three live regions.
        let mut r = get("/admin/scan/events", Some(&admin));
        r.headers_mut()
            .insert(header::ACCEPT, "text/event-stream".parse().unwrap());
        let res = tower::ServiceExt::oneshot(crate::app(st.clone()), r)
            .await
            .unwrap();
        let mut stream = res.into_body().into_data_stream();
        let mut seen = String::new();
        while !(seen.contains("event: status")
            && seen.contains("event: pulse")
            && seen.contains("event: analysis"))
        {
            use futures_util::StreamExt;
            let chunk = tokio::time::timeout(Duration::from_secs(5), stream.next())
                .await
                .expect("event in time")
                .unwrap()
                .unwrap();
            seen.push_str(&String::from_utf8_lossy(&chunk));
        }
    }

    /// The live event stream ends once its admin session is revoked (suspend, sign out
    /// everywhere), instead of streaming on until the browser tab closes.
    #[tokio::test(flavor = "multi_thread")]
    async fn scan_events_end_when_the_session_is_revoked() {
        use futures_util::StreamExt;
        let (_d, st) = setup().await;
        let (root, _, _) = users(&st).await;
        for revoke in ["status", "signout"] {
            let id = crate::auth::create_user(
                &st,
                &format!("ops-{revoke}"),
                "secret3",
                mesic_core::Role::Admin,
            )
            .await
            .unwrap();
            let cookie = session(&st, id).await;
            let mut r = get("/admin/scan/events", Some(&cookie));
            r.headers_mut()
                .insert(header::ACCEPT, "text/event-stream".parse().unwrap());
            let res = tower::ServiceExt::oneshot(crate::app(st.clone()), r)
                .await
                .unwrap();
            assert_eq!(res.status(), StatusCode::OK);
            let mut stream = res.into_body().into_data_stream();
            // The first fragments arrive while the session is valid.
            let first = tokio::time::timeout(Duration::from_secs(5), stream.next())
                .await
                .expect("event in time");
            assert!(first.is_some());
            let (s, _, _) = call(
                &st,
                post_form(
                    &format!("/admin/users/{id}/{revoke}"),
                    Some(&root),
                    "enabled=0",
                ),
            )
            .await;
            assert!(s.is_redirection(), "{revoke}: {s}");
            let ended = tokio::time::timeout(Duration::from_secs(5), async {
                while let Some(chunk) = stream.next().await {
                    chunk.unwrap();
                }
            })
            .await;
            assert!(ended.is_ok(), "{revoke}: the stream is still open");
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn analysis_page_lists_failures_and_defaults() {
        let (_d, st) = setup().await;
        let (admin, _, _) = users(&st).await;
        add_track(&st, 1, "Broken Song").await;
        sqlx::query("INSERT INTO analysis(track_id, vector, error, analyzed_at) VALUES (1, NULL, 'unsupported codec', 0)")
            .execute(&st.db)
            .await
            .unwrap();
        let (_, _, body) = call(&st, get("/admin/analysis", Some(&admin))).await;
        assert!(
            body.contains("Broken Song") && body.contains("unsupported codec"),
            "{body}"
        );
        assert!(body.contains("file problem"));
        assert!(body.contains("Default 0.45."), "{body}");
        assert!(body.contains("sse-swap=\"analysis\""));
    }
}
