//! Dashboard, scan (SSE progress), settings, transcode cache and logs pages.
use super::{fmt_bytes, fmt_time, render, Admin, Ctx, FlashQ, OrFail, PageResult};
use crate::db::{set_setting, setting, setting_bool};
use crate::state::AppState;
use crate::{integrations, scanner, transcode, update};
use askama::Template;
use axum::extract::{Path, Query, State};
use axum::response::sse::{Event, KeepAlive, Sse};
use axum::response::{IntoResponse, Response};
use axum::Form;
use mesic_core::{ScanStatus, Tier};
use serde::Deserialize;
use std::convert::Infallible;
use std::sync::atomic::Ordering;
use std::time::Duration;

// ---------- dashboard ----------

pub(crate) struct Stat {
    pub label: &'static str,
    pub value: String,
    pub sub: String,
}

#[derive(Template)]
#[template(path = "admin/dashboard.html")]
struct Dashboard {
    c: Ctx,
    checklist: Option<Vec<super::setup::CheckItem>>,
    stats: Vec<Stat>,
    scan: ScanView,
    update: UpdateView,
}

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

pub(crate) async fn dashboard(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> PageResult {
    let db = &st.db;
    let (tracks, albums, artists, users, playlists): (i64, i64, i64, i64, i64) = sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM tracks), (SELECT COUNT(*) FROM albums), (SELECT COUNT(*) FROM artists), \
         (SELECT COUNT(*) FROM users), (SELECT COUNT(*) FROM playlists)",
    )
    .fetch_one(db)
    .await
    .or_fail()?;
    let uploads = format!("{}%", st.config.uploads_dir().to_string_lossy());
    let (lib_bytes, up_bytes, dur_ms): (i64, i64, i64) = sqlx::query_as(
        "SELECT COALESCE(SUM(size), 0), COALESCE(SUM(CASE WHEN path LIKE ? THEN size END), 0), \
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
    let plays_24h: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM plays WHERE played_at > ?")
        .bind(crate::db::now() - 86400)
        .fetch_one(db)
        .await
        .or_fail()?;
    let disk = disk_space(&st.config.data_dir)
        .map(|(free, total)| {
            format!(
                "{} free of {}",
                fmt_bytes(free as i64),
                fmt_bytes(total as i64)
            )
        })
        .unwrap_or_else(|| "unknown".into());
    let streams = st.active_streams.load(Ordering::Relaxed);
    let paused = st.transcode.paused.load(Ordering::Relaxed);
    let stats = vec![
        Stat {
            label: "Tracks",
            value: tracks.to_string(),
            sub: format!("{} hours of music", dur_ms / 3_600_000),
        },
        Stat {
            label: "Albums",
            value: albums.to_string(),
            sub: format!("{artists} artists"),
        },
        Stat {
            label: "Artists",
            value: artists.to_string(),
            sub: String::new(),
        },
        Stat {
            label: "Users",
            value: users.to_string(),
            sub: format!("{playlists} playlists"),
        },
        Stat {
            label: "Active streams",
            value: streams.to_string(),
            sub: format!("{plays_24h} plays in 24 h"),
        },
        Stat {
            label: "Library size",
            value: fmt_bytes(lib_bytes),
            sub: format!("{} uploaded", fmt_bytes(up_bytes)),
        },
        Stat {
            label: "Transcode cache",
            value: fmt_bytes(cache),
            sub: format!("{pending} pending{}", if paused { ", paused" } else { "" }),
        },
        Stat {
            label: "Data disk",
            value: disk,
            sub: st.config.data_dir.to_string_lossy().into_owned(),
        },
    ];
    Ok(render(&Dashboard {
        c: Ctx::new(&st, &a, "dashboard", &f),
        checklist: super::setup::checklist(&st, &a).await?,
        stats,
        scan: ScanView::from(st.scan_status()),
        update: UpdateView::load(&st).await,
    }))
}

// ---------- updates ----------

/// "Update now": checks the release image exists on GHCR, then calls the deploy webhook.
pub(crate) async fn update_now(State(st): State<AppState>, a: Admin) -> Response {
    let back = |m: &str| super::flash(&st, "/admin", m);
    match update::deploy(&st, &a.0.username).await {
        update::Deploy::NotConfigured => back(
            "!No deploy webhook set. Add it under Settings, Integrations; or Redeploy in Coolify, or run `docker compose pull && docker compose up -d`.",
        ),
        update::Deploy::UpToDate => back("Mesic is up to date."),
        update::Deploy::ImageMissing(v) => back(&format!(
            "!The image for v{v} is still building, try again shortly."
        )),
        update::Deploy::Triggered(r) if r.ok => back(&format!(
            "Update to v{} started. The server restarts when the new image is running.",
            r.version
        )),
        update::Deploy::Triggered(r) => back(&format!("!Update failed: {}", r.message)),
    }
}

/// "Check now" on the settings page.
pub(crate) async fn update_check(State(st): State<AppState>, _a: Admin) -> Response {
    let back = |m: &str| super::flash(&st, "/admin/settings", m);
    match update::check(&st).await {
        Some(r) if update::is_newer(&r.version, update::VERSION) => {
            back(&format!("Mesic v{} is available.", r.version))
        }
        Some(_) => back(&format!(
            "Mesic v{} is the latest release.",
            update::VERSION
        )),
        None => back("!No release information available (no releases yet, or GitHub unreachable)."),
    }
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
        }
    }
}

#[derive(Template)]
#[template(path = "admin/scan_status.html")]
struct ScanFragment {
    scan: ScanView,
}

#[derive(Template)]
#[template(path = "admin/scan.html")]
struct ScanPage {
    c: Ctx,
    scan: ScanView,
    roots: Vec<(String, bool)>,
}

pub(crate) async fn scan_page(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> Response {
    let roots = st
        .config
        .scan_roots()
        .into_iter()
        .map(|r| {
            let ok = r.is_dir();
            (r.to_string_lossy().into_owned(), ok)
        })
        .collect();
    render(&ScanPage {
        c: Ctx::new(&st, &a, "scan", &f),
        scan: ScanView::from(st.scan_status()),
        roots,
    })
}

pub(crate) async fn start_scan(State(st): State<AppState>, a: Admin) -> Response {
    tracing::info!("scan started by {}", a.0.username);
    scanner::trigger_scan(&st).await;
    super::flash(&st, "/admin/scan", "Scan started.")
}

/// Server-sent events: the rendered progress fragment, re-sent whenever it changes (polled every 500 ms).
pub(crate) async fn scan_events(State(st): State<AppState>, _a: Admin) -> Response {
    let stream = futures_util::stream::unfold((st, None::<String>), |(st, last)| async move {
        loop {
            let html = ScanFragment {
                scan: ScanView::from(st.scan_status()),
            }
            .render()
            .unwrap_or_default()
            .replace('\r', "");
            if last.as_deref() != Some(html.as_str()) {
                let ev = Event::default().event("status").data(html.clone());
                return Some((Ok::<_, Infallible>(ev), (st, Some(html))));
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        }
    });
    Sse::new(stream)
        .keep_alive(KeepAlive::default())
        .into_response()
}

// ---------- settings ----------

#[derive(Template)]
#[template(path = "admin/settings.html")]
struct SettingsPage {
    c: Ctx,
    tiers: Vec<(&'static str, String, bool)>,
    allow_original: bool,
    download_checkin_days: i64,
    lyrics_online: bool,
    metadata_online: bool,
    guest_join_enabled: bool,
    group_max_members: usize,
    group_max_session_minutes: i64,
    update_check: bool,
    auto_update: bool,
    webhook: bool,
    version: &'static str,
    last_check: String,
    lastfm: Vec<SecretField>,
    webhook_url: String,
    webhook_token: SecretField,
    webhook_get: bool,
}

/// A write-only key on the settings page: only whether it is saved is shown, never the value.
pub(crate) struct SecretField {
    pub name: &'static str,
    pub label: &'static str,
    pub set: bool,
}

impl SecretField {
    async fn load(st: &AppState, name: &'static str, label: &'static str) -> Self {
        SecretField {
            name,
            label,
            set: integrations::get(&st.db, name).await.is_some(),
        }
    }
}

const TIERS: [Tier; 3] = [Tier::Low, Tier::Normal, Tier::High];

pub(crate) async fn int_setting(st: &AppState, key: &str, default: i64) -> i64 {
    setting(&st.db, key)
        .await
        .and_then(|v| v.parse().ok())
        .unwrap_or(default)
}

pub(crate) async fn settings(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> Response {
    let pre = transcode::prebuild_tiers(&st).await;
    let tiers = TIERS
        .iter()
        .map(|t| {
            (
                t.as_str(),
                format!("{} kbps AAC", t.kbps().unwrap_or(0)),
                pre.contains(t),
            )
        })
        .collect();
    render(&SettingsPage {
        c: Ctx::new(&st, &a, "settings", &f),
        tiers,
        allow_original: setting_bool(&st.db, "allow_original", false).await,
        download_checkin_days: int_setting(&st, "download_checkin_days", 30).await,
        lyrics_online: setting_bool(&st.db, "lyrics_online", true).await,
        metadata_online: setting_bool(&st.db, super::meta::KEY_ONLINE, true).await,
        guest_join_enabled: setting_bool(&st.db, "guest_join_enabled", false).await,
        group_max_members: crate::ws::max_members(&st.db).await,
        group_max_session_minutes: int_setting(&st, "group_max_session_minutes", 240).await,
        update_check: setting_bool(&st.db, update::KEY_CHECK, true).await,
        auto_update: setting_bool(&st.db, update::KEY_AUTO, false).await,
        webhook: update::webhook_configured(&st).await,
        version: update::VERSION,
        last_check: match update::latest(&st).await {
            Some(r) => format!(
                "{} (latest release v{})",
                fmt_time(Some(r.checked_at)),
                r.version
            ),
            None => "never".into(),
        },
        lastfm: vec![
            SecretField::load(&st, integrations::KEY_LASTFM_KEY, "API key").await,
            SecretField::load(&st, integrations::KEY_LASTFM_SECRET, "Shared secret").await,
        ],
        webhook_url: integrations::get(&st.db, integrations::KEY_WEBHOOK_URL)
            .await
            .unwrap_or_default(),
        webhook_token: SecretField::load(&st, integrations::KEY_WEBHOOK_TOKEN, "API token").await,
        webhook_get: integrations::webhook_method(&st.db).await == reqwest::Method::GET,
    })
}

#[derive(Deserialize)]
pub(crate) struct SettingsForm {
    #[serde(default)]
    tier_low: Option<String>,
    #[serde(default)]
    tier_normal: Option<String>,
    #[serde(default)]
    tier_high: Option<String>,
    #[serde(default)]
    allow_original: Option<String>,
    #[serde(default)]
    lyrics_online: Option<String>,
    /// Absent (older form) = keep the current value.
    #[serde(default)]
    metadata_online: Option<String>,
    #[serde(default)]
    metadata_form: Option<String>,
    #[serde(default)]
    guest_join_enabled: Option<String>,
    download_checkin_days: String,
    /// Absent (older form) = keep the current value.
    #[serde(default)]
    group_max_members: Option<String>,
    group_max_session_minutes: String,
    /// Absent (older form) = keep the current values.
    #[serde(default)]
    update_form: Option<String>,
    #[serde(default)]
    update_check: Option<String>,
    #[serde(default)]
    auto_update: Option<String>,
}

pub(crate) async fn save_settings(
    State(st): State<AppState>,
    a: Admin,
    Form(f): Form<SettingsForm>,
) -> PageResult {
    let back = |m: &str| super::flash(&st, "/admin/settings", m);
    let Some(days) = f
        .download_checkin_days
        .trim()
        .parse::<i64>()
        .ok()
        .filter(|d| (1..=365).contains(d))
    else {
        return Ok(back("!Download expiry must be 1 to 365 days."));
    };
    let Some(mins) = f
        .group_max_session_minutes
        .trim()
        .parse::<i64>()
        .ok()
        .filter(|d| (5..=1440).contains(d))
    else {
        return Ok(back("!Max group session length must be 5 to 1440 minutes."));
    };
    let members = match &f.group_max_members {
        Some(v) => v.trim().parse::<usize>().ok(),
        None => Some(crate::ws::max_members(&st.db).await),
    };
    let Some(members) = members.filter(|n| (1..=mesic_core::GROUP_MAX_MEMBERS).contains(n)) else {
        return Ok(back(&format!(
            "!Max group members must be 1 to {}.",
            mesic_core::GROUP_MAX_MEMBERS
        )));
    };
    // Checkboxes: present with a non-empty value = checked.
    let on = |v: &Option<String>| v.as_deref().is_some_and(|s| !s.is_empty());
    let tiers: Vec<&str> = [
        ("low", &f.tier_low),
        ("normal", &f.tier_normal),
        ("high", &f.tier_high),
    ]
    .into_iter()
    .filter(|(_, v)| on(v))
    .map(|(t, _)| t)
    .collect();
    let b = |v: &Option<String>| if on(v) { "true" } else { "false" };
    let db = &st.db;
    for (k, v) in [
        ("prebuild_tiers", tiers.join(",")),
        ("allow_original", b(&f.allow_original).into()),
        ("lyrics_online", b(&f.lyrics_online).into()),
        (
            super::meta::KEY_ONLINE,
            if f.metadata_form.is_some() {
                b(&f.metadata_online).into()
            } else {
                super::meta::online(&st).await.to_string()
            },
        ),
        ("guest_join_enabled", b(&f.guest_join_enabled).into()),
        ("download_checkin_days", days.to_string()),
        ("group_max_members", members.to_string()),
        ("group_max_session_minutes", mins.to_string()),
    ] {
        set_setting(db, k, &v).await.or_fail()?;
    }
    if f.update_form.is_some() {
        set_setting(db, update::KEY_CHECK, b(&f.update_check))
            .await
            .or_fail()?;
        set_setting(db, update::KEY_AUTO, b(&f.auto_update))
            .await
            .or_fail()?;
    }
    transcode::wake(&st);
    tracing::info!("settings changed by {}", a.0.username);
    Ok(back("Settings saved."))
}

// ---------- integrations ----------

/// Integrations form. Secret fields: blank keeps the saved value, `clear_<name>` removes it.
#[derive(Deserialize)]
pub(crate) struct IntegrationsForm {
    #[serde(default)]
    lastfm_api_key: String,
    #[serde(default)]
    clear_lastfm_api_key: Option<String>,
    #[serde(default)]
    lastfm_api_secret: String,
    #[serde(default)]
    clear_lastfm_api_secret: Option<String>,
    #[serde(default)]
    update_webhook_url: String,
    #[serde(default)]
    update_webhook_token: String,
    #[serde(default)]
    clear_update_webhook_token: Option<String>,
    #[serde(default)]
    update_webhook_method: Option<String>,
}

pub(crate) async fn save_integrations(
    State(st): State<AppState>,
    a: Admin,
    Form(f): Form<IntegrationsForm>,
) -> PageResult {
    use integrations::*;
    let back = |m: &str| super::flash(&st, "/admin/settings", m);
    let on = |v: &Option<String>| v.as_deref().is_some_and(|s| !s.is_empty());
    // New value per key: None = keep, Some("") = clear.
    let secret = |v: &str, clear: &Option<String>| match v.trim() {
        "" if on(clear) => Some(String::new()),
        "" => None,
        v => Some(v.to_string()),
    };
    let changes = [
        (
            KEY_LASTFM_KEY,
            "Last.fm API key",
            secret(&f.lastfm_api_key, &f.clear_lastfm_api_key),
        ),
        (
            KEY_LASTFM_SECRET,
            "Last.fm shared secret",
            secret(&f.lastfm_api_secret, &f.clear_lastfm_api_secret),
        ),
        (
            KEY_WEBHOOK_URL,
            "Deploy webhook URL",
            Some(f.update_webhook_url.trim().to_string()),
        ),
        (
            KEY_WEBHOOK_TOKEN,
            "API token",
            secret(&f.update_webhook_token, &f.clear_update_webhook_token),
        ),
        (
            KEY_WEBHOOK_METHOD,
            "Method",
            f.update_webhook_method
                .as_deref()
                .map(|m| m.trim().to_ascii_uppercase()),
        ),
    ];
    for (key, label, v) in &changes {
        if let Some(v) = v.as_deref().filter(|v| !v.is_empty()) {
            if let Err(e) = validate(key, v) {
                return Ok(back(&format!("!{label} {e}.")));
            }
        }
    }
    let mut changed = Vec::new();
    for (key, label, v) in changes {
        let Some(v) = v else { continue };
        if get(&st.db, key).await.unwrap_or_default() != v {
            set_setting(&st.db, key, &v).await.or_fail()?;
            changed.push(label);
        }
    }
    // Names only: the values are secrets.
    if !changed.is_empty() {
        tracing::info!(
            "integrations changed by {}: {}",
            a.0.username,
            changed.join(", ")
        );
    }
    Ok(back("Integrations saved."))
}

// ---------- transcodes ----------

pub(crate) struct TierRow {
    pub tier: &'static str,
    pub kbps: u32,
    pub files: i64,
    pub size: String,
    pub prebuilt: bool,
}

#[derive(Template)]
#[template(path = "admin/transcodes.html")]
struct TranscodesPage {
    c: Ctx,
    rows: Vec<TierRow>,
    total: String,
    pending: i64,
    paused: bool,
    tracks: i64,
}

pub(crate) async fn transcodes(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> PageResult {
    let per: Vec<(String, i64, i64)> = sqlx::query_as(
        "SELECT tier, COUNT(*), COALESCE(SUM(size), 0) FROM transcodes GROUP BY tier",
    )
    .fetch_all(&st.db)
    .await
    .or_fail()?;
    let pre = transcode::prebuild_tiers(&st).await;
    let rows = TIERS
        .iter()
        .map(|t| {
            let (files, size) = per
                .iter()
                .find(|r| r.0 == t.as_str())
                .map(|r| (r.1, r.2))
                .unwrap_or((0, 0));
            TierRow {
                tier: t.as_str(),
                kbps: t.kbps().unwrap_or(0),
                files,
                size: fmt_bytes(size),
                prebuilt: pre.contains(t),
            }
        })
        .collect();
    let total: i64 = per.iter().map(|r| r.2).sum();
    let tracks: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM tracks")
        .fetch_one(&st.db)
        .await
        .or_fail()?;
    Ok(render(&TranscodesPage {
        c: Ctx::new(&st, &a, "transcodes", &f),
        rows,
        total: fmt_bytes(total),
        pending: transcode::pending(&st).await.unwrap_or(0),
        paused: st.transcode.paused.load(Ordering::Relaxed),
        tracks,
    }))
}

#[derive(Deserialize)]
pub(crate) struct TierForm {
    tier: Option<String>,
}

pub(crate) async fn transcode_action(
    State(st): State<AppState>,
    a: Admin,
    Path(action): Path<String>,
    Form(f): Form<TierForm>,
) -> Response {
    let back = |m: &str| super::flash(&st, "/admin/transcodes", m);
    tracing::info!("transcodes: {action} by {}", a.0.username);
    match action.as_str() {
        "pause" => {
            transcode::pause(&st);
            back("Background transcoding paused.")
        }
        "resume" => {
            transcode::resume(&st);
            back("Background transcoding resumed.")
        }
        "rebuild" => match transcode::rebuild_all(&st).await {
            Ok(()) => back("All transcodes deleted; pre-build tiers will be rebuilt."),
            Err(e) => back(&format!("!Rebuild failed: {e:?}")),
        },
        "clear" => {
            let tier = TIERS.iter().find(|t| Some(t.as_str()) == f.tier.as_deref());
            match tier {
                Some(t) => match transcode::clear_tier(&st, *t).await {
                    Ok(n) => back(&format!("Cleared {n} {} files.", t.as_str())),
                    Err(e) => back(&format!("!Clear failed: {e:?}")),
                },
                None => back("!Unknown tier."),
            }
        }
        _ => axum::http::StatusCode::NOT_FOUND.into_response(),
    }
}

// ---------- logs ----------

pub(crate) struct LogView {
    pub time: String,
    pub level: String,
    pub class: &'static str,
    pub target: String,
    pub message: String,
}

#[derive(Deserialize, Default)]
pub(crate) struct LogQ {
    level: Option<String>,
}

fn log_views(q: &LogQ) -> Vec<LogView> {
    let min = match q.level.as_deref() {
        Some("error") => Some(tracing::Level::ERROR),
        Some("warn") => Some(tracing::Level::WARN),
        Some("info") => Some(tracing::Level::INFO),
        _ => None,
    };
    super::logs::recent(min)
        .into_iter()
        .map(|l| LogView {
            time: fmt_time(Some(l.at)).trim_end_matches(" UTC").to_string()
                + &format!(":{:02}", l.at.rem_euclid(60)),
            class: match l.level {
                tracing::Level::ERROR => "error",
                tracing::Level::WARN => "warn",
                tracing::Level::INFO => "info",
                _ => "debug",
            },
            level: l.level.to_string(),
            target: l.target,
            message: l.message,
        })
        .collect()
}

#[derive(Template)]
#[template(path = "admin/logs.html")]
struct LogsPage {
    c: Ctx,
    lines: Vec<LogView>,
    level: String,
}

#[derive(Template)]
#[template(path = "admin/log_lines.html")]
struct LogLines {
    lines: Vec<LogView>,
}

pub(crate) async fn logs_page(
    State(st): State<AppState>,
    a: Admin,
    Query(q): Query<LogQ>,
) -> Response {
    render(&LogsPage {
        c: Ctx::new(&st, &a, "logs", &FlashQ::default()),
        lines: log_views(&q),
        level: q.level.clone().unwrap_or_default(),
    })
}

pub(crate) async fn log_lines(_a: Admin, Query(q): Query<LogQ>) -> Response {
    render(&LogLines {
        lines: log_views(&q),
    })
}
