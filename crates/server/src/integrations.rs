//! Keys for outside services (Last.fm, the Coolify deploy webhook), set in the admin panel under
//! Settings, Integrations. They live in the `settings` table and are read each time they are
//! used, so a change applies without a restart. The panel never shows the secret values back.
use crate::db::{set_setting, setting};
use sqlx::SqlitePool;

pub const KEY_LASTFM_KEY: &str = "lastfm_api_key";
pub const KEY_LASTFM_SECRET: &str = "lastfm_api_secret";
pub const KEY_WEBHOOK_URL: &str = "update_webhook_url";
pub const KEY_WEBHOOK_TOKEN: &str = "update_webhook_token";
pub const KEY_WEBHOOK_METHOD: &str = "update_webhook_method";
/// Set once the old environment variables have been looked at (see [`import_env`]).
const KEY_ENV_IMPORTED: &str = "integrations_env_imported";

/// Environment variables that used to hold these values, with the setting each moved to.
pub const LEGACY_ENV: [(&str, &str); 5] = [
    ("LASTFM_API_KEY", KEY_LASTFM_KEY),
    ("LASTFM_API_SECRET", KEY_LASTFM_SECRET),
    ("UPDATE_WEBHOOK_URL", KEY_WEBHOOK_URL),
    ("UPDATE_WEBHOOK_TOKEN", KEY_WEBHOOK_TOKEN),
    ("UPDATE_WEBHOOK_METHOD", KEY_WEBHOOK_METHOD),
];

/// A stored value, trimmed; `None` when unset or empty.
pub async fn get(db: &SqlitePool, key: &str) -> Option<String> {
    setting(db, key)
        .await
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty())
}

/// Last.fm (API key, shared secret); `None` = Last.fm disabled.
pub async fn lastfm(db: &SqlitePool) -> Option<(String, String)> {
    let key = get(db, KEY_LASTFM_KEY).await?;
    let secret = get(db, KEY_LASTFM_SECRET).await?;
    Some((key, secret))
}

#[derive(Debug, Clone)]
pub struct Webhook {
    pub url: String,
    pub token: String,
    /// Coolify's `/api/v1/deploy` is POST in current v4 releases: its routes/api.php answers GET
    /// with 405 "This endpoint has changed to a POST request" (older v4 betas used GET).
    /// Source: github.com/coollabsio/coolify routes/api.php and openapi.json (`/deploy`: post).
    pub method: reqwest::Method,
}

/// "POST" / "GET" (any case); anything else is refused.
pub fn parse_method(s: &str) -> Option<reqwest::Method> {
    match s.trim().to_ascii_uppercase().as_str() {
        "POST" => Some(reqwest::Method::POST),
        "GET" => Some(reqwest::Method::GET),
        _ => None,
    }
}

pub async fn webhook_method(db: &SqlitePool) -> reqwest::Method {
    get(db, KEY_WEBHOOK_METHOD)
        .await
        .and_then(|m| parse_method(&m))
        .unwrap_or(reqwest::Method::POST)
}

/// The deploy webhook, when both its URL and API token are set.
pub async fn webhook(db: &SqlitePool) -> Option<Webhook> {
    let url = get(db, KEY_WEBHOOK_URL).await?;
    let token = get(db, KEY_WEBHOOK_TOKEN).await?;
    Some(Webhook {
        url,
        token,
        method: webhook_method(db).await,
    })
}

/// Whether `v` is acceptable for `key` (secrets: printable ASCII; URL: http(s); method: GET/POST).
pub fn validate(key: &str, v: &str) -> Result<(), &'static str> {
    match key {
        KEY_WEBHOOK_URL => {
            let ok = v.len() <= 2048
                && reqwest::Url::parse(v)
                    .is_ok_and(|u| matches!(u.scheme(), "http" | "https") && u.has_host());
            ok.then_some(()).ok_or("must be an http(s) URL")
        }
        KEY_WEBHOOK_METHOD => parse_method(v).map(|_| ()).ok_or("must be POST or GET"),
        _ => (v.len() <= 512 && v.chars().all(|c| c.is_ascii_graphic()))
            .then_some(())
            .ok_or("must be printable ASCII without spaces, at most 512 characters"),
    }
}

/// One-time move of the old environment variables into the settings: on the first start with
/// this version, each variable that is set fills its setting if that is still empty. Later
/// starts only warn that the variables are ignored. Returns the names imported.
pub async fn import_env(
    db: &SqlitePool,
    env: impl Fn(&str) -> Option<String>,
) -> sqlx::Result<Vec<&'static str>> {
    let env = |k: &str| {
        env(k)
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty())
    };
    let set: Vec<(&'static str, &'static str, String)> = LEGACY_ENV
        .iter()
        .filter_map(|&(name, key)| env(name).map(|v| (name, key, v)))
        .collect();
    if setting(db, KEY_ENV_IMPORTED).await.is_some() {
        for (name, ..) in &set {
            tracing::warn!(
                "{name} is ignored: set it in the admin panel under Settings, Integrations, and remove the variable"
            );
        }
        return Ok(Vec::new());
    }
    let mut imported = Vec::new();
    for (name, key, v) in set {
        if get(db, key).await.is_some() {
            tracing::warn!(
                "{name} is ignored (already set in Settings, Integrations); remove the variable"
            );
        } else if let Err(e) = validate(key, &v) {
            tracing::warn!("{name} not imported: {e}");
        } else {
            set_setting(db, key, &v).await?;
            tracing::warn!(
                "{name} is deprecated: its value was copied to Settings, Integrations in the admin panel; remove the variable"
            );
            imported.push(name);
        }
    }
    set_setting(db, KEY_ENV_IMPORTED, "1").await?;
    Ok(imported)
}
