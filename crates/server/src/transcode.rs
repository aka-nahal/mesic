//! AAC/.m4a transcodes: on-demand builds and the low-priority background pre-build job.
use crate::db::{now, setting};
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use mesic_core::{Id, Tier};
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;
use tokio::sync::{watch, Notify, Semaphore};

/// Max concurrent on-the-fly transcodes for stream requests.
pub const LIVE_TRANSCODES: usize = 2;

pub struct Control {
    /// When true, background workers idle (on-the-fly transcodes still run).
    pub paused: AtomicBool,
    wake: Notify,
    claimed: Mutex<HashSet<(Id, Tier)>>,
    /// Builds that failed (background or on demand); cleared by [`wake`] (after a scan or a
    /// settings change), so a broken file isn't re-transcoded on every request.
    failed: Mutex<HashSet<(Id, Tier)>>,
    /// Builds running now; the receiver's `changed()` returns once the build is over.
    inflight: Mutex<HashMap<(Id, Tier), watch::Receiver<()>>>,
    pub live: Arc<Semaphore>,
}

/// A running build of one (track, tier): other requests wait for it instead of starting a
/// second ffmpeg. Dropping it ends the build's registration and wakes the waiters.
pub struct Building {
    state: AppState,
    key: (Id, Tier),
    _done: watch::Sender<()>,
}

impl Drop for Building {
    fn drop(&mut self) {
        self.state
            .transcode
            .inflight
            .lock()
            .unwrap()
            .remove(&self.key);
    }
}

/// Registers a build of (track, tier); `None` when one is already running.
pub fn begin_build(state: &AppState, track_id: Id, tier: Tier) -> Option<Building> {
    let mut m = state.transcode.inflight.lock().unwrap();
    if m.contains_key(&(track_id, tier)) {
        return None;
    }
    let (tx, rx) = watch::channel(());
    m.insert((track_id, tier), rx);
    Some(Building {
        state: state.clone(),
        key: (track_id, tier),
        _done: tx,
    })
}

/// Waits until the running build of (track, tier), if any, is over.
pub async fn wait_build(state: &AppState, track_id: Id, tier: Tier) {
    let rx = state
        .transcode
        .inflight
        .lock()
        .unwrap()
        .get(&(track_id, tier))
        .cloned();
    if let Some(mut rx) = rx {
        let _ = rx.changed().await;
    }
}

/// Whether building (track, tier) failed before (see `Control::failed`).
pub fn has_failed(state: &AppState, track_id: Id, tier: Tier) -> bool {
    state
        .transcode
        .failed
        .lock()
        .unwrap()
        .contains(&(track_id, tier))
}

pub fn mark_failed(state: &AppState, track_id: Id, tier: Tier) {
    state
        .transcode
        .failed
        .lock()
        .unwrap()
        .insert((track_id, tier));
}

impl Default for Control {
    fn default() -> Self {
        Control {
            paused: AtomicBool::new(false),
            wake: Notify::new(),
            claimed: Default::default(),
            failed: Default::default(),
            inflight: Default::default(),
            live: Arc::new(Semaphore::new(LIVE_TRANSCODES)),
        }
    }
}

/// Pauses the background job.
pub fn pause(state: &AppState) {
    state.transcode.paused.store(true, Ordering::Relaxed);
}

/// Resumes the background job.
pub fn resume(state: &AppState) {
    state.transcode.paused.store(false, Ordering::Relaxed);
    wake(state);
}

/// Wakes idle workers (call after a scan or settings change).
pub fn wake(state: &AppState) {
    state.transcode.failed.lock().unwrap().clear();
    state.transcode.wake.notify_waiters();
}

/// Path of a built tier file.
pub fn tier_path(state: &AppState, track_id: Id, tier: Tier) -> PathBuf {
    state
        .config
        .transcodes_dir()
        .join(track_id.to_string())
        .join(format!("{}.m4a", tier.as_str()))
}

/// Tiers to pre-build: the `prebuild_tiers` setting (comma list) or PREBUILD_TIERS.
pub async fn prebuild_tiers(state: &AppState) -> Vec<Tier> {
    match setting(&state.db, "prebuild_tiers").await {
        Some(s) => crate::config::parse_tiers(&s),
        None => state.config.prebuild_tiers.clone(),
    }
}

/// Deletes all files and rows of one tier (they are rebuilt if still in the pre-build list). Returns rows removed.
pub async fn clear_tier(state: &AppState, tier: Tier) -> AppResult<u64> {
    let ids: Vec<Id> = sqlx::query_scalar("SELECT track_id FROM transcodes WHERE tier = ?")
        .bind(tier.as_str())
        .fetch_all(&state.db)
        .await?;
    for id in &ids {
        let _ = tokio::fs::remove_file(tier_path(state, *id, tier)).await;
    }
    sqlx::query("DELETE FROM transcodes WHERE tier = ?")
        .bind(tier.as_str())
        .execute(&state.db)
        .await?;
    wake(state);
    Ok(ids.len() as u64)
}

/// Deletes every transcode so the background job rebuilds the pre-build tiers.
pub async fn rebuild_all(state: &AppState) -> AppResult<()> {
    for t in [Tier::Low, Tier::Normal, Tier::High] {
        clear_tier(state, t).await?;
    }
    Ok(())
}

/// Removes a track's transcode files and rows (e.g. after its source changed).
pub async fn remove_track(state: &AppState, track_id: Id) -> anyhow::Result<()> {
    let _ =
        tokio::fs::remove_dir_all(state.config.transcodes_dir().join(track_id.to_string())).await;
    sqlx::query("DELETE FROM transcodes WHERE track_id = ?")
        .bind(track_id)
        .execute(&state.db)
        .await?;
    Ok(())
}

/// Total bytes of built transcodes.
pub async fn cache_size(state: &AppState) -> AppResult<i64> {
    Ok(
        sqlx::query_scalar("SELECT COALESCE(SUM(size), 0) FROM transcodes")
            .fetch_one(&state.db)
            .await?,
    )
}

/// Number of (track, tier) pre-builds still missing.
pub async fn pending(state: &AppState) -> AppResult<i64> {
    let mut n = 0;
    for t in prebuild_tiers(state).await {
        let c: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM tracks t WHERE NOT EXISTS (SELECT 1 FROM transcodes x WHERE x.track_id = t.id AND x.tier = ?)")
            .bind(t.as_str()).fetch_one(&state.db).await?;
        n += c;
    }
    Ok(n)
}

fn nice_available() -> bool {
    static NICE: OnceLock<bool> = OnceLock::new();
    *NICE.get_or_init(|| {
        std::process::Command::new("nice")
            .arg("true")
            .status()
            .map(|s| s.success())
            .unwrap_or(false)
    })
}

/// An ffmpeg run for one (track, tier): source and encoder output options.
pub(crate) struct Job {
    pub src: String,
    pub out: PathBuf,
    /// Temp path of the faststart file (renamed to `out` by [`finish`]).
    pub tmp: PathBuf,
    /// Output options (codec, bitrate, rate) shared by every output of the run.
    pub enc: Vec<String>,
}

/// Sample rate of transcoded tiers for a source at `source_rate`: 48 kHz for the 8 kHz family
/// (48, 96, 192 kHz, ...), else 44.1 kHz.
pub fn output_sample_rate(source_rate: Option<i64>) -> u32 {
    if source_rate.is_some_and(|r| r > 0 && r % 8000 == 0) {
        48000
    } else {
        44100
    }
}

/// Looks up the source of `track_id` and prepares the paths and encoder options for `tier`.
pub(crate) async fn job(state: &AppState, track_id: Id, tier: Tier) -> AppResult<Job> {
    let kbps = tier
        .kbps()
        .ok_or_else(|| AppError::BadRequest("tier has no transcode".into()))?;
    let (src, sr): (String, Option<i64>) =
        sqlx::query_as("SELECT path, sample_rate FROM tracks WHERE id = ?")
            .bind(track_id)
            .fetch_optional(&state.db)
            .await?
            .ok_or(AppError::NotFound)?;
    let out = tier_path(state, track_id, tier);
    tokio::fs::create_dir_all(out.parent().unwrap()).await?;
    let tmp = out.with_extension(format!("m4a.tmp-{}", crate::auth::random_token(6)));
    let ar = output_sample_rate(sr).to_string();
    let enc = [
        "-vn",
        "-map",
        "0:a:0",
        "-map_metadata",
        "-1",
        "-c:a",
        "aac",
        "-b:a",
        &format!("{kbps}k"),
        "-ar",
        ar.as_str(),
    ]
    .map(String::from)
    .to_vec();
    Ok(Job { src, out, tmp, enc })
}

/// ffmpeg reading the job's source (`nice -n 19` when `low_priority`); outputs are appended by the caller.
pub(crate) fn command(state: &AppState, j: &Job, low_priority: bool) -> tokio::process::Command {
    let mut cmd = if low_priority && nice_available() {
        let mut c = tokio::process::Command::new("nice");
        c.args(["-n", "19", &state.config.ffmpeg]);
        c
    } else {
        tokio::process::Command::new(&state.config.ffmpeg)
    };
    cmd.args(["-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i"])
        .arg(&j.src)
        .stdin(std::process::Stdio::null())
        .kill_on_drop(true);
    cmd
}

/// Appends the faststart file output (the cached tier file) to `cmd`.
pub(crate) fn faststart_output(cmd: &mut tokio::process::Command, j: &Job) {
    cmd.args(&j.enc)
        .args(["-movflags", "+faststart", "-f", "mp4"])
        .arg(&j.tmp);
}

/// Error for a failed ffmpeg run (temp file removed).
pub(crate) async fn failure(
    j: &Job,
    track_id: Id,
    res: std::io::Result<std::process::Output>,
) -> AppError {
    let _ = tokio::fs::remove_file(&j.tmp).await;
    let msg: String = match res {
        Ok(o) => String::from_utf8_lossy(&o.stderr)
            .chars()
            .take(500)
            .collect(),
        Err(e) => e.to_string(),
    };
    anyhow::anyhow!("ffmpeg failed for track {track_id}: {msg}").into()
}

/// Transcodes `track_id` to `tier` (temp file + atomic rename) and records it. `low_priority` runs ffmpeg under `nice -n 19`.
pub async fn build_tier(
    state: &AppState,
    track_id: Id,
    tier: Tier,
    low_priority: bool,
) -> AppResult<PathBuf> {
    let j = job(state, track_id, tier).await?;
    let mut cmd = command(state, &j, low_priority);
    faststart_output(&mut cmd, &j);
    let res = cmd.output().await;
    if !matches!(&res, Ok(o) if o.status.success()) {
        return Err(failure(&j, track_id, res).await);
    }
    finish(state, &j, track_id, tier).await
}

/// Moves a finished build into place and records it.
pub(crate) async fn finish(
    state: &AppState,
    j: &Job,
    track_id: Id,
    tier: Tier,
) -> AppResult<PathBuf> {
    let (tmp, out) = (&j.tmp, j.out.clone());
    tokio::fs::rename(tmp, &out).await?;
    let size = tokio::fs::metadata(&out).await?.len() as i64;
    sqlx::query(
        "INSERT OR REPLACE INTO transcodes(track_id, tier, size, built_at) VALUES (?, ?, ?, ?)",
    )
    .bind(track_id)
    .bind(tier.as_str())
    .bind(size)
    .bind(now())
    .execute(&state.db)
    .await?;
    Ok(out)
}

/// Starts TRANSCODE_WORKERS background workers.
pub fn spawn_workers(state: &AppState) {
    for _ in 0..state.config.transcode_workers {
        tokio::spawn(worker(state.clone()));
    }
}

async fn next_job(state: &AppState) -> anyhow::Result<Option<(Id, Tier)>> {
    for tier in prebuild_tiers(state).await {
        let ids: Vec<Id> = sqlx::query_scalar(
            "SELECT id FROM tracks t WHERE NOT EXISTS (SELECT 1 FROM transcodes x WHERE x.track_id = t.id AND x.tier = ?) ORDER BY id LIMIT 64",
        )
        .bind(tier.as_str()).fetch_all(&state.db).await?;
        let failed = state.transcode.failed.lock().unwrap();
        let inflight = state.transcode.inflight.lock().unwrap();
        let mut claimed = state.transcode.claimed.lock().unwrap();
        if let Some(id) = ids.into_iter().find(|id| {
            !failed.contains(&(*id, tier))
                && !claimed.contains(&(*id, tier))
                && !inflight.contains_key(&(*id, tier))
        }) {
            claimed.insert((id, tier));
            return Ok(Some((id, tier)));
        }
    }
    Ok(None)
}

async fn worker(state: AppState) {
    loop {
        let job = if state.transcode.paused.load(Ordering::Relaxed) {
            None
        } else {
            next_job(&state).await.unwrap_or_else(|e| {
                tracing::warn!("transcode queue: {e:#}");
                None
            })
        };
        let Some((id, tier)) = job else {
            let _ = tokio::time::timeout(Duration::from_secs(300), state.transcode.wake.notified())
                .await;
            continue;
        };
        // An on-demand build of the same file may have started meanwhile.
        if let Some(_building) = begin_build(&state, id, tier) {
            if !tier_path(&state, id, tier).exists() {
                if let Err(e) = build_tier(&state, id, tier, true).await {
                    tracing::warn!("transcode {id}/{}: {e:?}", tier.as_str());
                    mark_failed(&state, id, tier);
                }
            }
        }
        state.transcode.claimed.lock().unwrap().remove(&(id, tier));
    }
}
