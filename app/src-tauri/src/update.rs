//! Latest GitHub release, for the Android "new APK available" notice (desktop uses the
//! updater plugin; the webview's CSP blocks direct requests to GitHub).
use mesic_api_client::reqwest;
use serde::{Deserialize, Serialize};

const LATEST: &str = "https://api.github.com/repos/aka-nahal/mesic/releases/latest";

#[derive(Serialize, Deserialize)]
pub struct LatestRelease {
    pub tag_name: String,
    #[serde(default)]
    pub html_url: String,
    #[serde(default)]
    pub body: Option<String>,
}

/// The latest published release, or None when there is none yet (404).
#[tauri::command]
pub async fn latest_release() -> Result<Option<LatestRelease>, String> {
    let res = reqwest::Client::new()
        .get(LATEST)
        .header(reqwest::header::USER_AGENT, concat!("Mesic/", env!("CARGO_PKG_VERSION")))
        .header(reqwest::header::ACCEPT, "application/vnd.github+json")
        .timeout(std::time::Duration::from_secs(15))
        .send()
        .await
        .map_err(|e| e.to_string())?;
    if res.status() == reqwest::StatusCode::NOT_FOUND {
        return Ok(None);
    }
    let res = res.error_for_status().map_err(|e| e.to_string())?;
    res.json().await.map(Some).map_err(|e| e.to_string())
}
