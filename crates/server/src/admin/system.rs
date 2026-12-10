//! Settings, updates, transcode cache and logs pages.
use super::overview::UpdateView;
use super::{fmt_bytes, fmt_time, render, Admin, Ctx, FlashQ, OrFail, PageResult};
use crate::db::{set_setting, setting, setting_bool};
use crate::state::AppState;
use crate::{integrations, transcode, update};
use askama::Template;
use axum::extract::{Path, Query, State};
use axum::response::{IntoResponse, Response};
use axum::Form;
use mesic_core::Tier;
use serde::Deserialize;
use std::sync::atomic::Ordering;

// Dashboard, scan page and their live fragments live in `overview.rs`.
pub(crate) use super::overview::ScanView;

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
    let back = |m: &str| super::flash(&st, "/admin/settings?tab=updates", m);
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

// ---------- settings ----------

/// Settings tabs: (key, label, icon, description).
const SETTINGS_TABS: [(&str, &str, &str, &str); 4] = [
    (
        "general",
        "General",
        "settings",
        "Downloads, lyrics, metadata, groups",
    ),
    (
        "streaming",
        "Streaming",
        "transcodes",
        "Quality tiers and pre-builds",
    ),
    (
        "integrations",
        "Integrations",
        "globe",
        "Last.fm and Coolify",
    ),
    (
        "updates",
        "Updates",
        "download",
        "Release checks and auto-update",
    ),
];

/// A known settings tab key (`general` for anything else).
fn settings_tab(t: Option<&str>) -> &'static str {
    SETTINGS_TABS
        .iter()
        .find(|s| Some(s.0) == t)
        .map_or("general", |s| s.0)
}

/// One quality tier card on the streaming tab.
pub(crate) struct TierCard {
    pub tier: &'static str,
    pub label: &'static str,
    pub kbps: u32,
    pub use_for: &'static str,
    pub prebuilt: bool,
    pub files: i64,
    pub size: String,
    /// Built share of the library, 0-100.
    pub coverage: i64,
    /// Roughly how much one hour of audio takes.
    pub per_hour: String,
    /// Roughly how much the whole library takes in this tier.
    pub full: String,
}

#[derive(Template)]
#[template(path = "admin/settings.html")]
struct SettingsPage {
    c: Ctx,
    tab: &'static str,
    tabs: &'static [(&'static str, &'static str, &'static str, &'static str)],
    tiers: Vec<TierCard>,
    tracks: i64,
    /// Total playing time of the library ("12 h", "40 min").
    library_len: String,
    cache: String,
    allow_original: bool,
    download_checkin_days: i64,
    lyrics_online: bool,
    metadata_online: bool,
    guest_join_enabled: bool,
    group_max_members: usize,
    group_max_session_minutes: i64,
    update_check: bool,
    auto_update: bool,
    update: UpdateView,
    /// (when, latest release) of the last successful release check.
    last_check: Option<(String, String)>,
    lastfm: Vec<SecretField>,
    lastfm_ready: bool,
    webhook_url: String,
    webhook_token: SecretField,
    webhook_get: bool,
}

/// A write-only key on the settings page: only whether it is saved is shown, never the value.
pub(crate) struct SecretField {
    pub name: &'static str,
    pub label: &'static str,
    pub hint: &'static str,
    pub set: bool,
}

impl SecretField {
    async fn load(
        st: &AppState,
        name: &'static str,
        label: &'static str,
        hint: &'static str,
    ) -> Self {
        SecretField {
            name,
            label,
            hint,
            set: integrations::get(&st.db, name).await.is_some(),
        }
    }
}

const TIERS: [Tier; 3] = [Tier::Low, Tier::Normal, Tier::High];

/// Approximate size of `ms` of audio at `kbps` (AAC is constant bitrate here).
fn audio_bytes(kbps: u32, ms: i64) -> i64 {
    i64::from(kbps) * 1000 / 8 * ms.max(0) / 1000
}

/// Per-tier (files, bytes) of the transcode cache.
async fn tier_usage(st: &AppState) -> Result<Vec<(String, i64, i64)>, Response> {
    sqlx::query_as("SELECT tier, COUNT(*), COALESCE(SUM(size), 0) FROM transcodes GROUP BY tier")
        .fetch_all(&st.db)
        .await
        .or_fail()
}

#[derive(Deserialize, Default)]
pub(crate) struct TabQ {
    tab: Option<String>,
}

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
    Query(q): Query<TabQ>,
) -> PageResult {
    let pre = transcode::prebuild_tiers(&st).await;
    let per = tier_usage(&st).await?;
    let (tracks, dur_ms): (i64, i64) =
        sqlx::query_as("SELECT COUNT(*), COALESCE(SUM(duration_ms), 0) FROM tracks")
            .fetch_one(&st.db)
            .await
            .or_fail()?;
    let tiers = TIERS
        .iter()
        .map(|t| {
            let kbps = t.kbps().unwrap_or(0);
            let (files, size) = per
                .iter()
                .find(|r| r.0 == t.as_str())
                .map_or((0, 0), |r| (r.1, r.2));
            let (label, use_for) = match t {
                Tier::Low => ("Low", "Mobile data and weak connections"),
                Tier::Normal => ("Normal", "Everyday listening, the app default"),
                _ => ("High", "Good headphones on fast networks"),
            };
            TierCard {
                tier: t.as_str(),
                label,
                kbps,
                use_for,
                prebuilt: pre.contains(t),
                files,
                size: fmt_bytes(size),
                coverage: (files * 100).checked_div(tracks).unwrap_or(0).min(100),
                per_hour: fmt_bytes(audio_bytes(kbps, 3_600_000)),
                full: fmt_bytes(audio_bytes(kbps, dur_ms)),
            }
        })
        .collect();
    let lastfm = vec![
        SecretField::load(
            &st,
            integrations::KEY_LASTFM_KEY,
            "API key",
            "32 characters, shown as “API key” on your Last.fm API account.",
        )
        .await,
        SecretField::load(
            &st,
            integrations::KEY_LASTFM_SECRET,
            "Shared secret",
            "Shown next to the API key. Keep it private.",
        )
        .await,
    ];
    Ok(render(&SettingsPage {
        c: Ctx::new(&st, &a, "settings", &f),
        tab: settings_tab(q.tab.as_deref()),
        tabs: &SETTINGS_TABS,
        tiers,
        tracks,
        library_len: if dur_ms >= 3_600_000 {
            format!("{} h", dur_ms / 3_600_000)
        } else {
            format!("{} min", dur_ms / 60_000)
        },
        cache: fmt_bytes(per.iter().map(|r| r.2).sum()),
        allow_original: setting_bool(&st.db, "allow_original", false).await,
        download_checkin_days: int_setting(&st, "download_checkin_days", 30).await,
        lyrics_online: setting_bool(&st.db, "lyrics_online", true).await,
        metadata_online: setting_bool(&st.db, super::meta::KEY_ONLINE, true).await,
        guest_join_enabled: setting_bool(&st.db, "guest_join_enabled", false).await,
        group_max_members: crate::ws::max_members(&st.db).await,
        group_max_session_minutes: int_setting(&st, "group_max_session_minutes", 480).await,
        update_check: setting_bool(&st.db, update::KEY_CHECK, true).await,
        auto_update: setting_bool(&st.db, update::KEY_AUTO, false).await,
        update: UpdateView::load(&st).await,
        last_check: update::latest(&st)
            .await
            .map(|r| (fmt_time(Some(r.checked_at)), r.version)),
        lastfm_ready: lastfm.iter().all(|s| s.set),
        lastfm,
        webhook_url: integrations::get(&st.db, integrations::KEY_WEBHOOK_URL)
            .await
            .unwrap_or_default(),
        webhook_token: SecretField::load(
            &st,
            integrations::KEY_WEBHOOK_TOKEN,
            "API token",
            "Sent as a Bearer token with the webhook call.",
        )
        .await,
        webhook_get: integrations::webhook_method(&st.db).await == reqwest::Method::GET,
    }))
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
    /// Tab the form was saved from, to come back to it.
    #[serde(default)]
    tab: Option<String>,
}

pub(crate) async fn save_settings(
    State(st): State<AppState>,
    a: Admin,
    Form(f): Form<SettingsForm>,
) -> PageResult {
    // Every checked field is on the general tab: errors go there, success back to the tab.
    let back = |m: &str| {
        let tab = if m.starts_with('!') {
            "general"
        } else {
            settings_tab(f.tab.as_deref())
        };
        super::flash(&st, &format!("/admin/settings?tab={tab}"), m)
    };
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
    let back = |m: &str| super::flash(&st, "/admin/settings?tab=integrations", m);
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

/// Free/total bytes of the filesystem holding `path`.
fn data_disk(path: &std::path::Path) -> Option<(u64, u64)> {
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

pub(crate) struct TierRow {
    pub tier: &'static str,
    pub kbps: u32,
    pub files: i64,
    pub size: String,
    pub prebuilt: bool,
    /// Built share of the library, 0-100.
    pub coverage: i64,
    /// Share of the whole cache, 0-100.
    pub share: i64,
    /// Rough size of the whole library in this tier.
    pub full: String,
    /// Segment of the cache bar: start and width in percent of the cache.
    pub x: f64,
    pub w: f64,
}

/// One recently finished build.
pub(crate) struct RecentBuild {
    pub title: String,
    pub artist: String,
    pub tier: String,
    pub size: String,
    pub ago: String,
}

/// "12 s ago", "5 min ago", "3 h ago", else the date.
fn ago(at: i64) -> String {
    let d = (crate::db::now() - at).max(0);
    match d {
        0..60 => format!("{d} s ago"),
        60..3600 => format!("{} min ago", d / 60),
        3600..86400 => format!("{} h ago", d / 3600),
        _ => fmt_time(Some(at)),
    }
}

/// Rough time left for `pending` builds when `done` finished in the last `secs` seconds.
pub(crate) fn eta(pending: i64, done: i64, secs: i64) -> Option<String> {
    if pending == 0 || done == 0 {
        return None;
    }
    let mins = (pending * secs.max(60) / done + 59) / 60;
    Some(match mins {
        0..2 => "about a minute".into(),
        2..90 => format!("about {mins} min"),
        _ => format!("about {} h", (mins + 59) / 60),
    })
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
    /// Pre-built (track, tier) pairs wanted and done, and done in percent.
    target: i64,
    built: i64,
    progress: i64,
    prebuilt_tiers: usize,
    /// Builds finished in the last hour.
    per_hour: i64,
    eta: Option<String>,
    /// Work is waiting but nothing finished for 10 minutes (builds may be failing).
    stalled: bool,
    recent: Vec<RecentBuild>,
    /// (free, total, cache share of the disk in percent) of the data disk.
    disk: Option<(String, String, i64)>,
}

pub(crate) async fn transcodes(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> PageResult {
    let per = tier_usage(&st).await?;
    let pre = transcode::prebuild_tiers(&st).await;
    let (tracks, dur_ms): (i64, i64) =
        sqlx::query_as("SELECT COUNT(*), COALESCE(SUM(duration_ms), 0) FROM tracks")
            .fetch_one(&st.db)
            .await
            .or_fail()?;
    let total: i64 = per.iter().map(|r| r.2).sum();
    let mut x = 0.0;
    let rows: Vec<TierRow> = TIERS
        .iter()
        .map(|t| {
            let (files, size) = per
                .iter()
                .find(|r| r.0 == t.as_str())
                .map_or((0, 0), |r| (r.1, r.2));
            let w = if total > 0 {
                size as f64 * 100.0 / total as f64
            } else {
                0.0
            };
            let row = TierRow {
                tier: t.as_str(),
                kbps: t.kbps().unwrap_or(0),
                files,
                size: fmt_bytes(size),
                prebuilt: pre.contains(t),
                coverage: (files * 100).checked_div(tracks).unwrap_or(0).min(100),
                share: w.round() as i64,
                full: fmt_bytes(audio_bytes(t.kbps().unwrap_or(0), dur_ms)),
                x,
                w,
            };
            x += w;
            row
        })
        .collect();
    let target = tracks * pre.len() as i64;
    let built: i64 = rows.iter().filter(|r| r.prebuilt).map(|r| r.files).sum();
    let pending = transcode::pending(&st).await.unwrap_or(0);
    let paused = st.transcode.paused.load(Ordering::Relaxed);
    let now = crate::db::now();
    // Rate from the builds of the last 10 minutes (since the first of them, so a worker that
    // just started isn't underestimated).
    let (per_hour, last_10min, first_10min): (i64, i64, Option<i64>) = sqlx::query_as(
        "SELECT COUNT(*), COALESCE(SUM(built_at > ?), 0), MIN(CASE WHEN built_at > ? THEN built_at END) \
         FROM transcodes WHERE built_at > ?",
    )
    .bind(now - 600)
    .bind(now - 600)
    .bind(now - 3600)
    .fetch_one(&st.db)
    .await
    .or_fail()?;
    let recent: Vec<(String, String, String, i64, i64)> = sqlx::query_as(
        "SELECT t.title, a.name, x.tier, x.size, x.built_at FROM transcodes x \
         JOIN tracks t ON t.id = x.track_id JOIN artists a ON a.id = t.artist_id \
         ORDER BY x.built_at DESC, x.track_id DESC LIMIT 8",
    )
    .fetch_all(&st.db)
    .await
    .or_fail()?;
    let disk = data_disk(&st.config.data_dir).map(|(free, size)| {
        (
            fmt_bytes(free as i64),
            fmt_bytes(size as i64),
            (total * 100)
                .checked_div(size as i64)
                .unwrap_or(0)
                .clamp(i64::from(total > 0), 100),
        )
    });
    Ok(render(&TranscodesPage {
        c: Ctx::new(&st, &a, "transcodes", &f),
        rows,
        total: fmt_bytes(total),
        pending,
        paused,
        tracks,
        target,
        built: built.min(target),
        progress: (built * 100).checked_div(target).unwrap_or(100).min(100),
        prebuilt_tiers: pre.len(),
        per_hour,
        eta: eta(pending, last_10min, now - first_10min.unwrap_or(now)),
        stalled: !paused && pending > 0 && last_10min == 0 && tracks > 0,
        recent: recent
            .into_iter()
            .map(|(title, artist, tier, size, at)| RecentBuild {
                title,
                artist,
                tier,
                size: fmt_bytes(size),
                ago: ago(at),
            })
            .collect(),
        disk,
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
        "retry" => {
            transcode::wake(&st);
            back("Failed builds will be tried again.")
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
    /// The message split around search matches: (text, is a match).
    pub parts: Vec<(String, bool)>,
}

#[derive(Deserialize, Default)]
pub(crate) struct LogQ {
    level: Option<String>,
    /// Text search in the message and target (case-insensitive).
    q: Option<String>,
}

/// Lines per level in the whole buffer (unfiltered), for the level filter.
#[derive(Default)]
pub(crate) struct LogCounts {
    pub all: usize,
    pub error: usize,
    pub warn: usize,
    pub info: usize,
}

/// Splits `s` around case-insensitive (ASCII) matches of `needle`.
pub(crate) fn highlight(s: &str, needle: &str) -> Vec<(String, bool)> {
    if needle.is_empty() {
        return vec![(s.to_string(), false)];
    }
    let hay = s.to_ascii_lowercase();
    let needle = needle.to_ascii_lowercase();
    let mut out = Vec::new();
    let mut at = 0;
    while let Some(i) = hay[at..].find(&needle) {
        let (start, end) = (at + i, at + i + needle.len());
        if start > at {
            out.push((s[at..start].to_string(), false));
        }
        out.push((s[start..end].to_string(), true));
        at = end;
    }
    if at < s.len() {
        out.push((s[at..].to_string(), false));
    }
    out
}

fn log_level(class: &str) -> Option<tracing::Level> {
    match class {
        "error" => Some(tracing::Level::ERROR),
        "warn" => Some(tracing::Level::WARN),
        "info" => Some(tracing::Level::INFO),
        _ => None,
    }
}

fn log_class(l: tracing::Level) -> &'static str {
    match l {
        tracing::Level::ERROR => "error",
        tracing::Level::WARN => "warn",
        tracing::Level::INFO => "info",
        _ => "debug",
    }
}

/// "2026-12-10 14:03:27" for a log time.
fn log_time(at: i64) -> String {
    fmt_time(Some(at)).trim_end_matches(" UTC").to_string() + &format!(":{:02}", at.rem_euclid(60))
}

/// The level and text filters as given (unknown level = all, search trimmed).
fn log_filters(q: &LogQ) -> (&'static str, String) {
    let level = q
        .level
        .as_deref()
        .and_then(|l| ["error", "warn", "info"].into_iter().find(|k| *k == l))
        .unwrap_or("");
    let text =
        q.q.as_deref()
            .unwrap_or("")
            .trim()
            .chars()
            .take(200)
            .collect();
    (level, text)
}

/// Lines matching the filters (newest first) and the per-level counts of the whole buffer.
fn log_views(q: &LogQ) -> (Vec<LogView>, LogCounts) {
    let (level, text) = log_filters(q);
    let min = log_level(level);
    let needle = text.to_ascii_lowercase();
    let all = super::logs::recent(None);
    let mut counts = LogCounts {
        all: all.len(),
        ..LogCounts::default()
    };
    for l in &all {
        match l.level {
            tracing::Level::ERROR => counts.error += 1,
            tracing::Level::WARN => counts.warn += 1,
            tracing::Level::INFO => counts.info += 1,
            _ => {}
        }
    }
    let lines = all
        .into_iter()
        .filter(|l| min.is_none_or(|m| l.level <= m))
        .filter(|l| {
            needle.is_empty()
                || l.message.to_ascii_lowercase().contains(&needle)
                || l.target.to_ascii_lowercase().contains(&needle)
        })
        .map(|l| LogView {
            time: log_time(l.at),
            class: log_class(l.level),
            level: l.level.to_string(),
            parts: highlight(&l.message, &text),
            target: l
                .target
                .strip_prefix("mesic_server::")
                .map_or(l.target.clone(), String::from),
        })
        .collect();
    (lines, counts)
}

#[derive(Template)]
#[template(path = "admin/logs.html")]
struct LogsPage {
    c: Ctx,
    lines: Vec<LogView>,
    counts: LogCounts,
    level: &'static str,
    q: String,
    /// The fragment's out-of-band counters are only sent with htmx swaps.
    oob: bool,
}

#[derive(Template)]
#[template(path = "admin/log_lines.html")]
struct LogLines {
    lines: Vec<LogView>,
    counts: LogCounts,
    level: &'static str,
    q: String,
    oob: bool,
}

pub(crate) async fn logs_page(
    State(st): State<AppState>,
    a: Admin,
    Query(q): Query<LogQ>,
) -> Response {
    let (lines, counts) = log_views(&q);
    let (level, q) = log_filters(&q);
    render(&LogsPage {
        c: Ctx::new(&st, &a, "logs", &FlashQ::default()),
        lines,
        counts,
        level,
        q,
        oob: false,
    })
}

pub(crate) async fn log_lines(_a: Admin, Query(q): Query<LogQ>) -> Response {
    let (lines, counts) = log_views(&q);
    let (level, q) = log_filters(&q);
    render(&LogLines {
        lines,
        counts,
        level,
        q,
        oob: true,
    })
}

/// The whole buffer as a text file, oldest first.
pub(crate) async fn log_download(_a: Admin) -> Response {
    let mut out = String::new();
    for l in super::logs::recent(None).into_iter().rev() {
        out.push_str(&format!(
            "{} {:5} {} {}\n",
            log_time(l.at),
            l.level,
            l.target,
            l.message
        ));
    }
    let name = format!(
        "attachment; filename=\"mesic-log-{}.txt\"",
        crate::db::now()
    );
    (
        [
            (
                axum::http::header::CONTENT_TYPE,
                "text/plain; charset=utf-8".to_string(),
            ),
            (axum::http::header::CONTENT_DISPOSITION, name),
            (axum::http::header::CACHE_CONTROL, "no-store".to_string()),
        ],
        out,
    )
        .into_response()
}
