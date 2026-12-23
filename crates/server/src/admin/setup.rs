//! First-run setup wizard (/admin/setup) and the dashboard "Getting started" checklist.
//!
//! Until onboarding is finished or skipped (`onboarding_done`), full-page admin GETs redirect
//! to the wizard (see [`is_full_page`]); existing installs are marked done by migration 0700.
use super::system::ScanView;
use super::{flash, render, Admin, FlashQ, OrFail, PageResult};
use crate::auth;
use crate::db::{set_setting, setting, setting_bool};
use crate::state::AppState;
use askama::Template;
use axum::extract::{Query, State};
use axum::http::request::Parts;
use axum::http::{header, HeaderMap, Method};
use axum::response::Response;
use axum::Form;
use serde::Deserialize;
use std::path::Path;

/// Set once the wizard's last step is reached or setup is skipped (and by migration 0700 on existing installs).
pub(crate) const KEY_DONE: &str = "onboarding_done";
/// Set when the dashboard "Getting started" checklist is dismissed.
pub(crate) const KEY_CHECKLIST_HIDDEN: &str = "onboarding_checklist_hidden";

const RELEASES: &str = "https://github.com/aka-nahal/mesic/releases/latest";
const STEPS: [&str; 4] = ["Welcome", "Music library", "Connect apps", "Finish"];
/// One line under each step name in the wizard's step list.
const STEP_NOTES: [&str; 4] = [
    "Secure your account",
    "Check the music folder",
    "Server address and apps",
    "A tour of the panel",
];
/// Audio files counted on the library step before giving up (huge libraries).
const COUNT_LIMIT: usize = 50_000;

/// One line per part of the panel: (name, link, what it is for, icon).
const MAP: &[(&str, &str, &str, &str)] = &[
    (
        "Library",
        "/admin/library",
        "Browse artists, albums and tracks; fix tags and covers.",
        "library",
    ),
    (
        "Scan",
        "/admin/scan",
        "Re-read the music folder. Runs by itself when files change.",
        "scan",
    ),
    (
        "Files",
        "/admin/files",
        "Rename, move, copy and delete files in the music and upload folders, and restore them from the trash.",
        "files",
    ),
    (
        "Metadata lookup",
        "/admin/library",
        "On a track or album page: fill in missing tags and covers from MusicBrainz, iTunes or Deezer.",
        "search",
    ),
    (
        "Users",
        "/admin/users",
        "Accounts, roles, signed-in devices and Subsonic app passwords.",
        "users",
    ),
    (
        "Transcodes",
        "/admin/transcodes",
        "Cache of smaller AAC copies for streaming; pause, rebuild or clear it.",
        "transcodes",
    ),
    (
        "Groups",
        "/admin/groups",
        "Live listen-together sessions; end one that is stuck.",
        "groups",
    ),
    (
        "Analysis",
        "/admin/analysis",
        "Audio analysis behind radio, autoplay and mixes.",
        "analysis",
    ),
    (
        "Stats",
        "/admin/stats",
        "Who listens to what: plays, top tracks and artists.",
        "stats",
    ),
    (
        "Logs",
        "/admin/logs",
        "The live server log: first stop when something fails.",
        "logs",
    ),
    (
        "Settings",
        "/admin/settings",
        "Streaming quality, downloads, lyrics, updates, and this wizard.",
        "settings",
    ),
];

/// True when onboarding was finished or skipped.
pub(crate) async fn done(st: &AppState) -> bool {
    setting_bool(&st.db, KEY_DONE, false).await
}

/// True for a full-page admin GET, which goes to the wizard while onboarding is pending.
/// HTMX requests, SSE, assets, fragments and the wizard itself are left alone (non-admin routes
/// such as /api, /rest and /ws never get here: only the admin extractor asks).
pub(crate) fn is_full_page(parts: &Parts) -> bool {
    const EXEMPT: [&str; 6] = [
        "/admin/setup",
        "/admin/assets/",
        "/admin/login",
        "/admin/scan/events",
        "/admin/logs/lines",
        "/admin/meta/cover",
    ];
    let path = parts.uri.path();
    let sse = parts
        .headers
        .get(header::ACCEPT)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|a| a.contains("text/event-stream"));
    parts.method == Method::GET
        && !parts.headers.contains_key("hx-request")
        && !sse
        && path.starts_with("/admin")
        && !EXEMPT.iter().any(|p| path.starts_with(p))
}

/// The URL apps should connect to: PUBLIC_URL, else what the browser used to reach the panel
/// (X-Forwarded-Proto / X-Forwarded-Host from a reverse proxy, else Host). The bool is true
/// when it comes from PUBLIC_URL.
pub(crate) fn server_url(st: &AppState, h: &HeaderMap) -> (String, bool) {
    if !st.config.public_url.is_empty() {
        return (st.config.public_url.clone(), true);
    }
    let first = |k: &str| {
        h.get(k)
            .and_then(|v| v.to_str().ok())
            .and_then(|v| v.split(',').next())
            .map(str::trim)
            .filter(|v| !v.is_empty())
    };
    let proto = match first("x-forwarded-proto") {
        Some(p) if p.eq_ignore_ascii_case("https") => "https",
        _ => "http",
    };
    let host = first("x-forwarded-host")
        .or_else(|| first("host"))
        .map(String::from)
        .unwrap_or_else(|| format!("localhost:{}", st.config.port));
    (format!("{proto}://{host}"), false)
}

// ---------- wizard ----------

/// What the library step shows about MUSIC_DIR.
pub(crate) struct LibraryCheck {
    pub dir: String,
    pub exists: bool,
    pub readable: bool,
    pub writable: bool,
    pub audio_files: usize,
    /// Counting stopped at [`COUNT_LIMIT`].
    pub capped: bool,
    pub tracks: i64,
}

/// `access(2)` for `p` with `mode` (R_OK, W_OK, ...); also catches read-only mounts.
fn access(p: &Path, mode: libc::c_int) -> bool {
    use std::os::unix::ffi::OsStrExt;
    std::ffi::CString::new(p.as_os_str().as_bytes())
        // SAFETY: valid NUL-terminated path; access only reads it.
        .is_ok_and(|c| unsafe { libc::access(c.as_ptr(), mode) } == 0)
}

/// Audio files under `dir` (stops at `limit`).
fn count_audio(dir: &Path, limit: usize) -> usize {
    walkdir::WalkDir::new(dir)
        .follow_links(true)
        .into_iter()
        .filter_map(Result::ok)
        .filter(|e| e.file_type().is_file() && crate::scanner::is_audio(e.path()))
        .take(limit)
        .count()
}

async fn library_check(st: &AppState) -> Result<LibraryCheck, Response> {
    let dir = st.config.music_dir.clone();
    let tracks: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM tracks")
        .fetch_one(&st.db)
        .await
        .or_fail()?;
    tokio::task::spawn_blocking(move || {
        let exists = dir.is_dir();
        let readable = exists && access(&dir, libc::R_OK | libc::X_OK);
        let audio_files = if readable {
            count_audio(&dir, COUNT_LIMIT)
        } else {
            0
        };
        LibraryCheck {
            dir: dir.to_string_lossy().into_owned(),
            exists,
            readable,
            writable: exists && access(&dir, libc::W_OK),
            audio_files,
            capped: audio_files >= COUNT_LIMIT,
            tracks,
        }
    })
    .await
    .or_fail()
}

#[derive(Template)]
#[template(path = "admin/setup.html")]
struct SetupPage {
    step: usize,
    steps: [&'static str; 4],
    notes: [&'static str; 4],
    user: String,
    msg: Option<String>,
    err: bool,
    /// Step 1: this admin still has the password generated at first start.
    generated: bool,
    /// Step 1: ADMIN_PASSWORD is configured.
    from_env: bool,
    /// Step 2 only (walks MUSIC_DIR).
    lib: Option<LibraryCheck>,
    scan: ScanView,
    server_url: String,
    url_from_config: bool,
    releases: &'static str,
    /// Step 3: a freshly generated Subsonic app password, shown once.
    app_password: Option<String>,
    has_app_password: bool,
    map: &'static [(&'static str, &'static str, &'static str, &'static str)],
}

#[derive(Deserialize, Default)]
pub(crate) struct StepQ {
    step: Option<String>,
}

async fn page(
    st: &AppState,
    a: &Admin,
    headers: &HeaderMap,
    step: usize,
    (msg, err): (Option<String>, bool),
    app_password: Option<String>,
) -> PageResult {
    let step = step.clamp(1, STEPS.len());
    let generated = setting(&st.db, auth::KEY_GENERATED_PASSWORD).await == Some(a.0.id.to_string());
    let has_app_password: bool =
        sqlx::query_scalar("SELECT subsonic_password IS NOT NULL FROM users WHERE id = ?")
            .bind(a.0.id)
            .fetch_one(&st.db)
            .await
            .or_fail()?;
    let lib = if step == 2 {
        Some(library_check(st).await?)
    } else {
        None
    };
    let (server_url, url_from_config) = server_url(st, headers);
    Ok(render(&SetupPage {
        step,
        steps: STEPS,
        notes: STEP_NOTES,
        user: a.0.username.clone(),
        msg,
        err,
        generated,
        from_env: st.config.admin_password.is_some(),
        lib,
        scan: ScanView::from(st.scan_status()),
        server_url,
        url_from_config,
        releases: RELEASES,
        app_password,
        has_app_password,
        map: MAP,
    }))
}

/// GET /admin/setup?step=N
pub(crate) async fn wizard(
    State(st): State<AppState>,
    a: Admin,
    headers: HeaderMap,
    Query(q): Query<StepQ>,
    Query(f): Query<FlashQ>,
) -> PageResult {
    let step = q.step.and_then(|s| s.parse().ok()).unwrap_or(1);
    // Reaching the last step finishes setup: its links into the panel would otherwise be sent
    // back to step 1.
    if step >= STEPS.len() && !done(&st).await {
        set_setting(&st.db, KEY_DONE, "true").await.or_fail()?;
        tracing::info!("setup finished by {}", a.0.username);
    }
    let fresh = if step == 3 {
        super::users::take_secret(&headers, a.0.id)
    } else {
        None
    };
    page(&st, &a, &headers, step, f.verify(&st), fresh).await
}

#[derive(Deserialize)]
pub(crate) struct PasswordForm {
    password: String,
    confirm: String,
}

/// Step 1: change the signed-in admin's password (and sign this browser back in).
pub(crate) async fn password(
    State(st): State<AppState>,
    a: Admin,
    headers: HeaderMap,
    Form(f): Form<PasswordForm>,
) -> PageResult {
    let back = "/admin/setup?step=1";
    if f.password != f.confirm {
        return Ok(flash(&st, back, "!The two passwords don't match."));
    }
    match auth::set_password(&st, a.0.id, &f.password).await {
        Ok(()) => {}
        Err(crate::error::AppError::BadRequest(_)) => {
            return Ok(flash(&st, back, "!Password must be at least 4 characters."))
        }
        Err(e) => return Err(super::fail(format!("{e:?}"))),
    }
    tracing::info!("password of '{}' changed in setup", a.0.username);
    // set_password ends every session of the user, this one included: start a new one.
    let cookie = auth::create_session(&st, a.0.id, &headers)
        .await
        .map_err(|e| super::fail(format!("{e:?}")))?;
    let mut r = flash(
        &st,
        "/admin/setup?step=2",
        "Password changed. Other sessions and app logins of this account were signed out.",
    );
    r.headers_mut().insert(header::SET_COOKIE, cookie);
    Ok(r)
}

/// Step 2: start a library scan (progress streams in over the scan SSE).
pub(crate) async fn scan(State(st): State<AppState>, a: Admin) -> Response {
    tracing::info!("scan started by {} (setup)", a.0.username);
    crate::scanner::trigger_scan(&st).await;
    flash(
        &st,
        "/admin/setup?step=2",
        "Scan started. You can go on while it runs.",
    )
}

/// Step 3: generate a Subsonic app password for the signed-in admin, shown once.
pub(crate) async fn app_password(
    State(st): State<AppState>,
    a: Admin,
    headers: HeaderMap,
) -> PageResult {
    let name = a.0.username.clone();
    let (pw, msg) = super::users::subsonic_apply(&st, &name, a.0.id, &name, "generate", "").await?;
    if let Some(pw) = pw {
        // Shown once by the page the redirect lands on, so a reload can't generate another.
        super::users::stash_secret(&headers, a.0.id, pw);
    }
    Ok(flash(&st, "/admin/setup?step=3", msg))
}

/// "Go to dashboard" on the last step.
pub(crate) async fn finish(State(st): State<AppState>, a: Admin) -> PageResult {
    set_setting(&st.db, KEY_DONE, "true").await.or_fail()?;
    tracing::info!("setup finished by {}", a.0.username);
    Ok(flash(&st, "/admin", "Setup finished. Enjoy your music!"))
}

/// "Skip setup" on any step.
pub(crate) async fn skip(State(st): State<AppState>, a: Admin) -> PageResult {
    set_setting(&st.db, KEY_DONE, "true").await.or_fail()?;
    tracing::info!("setup skipped by {}", a.0.username);
    Ok(flash(
        &st,
        "/admin",
        "Setup skipped. You can run it again from Settings.",
    ))
}

// ---------- dashboard checklist ----------

pub(crate) struct CheckItem {
    pub label: &'static str,
    pub href: String,
    pub done: bool,
}

/// The "Getting started" items, detected from real state; None when hidden or all done.
pub(crate) async fn checklist(
    st: &AppState,
    a: &Admin,
) -> Result<Option<Vec<CheckItem>>, Response> {
    if setting_bool(&st.db, KEY_CHECKLIST_HIDDEN, false).await {
        return Ok(None);
    }
    let generated = setting(&st.db, auth::KEY_GENERATED_PASSWORD).await;
    let (tracks, users, connected): (i64, i64, bool) = sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM tracks), (SELECT COUNT(*) FROM users), \
         EXISTS(SELECT 1 FROM users WHERE subsonic_password IS NOT NULL) \
         OR EXISTS(SELECT 1 FROM devices WHERE revoked = 0)",
    )
    .fetch_one(&st.db)
    .await
    .or_fail()?;
    let items = vec![
        CheckItem {
            label: "Replace the generated admin password",
            href: format!(
                "/admin/users/{}",
                generated.clone().unwrap_or_else(|| a.0.id.to_string())
            ),
            done: generated.is_none(),
        },
        CheckItem {
            label: "Add music and scan the library",
            href: "/admin/scan".into(),
            done: tracks > 0,
        },
        CheckItem {
            label: "Set PUBLIC_URL to the address apps use",
            href: "/admin/setup?step=3".into(),
            done: !st.config.public_url.is_empty(),
        },
        CheckItem {
            label: "Create an account for someone else",
            href: "/admin/users".into(),
            done: users > 1,
        },
        CheckItem {
            label: "Connect an app (sign in, or a Subsonic app password)",
            href: format!("/admin/users/{}", a.0.id),
            done: connected,
        },
    ];
    Ok((!items.iter().all(|i| i.done)).then_some(items))
}

/// "Hide" on the dashboard checklist: dismissed for good.
pub(crate) async fn hide_checklist(State(st): State<AppState>, a: Admin) -> PageResult {
    set_setting(&st.db, KEY_CHECKLIST_HIDDEN, "true")
        .await
        .or_fail()?;
    tracing::info!("getting started checklist hidden by {}", a.0.username);
    Ok(flash(
        &st,
        "/admin",
        "Checklist hidden. The setup wizard stays available in Settings.",
    ))
}
