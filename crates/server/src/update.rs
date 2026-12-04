//! Update check (GitHub releases) and optional self-deploy through a Coolify deploy webhook.
//!
//! Once a day the server asks GitHub for the latest release. When it is newer than this build,
//! the admin dashboard shows a banner. "Update now" (or the `auto_update` setting, once per
//! version) first checks that the release's image exists on GHCR, then calls the deploy webhook,
//! which makes Coolify pull `ghcr.io/aka-nahal/mesic:stable` and restart the container.
use crate::db::{now, set_setting, setting, setting_bool};
use crate::state::AppState;
use serde::{Deserialize, Serialize};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::Duration;

pub const VERSION: &str = env!("CARGO_PKG_VERSION");
/// Git commit the binary was built from (`GIT_SHA` build arg in the image), if known.
pub const COMMIT: Option<&str> = option_env!("GIT_SHA");

pub const KEY_CHECK: &str = "update_check";
pub const KEY_AUTO: &str = "auto_update";
const KEY_LATEST: &str = "update_latest";
const KEY_LAST_DEPLOY: &str = "update_last_deploy";
const KEY_AUTO_DONE: &str = "update_auto_deployed";

const DAY: Duration = Duration::from_secs(86_400);

#[derive(Debug, Clone)]
pub struct UpdateConfig {
    pub github_api_url: String,
    pub ghcr_url: String,
    /// `owner/name` on GitHub and GHCR.
    pub repo: String,
    pub webhook_url: Option<String>,
    pub webhook_token: Option<String>,
    /// Coolify's `/api/v1/deploy` is POST in current v4 releases: its routes/api.php answers GET
    /// with 405 "This endpoint has changed to a POST request" (older v4 betas used GET).
    /// Source: github.com/coollabsio/coolify routes/api.php and openapi.json (`/deploy`: post).
    pub webhook_method: reqwest::Method,
}

impl UpdateConfig {
    pub fn from_env() -> Self {
        let env = |k: &str| std::env::var(k).ok().filter(|v| !v.trim().is_empty());
        let url = |k: &str, d: &str| {
            env(k)
                .unwrap_or_else(|| d.into())
                .trim_end_matches('/')
                .to_string()
        };
        UpdateConfig {
            github_api_url: url("GITHUB_API_URL", "https://api.github.com"),
            ghcr_url: url("GHCR_URL", "https://ghcr.io"),
            repo: "aka-nahal/mesic".into(),
            webhook_url: env("UPDATE_WEBHOOK_URL"),
            webhook_token: env("UPDATE_WEBHOOK_TOKEN"),
            webhook_method: env("UPDATE_WEBHOOK_METHOD")
                .and_then(|m| reqwest::Method::from_bytes(m.trim().to_uppercase().as_bytes()).ok())
                .unwrap_or(reqwest::Method::POST),
        }
    }
}

/// The latest published release seen on GitHub.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Release {
    /// "X.Y.Z" (no leading v).
    pub version: String,
    pub url: String,
    pub notes: String,
    pub checked_at: i64,
}

/// Outcome of the last deploy trigger (shown on the dashboard).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct DeployResult {
    pub at: i64,
    pub version: String,
    pub ok: bool,
    pub message: String,
}

/// Update state, held in `AppState`.
pub struct Runtime {
    cfg: Mutex<UpdateConfig>,
    latest: Mutex<Option<Release>>,
    last_deploy: Mutex<Option<DeployResult>>,
    loaded: AtomicBool,
    started: AtomicBool,
    /// One deploy trigger at a time.
    deploying: tokio::sync::Mutex<()>,
}

impl Default for Runtime {
    fn default() -> Self {
        Runtime {
            cfg: Mutex::new(UpdateConfig::from_env()),
            latest: Mutex::new(None),
            last_deploy: Mutex::new(None),
            loaded: AtomicBool::new(false),
            started: AtomicBool::new(false),
            deploying: tokio::sync::Mutex::new(()),
        }
    }
}

impl Runtime {
    pub fn config(&self) -> UpdateConfig {
        self.cfg.lock().unwrap().clone()
    }
    /// Replaces the endpoints (tests).
    pub fn set_config(&self, c: UpdateConfig) {
        *self.cfg.lock().unwrap() = c;
    }
    pub fn webhook_configured(&self) -> bool {
        let c = self.cfg.lock().unwrap();
        c.webhook_url.is_some() && c.webhook_token.is_some()
    }
}

/// "v1.2.3" / "1.2.3" -> (1, 2, 3). Pre-releases ("1.2.3-rc.1") and anything else -> None.
pub fn parse_version(tag: &str) -> Option<(u64, u64, u64)> {
    let mut it = tag.strip_prefix('v').unwrap_or(tag).split('.');
    let mut n = || it.next()?.parse::<u64>().ok();
    let v = (n()?, n()?, n()?);
    it.next().is_none().then_some(v)
}

/// True when `candidate` is a release version greater than `current`.
pub fn is_newer(candidate: &str, current: &str) -> bool {
    match (parse_version(candidate), parse_version(current)) {
        (Some(a), Some(b)) => a > b,
        (Some(_), None) => true,
        _ => false,
    }
}

async fn load(st: &AppState) {
    if st.update.loaded.swap(true, Ordering::SeqCst) {
        return;
    }
    let latest: Option<Release> = setting(&st.db, KEY_LATEST)
        .await
        .and_then(|v| serde_json::from_str(&v).ok());
    let last: Option<DeployResult> = setting(&st.db, KEY_LAST_DEPLOY)
        .await
        .and_then(|v| serde_json::from_str(&v).ok());
    // A check that finished meanwhile wins over the stored copy.
    if let Some(l) = latest {
        st.update.latest.lock().unwrap().get_or_insert(l);
    }
    if let Some(l) = last {
        st.update.last_deploy.lock().unwrap().get_or_insert(l);
    }
}

/// The latest release seen, if any check has succeeded.
pub async fn latest(st: &AppState) -> Option<Release> {
    load(st).await;
    st.update.latest.lock().unwrap().clone()
}

/// The latest release when it is newer than this build.
pub async fn available(st: &AppState) -> Option<Release> {
    latest(st).await.filter(|r| is_newer(&r.version, VERSION))
}

pub async fn last_deploy(st: &AppState) -> Option<DeployResult> {
    load(st).await;
    st.update.last_deploy.lock().unwrap().clone()
}

#[derive(Deserialize)]
struct GhRelease {
    tag_name: String,
    #[serde(default)]
    html_url: String,
    #[serde(default)]
    body: Option<String>,
    #[serde(default)]
    draft: bool,
    #[serde(default)]
    prerelease: bool,
}

/// Asks GitHub for the latest release and stores it. `None` (and nothing stored) when there is
/// no usable release yet (404, draft, pre-release, odd tag) or GitHub can't be reached.
pub async fn check(st: &AppState) -> Option<Release> {
    load(st).await;
    let cfg = st.update.config();
    let url = format!("{}/repos/{}/releases/latest", cfg.github_api_url, cfg.repo);
    let res = st
        .http
        .get(&url)
        .header(reqwest::header::USER_AGENT, format!("Mesic/{VERSION}"))
        .header(reqwest::header::ACCEPT, "application/vnd.github+json")
        .send()
        .await;
    let r = match res {
        Ok(r) if r.status().is_success() => r,
        Ok(r) => {
            tracing::debug!("update check: GitHub answered {}", r.status());
            return None;
        }
        Err(e) => {
            tracing::debug!("update check: {e}");
            return None;
        }
    };
    let gh: GhRelease = r.json().await.ok()?;
    if gh.draft || gh.prerelease {
        return None;
    }
    parse_version(&gh.tag_name)?;
    let rel = Release {
        version: gh.tag_name.trim_start_matches('v').to_string(),
        url: gh.html_url,
        notes: gh.body.unwrap_or_default(),
        checked_at: now(),
    };
    *st.update.latest.lock().unwrap() = Some(rel.clone());
    if let Ok(j) = serde_json::to_string(&rel) {
        let _ = set_setting(&st.db, KEY_LATEST, &j).await;
    }
    if is_newer(&rel.version, VERSION) {
        tracing::info!(
            "update: Mesic {} is available (running {VERSION})",
            rel.version
        );
    }
    Some(rel)
}

/// Whether `ghcr.io/<repo>:<version>` exists (anonymous pull token, then a manifest HEAD).
pub async fn image_exists(st: &AppState, version: &str) -> anyhow::Result<bool> {
    let cfg = st.update.config();
    #[derive(Deserialize)]
    struct Token {
        token: String,
    }
    let t: Token = st
        .http
        .get(format!("{}/token", cfg.ghcr_url))
        .query(&[("scope", format!("repository:{}:pull", cfg.repo))])
        .send()
        .await?
        .error_for_status()?
        .json()
        .await?;
    let res = st
        .http
        .head(format!("{}/v2/{}/manifests/{version}", cfg.ghcr_url, cfg.repo))
        .bearer_auth(t.token)
        .header(
            reqwest::header::ACCEPT,
            "application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, \
             application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json",
        )
        .send()
        .await?;
    match res.status() {
        s if s.is_success() => Ok(true),
        reqwest::StatusCode::NOT_FOUND => Ok(false),
        s => anyhow::bail!("registry answered {s}"),
    }
}

#[derive(Debug, PartialEq)]
pub enum Deploy {
    /// UPDATE_WEBHOOK_URL / UPDATE_WEBHOOK_TOKEN not set.
    NotConfigured,
    /// Nothing newer than this build.
    UpToDate,
    /// The release image is not on GHCR yet (CI still building).
    ImageMissing(String),
    /// The webhook was called (`ok` = 2xx); also stored as the last result.
    Triggered(DeployResult),
}

/// Triggers a deploy of the newest release (image check, then the webhook).
pub async fn deploy(st: &AppState, by: &str) -> Deploy {
    if !st.update.webhook_configured() {
        return Deploy::NotConfigured;
    }
    let Some(rel) = available(st).await else {
        return Deploy::UpToDate;
    };
    let _guard = st.update.deploying.lock().await;
    match image_exists(st, &rel.version).await {
        Ok(true) => {}
        Ok(false) => return Deploy::ImageMissing(rel.version),
        Err(e) => {
            tracing::warn!("update: image check for {} failed: {e}", rel.version);
            return Deploy::ImageMissing(rel.version);
        }
    }
    let cfg = st.update.config();
    let (Some(url), Some(token)) = (cfg.webhook_url, cfg.webhook_token) else {
        return Deploy::NotConfigured;
    };
    let res = st
        .http
        .request(cfg.webhook_method.clone(), &url)
        .bearer_auth(token)
        .timeout(Duration::from_secs(30))
        .send()
        .await;
    let (ok, message) = match res {
        Ok(r) if r.status().is_success() => (true, "deploy webhook accepted".to_string()),
        Ok(r) => {
            let s = r.status();
            let body: String = r
                .text()
                .await
                .unwrap_or_default()
                .chars()
                .take(200)
                .collect();
            (
                false,
                format!("deploy webhook answered {s}: {}", body.trim()),
            )
        }
        Err(e) => (false, format!("deploy webhook failed: {e}")),
    };
    let result = DeployResult {
        at: now(),
        version: rel.version.clone(),
        ok,
        message,
    };
    if ok {
        tracing::info!(
            "update: deploy of {} triggered by {by} ({} {url_host})",
            rel.version,
            cfg.webhook_method,
            url_host = host_of(&url)
        );
    } else {
        tracing::warn!(
            "update: deploy of {} triggered by {by} failed: {}",
            rel.version,
            result.message
        );
    }
    if ok {
        let _ = set_setting(&st.db, KEY_AUTO_DONE, &rel.version).await;
    }
    *st.update.last_deploy.lock().unwrap() = Some(result.clone());
    if let Ok(j) = serde_json::to_string(&result) {
        let _ = set_setting(&st.db, KEY_LAST_DEPLOY, &j).await;
    }
    Deploy::Triggered(result)
}

fn host_of(url: &str) -> &str {
    url.split_once("://")
        .map_or(url, |x| x.1)
        .split(['/', '?'])
        .next()
        .unwrap_or("")
}

/// One background pass: check (if enabled), then auto-deploy once per new version.
/// Returns true when an auto-deploy is still pending (image not built yet), to retry sooner.
pub async fn tick(st: &AppState) -> bool {
    if !setting_bool(&st.db, KEY_CHECK, true).await {
        return false;
    }
    check(st).await;
    if !setting_bool(&st.db, KEY_AUTO, false).await || !st.update.webhook_configured() {
        return false;
    }
    let Some(rel) = available(st).await else {
        return false;
    };
    if setting(&st.db, KEY_AUTO_DONE).await.as_deref() == Some(rel.version.as_str()) {
        return false;
    }
    match deploy(st, "auto-update").await {
        Deploy::Triggered(_) => {
            let _ = set_setting(&st.db, KEY_AUTO_DONE, &rel.version).await;
            false
        }
        Deploy::ImageMissing(_) => true,
        _ => false,
    }
}

/// Starts the daily check (first run one minute after start; idempotent).
pub fn spawn(st: &AppState) {
    if st.update.started.swap(true, Ordering::SeqCst) {
        return;
    }
    let st = st.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_secs(60)).await;
        loop {
            let pending = tick(&st).await;
            tokio::time::sleep(if pending {
                Duration::from_secs(3600)
            } else {
                DAY
            })
            .await;
        }
    });
}

#[derive(Serialize, utoipa::ToSchema)]
pub struct VersionInfo {
    pub version: &'static str,
    pub commit: Option<&'static str>,
}

/// Server version and build commit (no auth).
#[utoipa::path(get, path = "/api/v1/version", tag = "system", security(()), responses((status = 200, body = VersionInfo)))]
pub async fn version() -> axum::Json<VersionInfo> {
    axum::Json(VersionInfo {
        version: VERSION,
        commit: COMMIT.filter(|c| !c.is_empty()),
    })
}
