//! Shared application state (`AppState` is a cheap `Arc` clone).
use crate::config::Config;
use mesic_core::ScanStatus;
use sqlx::SqlitePool;
use std::collections::HashMap;
use std::ops::Deref;
use std::sync::atomic::{AtomicBool, AtomicUsize};
use std::sync::{Arc, Mutex};
use std::time::Instant;

#[derive(Clone)]
pub struct AppState(pub Arc<Inner>);

pub struct Inner {
    pub db: SqlitePool,
    pub config: Config,
    /// Live scan progress (read with `state.scan_status()`).
    pub scan: Mutex<ScanStatus>,
    /// Held while a scan runs; `scan_again` requests another pass after the current one.
    pub scan_lock: tokio::sync::Mutex<()>,
    pub scan_again: AtomicBool,
    /// Background transcode job control (pause/resume/wake) and on-the-fly limiter.
    pub transcode: crate::transcode::Control,
    /// Shared HTTP client (rustls) for LRCLIB and scrobbling.
    pub http: reqwest::Client,
    /// Number of stream responses currently being sent.
    pub active_streams: AtomicUsize,
    /// Login attempt counters: key -> (window start, count).
    pub login_attempts: Mutex<HashMap<String, (Instant, u32)>>,
    /// Connect device registry and group play sessions.
    pub hub: crate::ws::Hub,
    /// Scrobble queue worker (library/social features).
    pub social: crate::social::Runtime,
    /// Audio analysis job control and the similarity index cache.
    pub analysis: crate::recommend::Control,
}

impl Deref for AppState {
    type Target = Inner;
    fn deref(&self) -> &Inner {
        &self.0
    }
}

impl AppState {
    pub fn new(db: SqlitePool, config: Config) -> Self {
        let hub = crate::ws::Hub::new(db.clone());
        AppState(Arc::new(Inner {
            hub,
            social: crate::social::Runtime::default(),
            db,
            config,
            scan: Mutex::new(ScanStatus {
                running: false,
                scanned: 0,
                total: 0,
                added: 0,
                updated: 0,
                removed: 0,
                last_finished: None,
            }),
            scan_lock: tokio::sync::Mutex::new(()),
            scan_again: AtomicBool::new(false),
            transcode: crate::transcode::Control::default(),
            http: reqwest::Client::builder()
                .user_agent(concat!("mesic/", env!("CARGO_PKG_VERSION")))
                .timeout(std::time::Duration::from_secs(10))
                .build()
                .expect("http client"),
            active_streams: AtomicUsize::new(0),
            login_attempts: Mutex::new(HashMap::new()),
            analysis: crate::recommend::Control::default(),
        }))
    }

    /// Snapshot of the current scan progress.
    pub fn scan_status(&self) -> ScanStatus {
        self.scan.lock().unwrap().clone()
    }
}
