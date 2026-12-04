//! Encrypted in-app downloads: queue + resumable worker, licence check-in and lock rules,
//! storage limit, and the offline sync queue for likes and plays.
//!
//! Lock rules (playback via the local server and new downloads both stop):
//! - no download key yet, or the last successful check-in is older than the admin's
//!   `checkin_interval_days`, or the clock went back more than a day (before the last check-in
//!   or the latest time this device has seen) → "checkin"
//!   The check-in state in offline.db is HMAC'd with the download key: edited, it counts as none.
//! - the server refused the check-in (device revoked / user removed) → key wiped, "revoked"
//! - the server says downloads are turned off for the account → "disabled"
//!
//! Honest limit: this stops casual copying of files, not someone with root on the device.
use std::{
    path::PathBuf,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex, OnceLock,
    },
    time::{Duration, Instant},
};

use mesic_api_client::{Client, Error as ApiError};
use mesic_core::{DeviceCheckin, Id, PlayReport, Tier, Track};
use serde::{Deserialize, Serialize};
use serde_json::json;
use tauri::{AppHandle, Emitter};
use tokio::sync::Notify;

use crate::{
    keystore::{pick_key, KeyStore},
    localserver::{Deny, Vault},
    mcache::{random_bytes, Key, Reader, Writer},
    store::{now, Db, DlItem, Job},
};

pub type ClientFn = Arc<dyn Fn() -> Option<Client> + Send + Sync>;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct DlSettings {
    /// Low / Normal / High (Original is not offered for downloads).
    pub tier: Tier,
    pub wifi_only: bool,
    pub auto_liked: bool,
    /// Storage limit in MiB; 0 = no limit. Over the limit, the oldest downloads are removed.
    pub limit_mb: u64,
}

impl Default for DlSettings {
    fn default() -> Self {
        DlSettings { tier: Tier::Normal, wifi_only: true, auto_liked: false, limit_mb: 0 }
    }
}

#[derive(Serialize)]
pub struct DlStatus {
    /// Why downloads are locked: "checkin" | "revoked" | "disabled"; None = unlocked.
    pub locked: Option<&'static str>,
    pub last_checkin: Option<i64>,
    pub checkin_days: i64,
    pub online: bool,
    pub used_bytes: u64,
    pub pending_sync: usize,
    pub settings: DlSettings,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct License {
    pub has_key: bool,
    pub revoked: bool,
    pub allowed: bool,
    pub last_ok: Option<i64>,
    pub days: i64,
    /// Latest clock value seen since the last check-in (only moves forward).
    pub high_water: Option<i64>,
}

/// Check-in state kept in offline.db as signed JSON (see `Downloads::license`).
#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
struct LicState {
    last_ok: i64,
    allowed: bool,
    days: i64,
    high_water: i64,
}

pub fn lock_reason(l: &License, now: i64) -> Option<&'static str> {
    const DAY: i64 = 86_400;
    if l.revoked {
        return Some("revoked");
    }
    let Some(last) = l.last_ok.filter(|_| l.has_key) else { return Some("checkin") };
    if !l.allowed {
        return Some("disabled");
    }
    let rolled_back = now < last - DAY || l.high_water.is_some_and(|h| now < h - DAY);
    if now - last > l.days.max(1) * DAY || rolled_back {
        return Some("checkin");
    }
    None
}

/// Oldest-first ids to remove so finished downloads fit in `limit` bytes. `keep` is never picked.
pub fn pick_evictions(done: &[(Id, i64, u64)], limit: u64, keep: Option<Id>) -> Vec<Id> {
    let mut total: u64 = done.iter().map(|d| d.2).sum();
    let mut by_age: Vec<_> = done.iter().filter(|d| Some(d.0) != keep).collect();
    by_age.sort_by_key(|d| (d.1, d.0));
    let mut out = vec![];
    for (id, _, size) in by_age {
        if total <= limit {
            break;
        }
        total -= size;
        out.push(*id);
    }
    out
}

enum Fail {
    Retry(String),
    Fatal(String),
    Cancelled,
}

fn classify(e: ApiError) -> Fail {
    match e.status() {
        Some(403 | 404 | 410) => Fail::Fatal(e.to_string()),
        _ => Fail::Retry(e.to_string()),
    }
}

pub struct Downloads {
    pub db: Db,
    dir: PathBuf,
    keys: KeyStore,
    key: Mutex<Option<Key>>,
    wake: Notify,
    cellular: AtomicBool,
    online: AtomicBool,
    cancel: AtomicBool,
    current: Mutex<Option<Id>>,
    base_url: OnceLock<String>,
    app: OnceLock<AppHandle>,
}

impl Downloads {
    /// `data_dir`: the app's private data folder. `use_os_keychain`: false in tests.
    pub fn open(data_dir: &std::path::Path, use_os_keychain: bool) -> Result<Arc<Self>, String> {
        let dir = data_dir.join("downloads");
        std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
        let db = Db::open(&data_dir.join("offline.db")).map_err(|e| e.to_string())?;
        let keys = KeyStore::new(data_dir.to_path_buf(), use_os_keychain);
        let latest = db.get("key_fp");
        let key = pick_key(keys.candidates(), latest.as_deref(), |k| Key::from_download_key(k).fingerprint)
            .map(|k| Key::from_download_key(&k));
        let d = Arc::new(Downloads {
            db,
            dir,
            keys,
            key: Mutex::new(key),
            wake: Notify::new(),
            cellular: AtomicBool::new(false),
            online: AtomicBool::new(true),
            cancel: AtomicBool::new(false),
            current: Mutex::new(None),
            base_url: OnceLock::new(),
            app: OnceLock::new(),
        });
        d.remove_orphans();
        Ok(d)
    }

    pub fn attach(&self, app: AppHandle) {
        let _ = self.app.set(app);
    }
    pub fn set_base_url(&self, url: String) {
        let _ = self.base_url.set(url);
    }

    fn emit_changed(&self) {
        if let Some(a) = self.app.get() {
            let _ = a.emit("downloads://changed", ());
        }
    }

    /// Files in the downloads folder the database doesn't know (e.g. after a crash).
    fn remove_orphans(&self) {
        let known: std::collections::HashSet<String> = self.db.files().into_iter().collect();
        for e in std::fs::read_dir(&self.dir).into_iter().flatten().flatten() {
            let name = e.file_name().to_string_lossy().to_string();
            if !known.contains(name.trim_end_matches(".part")) {
                let _ = std::fs::remove_file(e.path());
            }
        }
    }

    fn delete_files(&self, names: &[String]) {
        for n in names {
            let _ = std::fs::remove_file(self.dir.join(n));
            let _ = std::fs::remove_file(self.dir.join(format!("{n}.part")));
        }
    }

    // ---------- licence ----------
    /// The signed check-in state; None without a key or when the stored state was edited.
    fn lic_state(&self) -> Option<LicState> {
        let key = self.key.lock().unwrap().clone()?;
        let body = self.db.get("license")?;
        let tag = self.db.get("license_mac")?;
        key.verify(body.as_bytes(), &tag).then(|| serde_json::from_str(&body).ok()).flatten()
    }
    fn save_lic_state(&self, s: &LicState) {
        let Some(key) = self.key.lock().unwrap().clone() else { return };
        let body = serde_json::to_string(s).unwrap();
        self.db.set("license_mac", key.sign(body.as_bytes()));
        self.db.set("license", body);
    }

    pub fn license(&self) -> License {
        let s = self.lic_state();
        License {
            has_key: self.key.lock().unwrap().is_some(),
            revoked: self.db.get("revoked").is_some(),
            allowed: s.is_none_or(|s| s.allowed),
            last_ok: s.map(|s| s.last_ok),
            days: s.map_or(30, |s| s.days),
            high_water: s.map(|s| s.high_water),
        }
    }
    pub fn locked(&self) -> Option<&'static str> {
        self.locked_at(now())
    }
    /// Lock state at clock value `t`, which also raises the high-water mark (rollback check).
    fn locked_at(&self, t: i64) -> Option<&'static str> {
        if let Some(mut s) = self.lic_state() {
            if t > s.high_water + 60 {
                s.high_water = t;
                self.save_lic_state(&s);
            }
        }
        lock_reason(&self.license(), t)
    }

    /// Applies a check-in answer. Returns whether the server was reachable.
    pub fn apply_checkin(&self, r: &Result<DeviceCheckin, ApiError>) -> bool {
        match r {
            Ok(c) => {
                let key = Key::from_download_key(&c.download_key);
                let same = self.key.lock().unwrap().as_ref().is_some_and(|k| k.fingerprint == key.fingerprint);
                if !same {
                    if let Err(e) = self.keys.set(&c.download_key) {
                        eprintln!("downloads: could not store key: {e}");
                    }
                }
                let stale = self.db.reset_other_keys(&key.fingerprint);
                self.delete_files(&stale);
                self.db.set("key_fp", &key.fingerprint);
                *self.key.lock().unwrap() = Some(key);
                // The server vouched for this moment: the high-water mark restarts here.
                let t = now();
                self.save_lic_state(&LicState { last_ok: t, allowed: c.downloads_allowed, days: c.checkin_interval_days, high_water: t });
                self.db.del("revoked");
                self.online.store(true, Ordering::SeqCst);
            }
            // The refresh token was refused too: device revoked or user removed.
            Err(e) if e.status() == Some(401) => {
                self.keys.delete();
                *self.key.lock().unwrap() = None;
                self.db.set("revoked", 1);
                self.cancel.store(true, Ordering::SeqCst);
                self.online.store(true, Ordering::SeqCst);
            }
            Err(e) => {
                self.online.store(!e.is_network(), Ordering::SeqCst);
                return !e.is_network();
            }
        }
        self.wake.notify_one();
        self.emit_changed();
        true
    }

    pub async fn checkin(&self, c: &Client) -> bool {
        let r = c.checkin().await;
        let ok = self.apply_checkin(&r);
        if r.is_ok() {
            self.flush(c).await;
            if let Err(e) = self.sync_liked(c).await {
                eprintln!("downloads: liked sync: {e}");
            }
        }
        ok
    }

    /// Checks in at launch, then every 24 h (every 10 min while the server is unreachable).
    pub async fn checkin_loop(self: Arc<Self>, client: ClientFn) {
        loop {
            let ok = match client() {
                Some(c) => self.checkin(&c).await,
                None => false,
            };
            tokio::time::sleep(Duration::from_secs(if ok { 24 * 3600 } else { 600 })).await;
        }
    }

    // ---------- settings / status ----------
    pub fn settings(&self) -> DlSettings {
        self.db.get("settings").and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default()
    }
    pub fn set_settings(&self, mut s: DlSettings) {
        if s.tier == Tier::Original {
            s.tier = Tier::High;
        }
        self.db.set("settings", serde_json::to_string(&s).unwrap());
        self.enforce_limit(None);
        self.wake.notify_one();
        self.emit_changed();
    }
    pub fn set_cellular(&self, cellular: bool) {
        self.cellular.store(cellular, Ordering::SeqCst);
        self.wake.notify_one();
    }

    pub fn used_bytes(&self) -> u64 {
        std::fs::read_dir(&self.dir).into_iter().flatten().flatten().filter_map(|e| e.metadata().ok()).map(|m| m.len()).sum()
    }

    pub fn status(&self) -> DlStatus {
        DlStatus {
            locked: self.locked(),
            last_checkin: self.license().last_ok,
            checkin_days: self.license().days,
            online: self.online.load(Ordering::SeqCst),
            used_bytes: self.used_bytes(),
            pending_sync: self.db.pending().len(),
            settings: self.settings(),
        }
    }

    pub fn list(&self) -> Vec<DlItem> {
        self.db.list().unwrap_or_default()
    }

    /// Localhost URL for a finished, unlocked download.
    pub fn local_url(&self, id: Id) -> Option<String> {
        if self.locked().is_some() {
            return None;
        }
        let d = self.db.done(id)?;
        let fp = self.key.lock().unwrap().as_ref()?.fingerprint.clone();
        let base = self.base_url.get()?;
        (d.key_fp == fp && self.dir.join(&d.file).exists()).then(|| format!("{base}{id}.m4a"))
    }

    // ---------- queue ----------
    pub fn add(&self, tracks: &[Track], source: &str) {
        if let Err(e) = self.db.enqueue(tracks, source) {
            eprintln!("downloads: enqueue: {e}");
        }
        self.wake.notify_one();
        self.emit_changed();
    }
    pub fn remove(&self, ids: &[Id]) {
        if self.current.lock().unwrap().is_some_and(|c| ids.contains(&c)) {
            self.cancel.store(true, Ordering::SeqCst);
        }
        let files = self.db.remove(ids);
        self.delete_files(&files);
        self.emit_changed();
    }
    pub fn retry(&self, ids: &[Id]) {
        self.db.retry(ids);
        self.wake.notify_one();
        self.emit_changed();
    }

    /// Logout: every download, the key and the offline queue go.
    pub fn wipe(&self) {
        self.cancel.store(true, Ordering::SeqCst);
        let files = self.db.files();
        self.delete_files(&files);
        self.db.clear();
        self.keys.delete();
        *self.key.lock().unwrap() = None;
        self.emit_changed();
    }

    fn enforce_limit(&self, keep: Option<Id>) {
        let limit = self.settings().limit_mb;
        if limit == 0 {
            return;
        }
        let ids = pick_evictions(&self.db.done_sizes(), limit * 1024 * 1024, keep);
        if !ids.is_empty() {
            let files = self.db.evict(&ids);
            self.delete_files(&files);
        }
    }

    fn ready(&self) -> bool {
        self.locked().is_none() && !(self.settings().wifi_only && self.cellular.load(Ordering::SeqCst))
    }

    // ---------- worker ----------
    pub async fn worker(self: Arc<Self>, client: ClientFn) {
        loop {
            let job = if self.ready() { self.db.next_job(now()) } else { None };
            let (Some(job), Some(c), Some(key)) = (job, client(), self.key.lock().unwrap().clone()) else {
                let wait = self.db.next_retry().map(|t| (t - now()).clamp(1, 60)).unwrap_or(60);
                let _ = tokio::time::timeout(Duration::from_secs(wait as u64), self.wake.notified()).await;
                continue;
            };
            let id = job.track_id;
            self.cancel.store(false, Ordering::SeqCst);
            *self.current.lock().unwrap() = Some(id);
            let r = self.download(&c, &job, &key).await;
            *self.current.lock().unwrap() = None;
            match r {
                Ok((name, size, mime)) => {
                    self.online.store(true, Ordering::SeqCst);
                    if self.db.finish(id, size, &mime, now()) {
                        self.enforce_limit(Some(id));
                    } else {
                        self.delete_files(&[name]); // removed while downloading
                    }
                }
                Err(Fail::Cancelled) => {
                    if self.db.exists(id) {
                        self.db.requeue(id);
                    } else if let Some(f) = job.file {
                        self.delete_files(&[f]);
                    }
                }
                Err(Fail::Retry(e)) => {
                    let delay = (30i64 << job.attempts.min(7)).min(3600);
                    if job.attempts >= 8 {
                        self.db.fail(id, &e);
                    } else {
                        self.db.retry_later(id, now() + delay, &e);
                    }
                }
                Err(Fail::Fatal(e)) => self.db.fail(id, &e),
            }
            self.emit_changed();
        }
    }

    fn stop_requested(&self) -> bool {
        self.cancel.load(Ordering::SeqCst) || !self.ready()
    }

    /// Fetches one track (resuming a `.part` with a Range request) and encrypts it as it arrives.
    async fn download(&self, c: &Client, job: &Job, key: &Key) -> Result<(String, u64, String), Fail> {
        let id = job.track_id;
        let name = match (&job.file, &job.key_fp) {
            (Some(f), Some(fp)) if *fp == key.fingerprint => f.clone(),
            (old, _) => {
                if let Some(f) = old {
                    self.delete_files(std::slice::from_ref(f));
                }
                format!("{}.mcache", random_bytes::<16>().iter().map(|b| format!("{b:02x}")).collect::<String>())
            }
        };
        self.db.start(id, &name, &key.fingerprint);
        self.emit_changed();
        let part = self.dir.join(format!("{name}.part"));
        let io = |e: std::io::Error| Fail::Retry(format!("storage: {e}"));
        let (mut w, mut have) = match Writer::resume(&part, key) {
            Ok(v) => v,
            Err(_) => (Writer::create(&part, key).map_err(io)?, 0),
        };
        let tier = self.settings().tier;
        let url = c.stream_url(id, tier).await.map_err(classify)?.url;
        // Resume one byte early: a .part that already holds the whole track then still gets a
        // 206 stating the size (asking from the very end would be answered 416).
        let from = have.saturating_sub(1);
        let mut skip = have - from;
        let mut resp = match c.fetch_from(&url, from).await {
            // Even that is past the end: the .part is not this track's (e.g. another tier).
            Err(e) if from > 0 && e.status() == Some(416) => {
                (w, have, skip) = (Writer::create(&part, key).map_err(io)?, 0, 0);
                c.fetch_from(&url, 0).await.map_err(classify)?
            }
            r => r.map_err(classify)?,
        };
        if from > 0 && resp.status().as_u16() != 206 {
            (w, have, skip) = (Writer::create(&part, key).map_err(io)?, 0, 0); // range ignored: start over
        }
        let header = |n: &str| resp.headers().get(n).and_then(|v| v.to_str().ok()).map(str::to_string);
        let total = header("content-range")
            .and_then(|r| r.rsplit('/').next()?.parse::<u64>().ok())
            .or_else(|| resp.content_length().map(|l| l + have - skip));
        let mime = header("content-type").filter(|m| m.starts_with("audio/")).unwrap_or_else(|| "audio/mp4".into());
        let mut bytes = have;
        let mut last = Instant::now();
        loop {
            if self.stop_requested() {
                return Err(Fail::Cancelled);
            }
            let chunk = tokio::time::timeout(Duration::from_secs(60), resp.chunk())
                .await
                .map_err(|_| Fail::Retry("download stalled".into()))?
                .map_err(|e| Fail::Retry(e.to_string()))?;
            let Some(chunk) = chunk else { break };
            let drop = skip.min(chunk.len() as u64); // the overlapping byte we already have
            skip -= drop;
            let chunk = chunk.slice(drop as usize..);
            w.write(&chunk).map_err(io)?;
            bytes += chunk.len() as u64;
            if last.elapsed() > Duration::from_millis(300) {
                last = Instant::now();
                self.db.progress(id, bytes, total);
                if let Some(a) = self.app.get() {
                    let _ = a.emit("downloads://progress", json!({ "id": id, "bytes": bytes, "total": total }));
                }
            }
        }
        if total.is_some_and(|t| t != bytes) {
            return Err(Fail::Retry(format!("incomplete download ({bytes} of {} bytes)", total.unwrap_or(0))));
        }
        w.finish().map_err(io)?;
        let fin = self.dir.join(&name);
        std::fs::rename(&part, &fin).map_err(io)?;
        let size = std::fs::metadata(&fin).map(|m| m.len()).unwrap_or(0);
        Ok((name, size, mime))
    }

    // ---------- offline likes / plays ----------
    fn liked_cache(&self) -> Vec<Track> {
        self.db.get("liked_cache").and_then(|s| serde_json::from_str(&s).ok()).unwrap_or_default()
    }
    fn set_liked_cache(&self, v: &[Track]) {
        self.db.set("liked_cache", serde_json::to_string(v).unwrap());
    }
    fn update_liked_cache(&self, id: Id, liked: bool) {
        let mut v = self.liked_cache();
        v.retain(|t| t.id != id);
        if liked {
            if let Some(mut t) = self.db.track(id) {
                t.liked = true;
                v.insert(0, t);
            }
        }
        self.set_liked_cache(&v);
    }

    /// Liked songs; offline, the last list seen plus offline changes.
    pub async fn liked(&self, c: &Client) -> Result<Vec<Track>, String> {
        match c.liked().await {
            Ok(v) => {
                self.set_liked_cache(&v);
                Ok(v)
            }
            Err(e) if e.is_network() => {
                self.online.store(false, Ordering::SeqCst);
                Ok(self.liked_cache())
            }
            Err(e) => Err(e.to_string()),
        }
    }

    pub async fn set_liked(self: &Arc<Self>, c: &Client, id: Id, liked: bool) -> Result<(), String> {
        match c.set_liked(id, liked).await {
            Ok(()) => {
                self.update_liked_cache(id, liked);
                if self.settings().auto_liked {
                    let (me, c) = (self.clone(), c.clone());
                    tauri::async_runtime::spawn(async move { me.sync_liked(&c).await });
                }
                Ok(())
            }
            Err(e) if e.is_network() => {
                self.online.store(false, Ordering::SeqCst);
                self.db.push_pending("like", &json!({ "id": id, "liked": liked }), Some(id));
                self.update_liked_cache(id, liked);
                self.emit_changed();
                Ok(())
            }
            Err(e) => Err(e.to_string()),
        }
    }

    pub async fn report_play(&self, c: &Client, r: &PlayReport) -> Result<(), String> {
        match c.report_play(r).await {
            Ok(()) => Ok(()),
            Err(e) if e.is_network() => {
                self.online.store(false, Ordering::SeqCst);
                self.db.push_pending("play", &serde_json::to_value(r).unwrap(), None);
                self.emit_changed();
                Ok(())
            }
            Err(e) => Err(e.to_string()),
        }
    }

    /// Sends likes and plays recorded offline, oldest first; stops at the first network error.
    pub async fn flush(&self, c: &Client) {
        for (pid, kind, body) in self.db.pending() {
            let r = match kind.as_str() {
                "like" => c.set_liked(body["id"].as_i64().unwrap_or(0), body["liked"].as_bool().unwrap_or(false)).await,
                "play" => match serde_json::from_value::<PlayReport>(body) {
                    Ok(p) => c.report_play(&p).await,
                    Err(_) => Ok(()),
                },
                _ => Ok(()),
            };
            match r {
                Err(e) if e.is_network() => return,
                Err(e) => eprintln!("sync: dropping {kind}: {e}"),
                Ok(()) => {}
            }
            self.db.drop_pending(pid);
        }
        self.emit_changed();
    }

    /// Auto-download Liked Songs: queue new likes, drop auto-downloads that were unliked.
    pub async fn sync_liked(&self, c: &Client) -> Result<(), String> {
        if !self.settings().auto_liked {
            return Ok(());
        }
        let liked = c.liked().await.map_err(|e| e.to_string())?;
        self.set_liked_cache(&liked);
        let new: Vec<Track> = liked.iter().filter(|t| !self.db.known(t.id)).cloned().collect();
        let gone: Vec<Id> = self.db.liked_sourced().into_iter().filter(|id| !liked.iter().any(|t| t.id == *id)).collect();
        if !gone.is_empty() {
            self.remove(&gone);
        }
        if !new.is_empty() {
            self.add(&new, "liked");
        }
        Ok(())
    }
}

impl Vault for Downloads {
    fn open(&self, id: Id) -> Result<(Reader, String), Deny> {
        if self.locked().is_some() {
            return Err(Deny::Locked);
        }
        let key = self.key.lock().unwrap().clone().ok_or(Deny::Locked)?;
        let d = self.db.done(id).ok_or(Deny::NotFound)?;
        if d.key_fp != key.fingerprint {
            return Err(Deny::NotFound);
        }
        let r = Reader::open(&self.dir.join(&d.file), &key).map_err(|_| Deny::NotFound)?;
        Ok((r, d.mime))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const DAY: i64 = 86_400;
    fn lic(last_ok: Option<i64>) -> License {
        License { has_key: true, revoked: false, allowed: true, last_ok, days: 30, high_water: last_ok }
    }

    #[test]
    fn lock_rules() {
        let now = 1_000 * DAY;
        assert_eq!(lock_reason(&lic(Some(now - DAY)), now), None);
        assert_eq!(lock_reason(&lic(Some(now - 30 * DAY)), now), None);
        assert_eq!(lock_reason(&lic(Some(now - 30 * DAY - 1)), now), Some("checkin"));
        assert_eq!(lock_reason(&lic(None), now), Some("checkin"));
        assert_eq!(lock_reason(&lic(Some(now + 2 * DAY)), now), Some("checkin"), "clock moved back");
        assert_eq!(lock_reason(&License { has_key: false, ..lic(Some(now)) }, now), Some("checkin"));
        assert_eq!(lock_reason(&License { allowed: false, ..lic(Some(now)) }, now), Some("disabled"));
        assert_eq!(lock_reason(&License { revoked: true, ..lic(Some(now)) }, now), Some("revoked"));
        assert_eq!(lock_reason(&License { days: 7, ..lic(Some(now - 8 * DAY)) }, now), Some("checkin"));
        // Checked in at `now`, used until now + 31 days (high-water mark), clock set back to `now`.
        let rolled = License { high_water: Some(now + 31 * DAY), ..lic(Some(now)) };
        assert_eq!(lock_reason(&rolled, now), Some("checkin"), "clock rolled back below the high-water mark");
        assert_eq!(lock_reason(&License { high_water: Some(now + DAY), ..lic(Some(now)) }, now), None, "a day of slack");
    }

    #[test]
    fn clock_rollback_and_edited_db_stay_locked() {
        let dir = crate::mcache::tests::tmp("x").parent().unwrap().to_path_buf();
        let d = Downloads::open(&dir, false).unwrap();
        d.apply_checkin(&checkin("KEY", true));
        let t = now();
        assert_eq!(d.locked_at(t), None);
        // Time passes (seen by the app), then the clock is set back to the check-in time.
        assert_eq!(d.locked_at(t + 31 * DAY), Some("checkin"));
        assert_eq!(d.locked_at(t), Some("checkin"), "rollback must not unlock");
        assert_eq!(d.locked_at(t + 10 * DAY), Some("checkin"));
        // A successful check-in vouches for the current time again.
        d.apply_checkin(&checkin("KEY", true));
        assert_eq!(d.locked(), None);

        // Editing offline.db (fresh check-in date, downloads re-allowed) doesn't verify: locked.
        d.apply_checkin(&checkin("KEY", false));
        assert_eq!(d.locked(), Some("disabled"));
        let body = d.db.get("license").unwrap().replace("\"allowed\":false", "\"allowed\":true");
        d.db.set("license", body);
        assert_eq!(d.locked(), Some("checkin"));
        for k in ["license", "license_mac"] {
            d.db.del(k);
        }
        d.db.set("last_ok", now());
        assert_eq!(d.locked(), Some("checkin"), "plain values are not trusted");
    }

    /// A stale keychain-style key next to the server's latest: the latest (by fingerprint) is used.
    #[test]
    fn reopens_with_the_latest_key() {
        let dir = crate::mcache::tests::tmp("x").parent().unwrap().to_path_buf();
        let d = Downloads::open(&dir, false).unwrap();
        d.apply_checkin(&checkin("K2", true));
        drop(d);
        let d = Downloads::open(&dir, false).unwrap();
        assert_eq!(d.key.lock().unwrap().as_ref().unwrap().fingerprint, Key::from_download_key("K2").fingerprint);
        assert_eq!(d.locked(), None);
    }

    #[test]
    fn evicts_oldest_first() {
        let done = [(1, 300, 40), (2, 100, 40), (3, 200, 40), (4, 400, 40)];
        assert_eq!(pick_evictions(&done, 160, None), Vec::<Id>::new());
        assert_eq!(pick_evictions(&done, 100, None), vec![2, 3]);
        assert_eq!(pick_evictions(&done, 50, Some(2)), vec![3, 1, 4]);
    }

    fn track(id: Id) -> Track {
        serde_json::from_value(json!({"id": id, "title": "T", "artist_id": 1, "artist": "A", "album_id": 1, "album": "B",
            "track_no": null, "disc_no": null, "year": null, "genre": null, "duration_ms": 1000, "cover_id": null, "gain_db": null, "liked": false}))
        .unwrap()
    }

    fn checkin(key: &str, allowed: bool) -> Result<DeviceCheckin, ApiError> {
        Ok(DeviceCheckin { device_id: "d".into(), download_key: key.into(), downloads_allowed: allowed, checkin_interval_days: 30, server_time: 0 })
    }

    #[test]
    fn checkin_unlocks_and_revocation_locks() {
        let dir = crate::mcache::tests::tmp("x").parent().unwrap().to_path_buf();
        let d = Downloads::open(&dir, false).unwrap();
        d.set_base_url("http://127.0.0.1:1/t/".into());
        assert_eq!(d.locked(), Some("checkin"));
        assert!(d.apply_checkin(&checkin("KEY", true)));
        assert_eq!(d.locked(), None);

        // Pretend track 5 finished downloading with this key.
        d.add(&[track(5)], "manual");
        let fp = d.key.lock().unwrap().clone().unwrap().fingerprint;
        let key = d.key.lock().unwrap().clone().unwrap();
        let name = "abc.mcache";
        crate::mcache::tests::encrypt(&dir.join("downloads").join(name), &key, b"hello");
        d.db.start(5, name, &fp);
        assert!(d.db.finish(5, 100, "audio/mp4", now()));
        assert_eq!(d.local_url(5).as_deref(), Some("http://127.0.0.1:1/t/5.m4a"));
        assert!(Vault::open(&*d, 5).is_ok());

        // Admin turns downloads off for the account.
        d.apply_checkin(&checkin("KEY", false));
        assert_eq!(d.locked(), Some("disabled"));
        assert!(d.local_url(5).is_none());

        // Device revoked: key wiped, locked, local server refuses.
        assert!(d.apply_checkin(&Err(ApiError::Status { status: 401, body: String::new() })));
        assert_eq!(d.locked(), Some("revoked"));
        assert!(matches!(Vault::open(&*d, 5), Err(Deny::Locked)));
        assert!(KeyStore::new(dir.clone(), false).get().is_none());

        // Signed in again with a new key: old files can't be decrypted, so they are queued again.
        d.apply_checkin(&checkin("NEW", true));
        assert_eq!(d.locked(), None);
        assert!(d.local_url(5).is_none());
        assert_eq!(d.list()[0].state, "queued");
        assert!(!dir.join("downloads").join(name).exists());
    }

    #[test]
    fn offline_queue_coalesces_likes() {
        let dir = crate::mcache::tests::tmp("x").parent().unwrap().to_path_buf();
        let d = Downloads::open(&dir, false).unwrap();
        d.db.push_pending("like", &json!({"id": 3, "liked": true}), Some(3));
        d.db.push_pending("play", &json!({"track_id": 3, "listened_ms": 1, "skipped": false, "played_at": 1}), None);
        d.db.push_pending("like", &json!({"id": 3, "liked": false}), Some(3));
        let p = d.db.pending();
        assert_eq!(p.len(), 2);
        assert_eq!((p[1].1.as_str(), p[1].2["liked"].as_bool()), ("like", Some(false)));
    }

    /// Stream server for track 5 with Range support (416 past the end, like the real one).
    /// Answers `n` requests and returns the Range starts it saw.
    async fn track_server(body: Vec<u8>, n: usize) -> (std::net::SocketAddr, tokio::task::JoinHandle<Vec<usize>>) {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = l.local_addr().unwrap();
        let srv = tokio::spawn(async move {
            let mut ranges = vec![];
            for _ in 0..n {
                let (mut s, _) = l.accept().await.unwrap();
                let mut buf = vec![0; 4096];
                let n = s.read(&mut buf).await.unwrap();
                let req = String::from_utf8_lossy(&buf[..n]).to_lowercase();
                let (head, out) = if req.starts_with("get /api/v1/tracks/5/stream-url?tier=normal") {
                    let j = br#"{"url":"/api/v1/stream/5?sig=x","expires_at":9999999999}"#.to_vec();
                    ("200 OK\r\ncontent-type: application/json".to_string(), j)
                } else {
                    let from: usize = req.split("range: bytes=").nth(1).and_then(|r| r.split('-').next()?.parse().ok()).unwrap_or(0);
                    ranges.push(from);
                    if from >= body.len() {
                        (format!("416 Range Not Satisfiable\r\ncontent-range: bytes */{}", body.len()), vec![])
                    } else {
                        (format!("206 Partial Content\r\ncontent-type: audio/mp4\r\ncontent-range: bytes {from}-{}/{}", body.len() - 1, body.len()), body[from..].to_vec())
                    }
                };
                let resp = format!("HTTP/1.1 {head}\r\ncontent-length: {}\r\nconnection: close\r\n\r\n", out.len());
                s.write_all(resp.as_bytes()).await.unwrap();
                s.write_all(&out).await.unwrap();
            }
            ranges
        });
        (addr, srv)
    }

    /// A previous run left `stored` bytes of track 5 in a .part file; downloads it to the end.
    async fn resume(data: &[u8], stored: usize, requests: usize) -> (Vec<usize>, Result<Vec<u8>, String>) {
        let (addr, srv) = track_server(data.to_vec(), requests).await;
        let dir = crate::mcache::tests::tmp("x").parent().unwrap().to_path_buf();
        let d = Downloads::open(&dir, false).unwrap();
        d.apply_checkin(&checkin("KEY", true));
        let key = d.key.lock().unwrap().clone().unwrap();
        d.add(&[track(5)], "manual");
        let name = "resume.mcache";
        let mut w = Writer::create(&dir.join("downloads").join(format!("{name}.part")), &key).unwrap();
        w.write(&data[..stored]).unwrap();
        drop(w);
        d.db.start(5, name, &key.fingerprint);
        d.db.requeue(5);

        let pair = r#"{"access_token":"a","refresh_token":"r","expires_in":900,"device_id":"d","user":{"id":1,"username":"u","role":"user"}}"#;
        let c = Client::new(&format!("http://{addr}"), Some(serde_json::from_str(pair).unwrap())).unwrap();
        let job = d.db.next_job(now()).unwrap();
        assert_eq!(job.file.as_deref(), Some(name));
        let out = match d.download(&c, &job, &key).await {
            Ok((n, size, mime)) => {
                assert_eq!((n.as_str(), mime.as_str()), (name, "audio/mp4"));
                assert!(size > data.len() as u64);
                Ok(Reader::open(&dir.join("downloads").join(name), &key).unwrap().range(0, u64::MAX).unwrap())
            }
            Err(Fail::Retry(e) | Fail::Fatal(e)) => Err(e),
            Err(Fail::Cancelled) => Err("cancelled".into()),
        };
        (srv.await.unwrap(), out)
    }

    /// An interrupted download resumes with a Range request and ends up byte-identical.
    #[tokio::test]
    async fn resumes_interrupted_download_with_range() {
        use crate::mcache::CHUNK;
        let data = crate::mcache::tests::sample(3 * CHUNK + 1234);
        // Two chunks and a bit were stored; only the sealed chunks count.
        let (ranges, out) = resume(&data, 2 * CHUNK + 999, 2).await;
        assert_eq!(ranges, vec![2 * CHUNK - 1], "resumes one byte early");
        assert!(out.unwrap() == data);
    }

    /// Interrupted after the last full chunk of a track whose size is a multiple of the chunk
    /// size: the .part already holds everything, and the resume must finish it (not loop on 416).
    #[tokio::test]
    async fn resume_with_the_whole_track_stored_finishes() {
        use crate::mcache::CHUNK;
        let data = crate::mcache::tests::sample(2 * CHUNK);
        let (ranges, out) = resume(&data, 2 * CHUNK, 2).await;
        assert_eq!(ranges, vec![2 * CHUNK - 1]);
        assert!(out.unwrap() == data);
    }
}
