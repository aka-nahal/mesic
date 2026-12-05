//! Background audio analysis with bliss-audio (pure-Rust symphonia decoding, no ffmpeg libs).
//!
//! A tokio task picks tracks without an `analysis` row and hands each to a short-lived
//! `std::thread` running at the lowest priority (SCHED_IDLE + nice 19 + idle I/O class on Linux),
//! which runs `mesic-server analyze-audio <file>` as a child process (inheriting that priority).
//! The child keeps bliss' decoder/FFT memory (tens of MB, fragmented over several malloc arenas)
//! out of the server, so RSS falls straight back after each track, and a crashing decoder can't
//! take the server down. It never competes with scanning or streaming. Failures are recorded
//! (vector NULL). Transient ones (the child or ffmpeg couldn't start, timeout, killed by a
//! signal) are retried up to [`MAX_ATTEMPTS`] times with a growing pause; the rest wait for the
//! file to change or for the admin's "Retry failed" button ([`retry_failed`]).
//! Progress survives restarts because the job simply resumes with tracks that have no row.
use super::engine::{self, DIM};
use super::Control;
use crate::db::{now, set_setting, setting};
use crate::state::AppState;
use mesic_core::{AnalysisStatus, Id};
use std::collections::{HashSet, VecDeque};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

pub const MAX_WORKERS: u32 = 8;
const KEY_PAUSED: &str = "analysis_paused";
const KEY_WORKERS: &str = "analysis_workers";
/// The similarity index is dropped after this long without use (keeps idle RSS low).
const INDEX_IDLE: Duration = Duration::from_secs(600);
/// Attempts for a track whose analysis keeps failing transiently.
pub const MAX_ATTEMPTS: i64 = 3;

/// Whether an analysis error is likely to go away on its own (worth retrying).
pub fn is_transient(e: &str) -> bool {
    ["spawn", "thread:", "timed out", "signal"]
        .iter()
        .any(|k| e.contains(k))
}

/// Forgets every failed analysis so the job tries those tracks again (admin action).
pub async fn retry_failed(st: &AppState) -> sqlx::Result<u64> {
    let n = sqlx::query("DELETE FROM analysis WHERE vector IS NULL")
        .execute(&st.db)
        .await?
        .rows_affected();
    refresh_counts(st).await;
    st.analysis.wake.notify_one();
    Ok(n)
}

/// Snapshot for the admin panel.
pub fn status(st: &AppState) -> AnalysisStatus {
    let c = &st.analysis;
    AnalysisStatus {
        running: c.in_flight.load(Ordering::Relaxed) > 0,
        paused: c.paused.load(Ordering::Relaxed),
        analyzed: c.analyzed.load(Ordering::Relaxed),
        total: c.total.load(Ordering::Relaxed),
        failed: c.failed.load(Ordering::Relaxed),
        workers: c.workers.load(Ordering::Relaxed) as u32,
    }
}

/// Pauses the job (tracks in progress finish). Persisted, so it stays paused after a restart.
pub async fn pause(st: &AppState) -> sqlx::Result<()> {
    st.analysis.paused.store(true, Ordering::Relaxed);
    st.analysis.wake.notify_one();
    set_setting(&st.db, KEY_PAUSED, "true").await
}

/// Resumes the job.
pub async fn resume(st: &AppState) -> sqlx::Result<()> {
    st.analysis.paused.store(false, Ordering::Relaxed);
    st.analysis.wake.notify_one();
    set_setting(&st.db, KEY_PAUSED, "false").await
}

/// Sets the number of parallel analyses (clamped to 1..=8, persisted); returns the value used.
pub async fn set_workers(st: &AppState, n: u32) -> sqlx::Result<u32> {
    let n = n.clamp(1, MAX_WORKERS);
    st.analysis.workers.store(n as usize, Ordering::Relaxed);
    st.analysis.wake.notify_one();
    set_setting(&st.db, KEY_WORKERS, &n.to_string()).await?;
    Ok(n)
}

/// Wakes the job now (e.g. after a scan) instead of at its next periodic check.
pub fn wake(st: &AppState) {
    st.analysis.wake.notify_one();
}

/// `ANALYSIS_WORKERS` env, default 1.
pub fn env_workers() -> usize {
    std::env::var("ANALYSIS_WORKERS")
        .ok()
        .and_then(|v| v.trim().parse::<u32>().ok())
        .unwrap_or(1)
        .clamp(1, MAX_WORKERS) as usize
}

async fn refresh_counts(st: &AppState) {
    let r: Option<(i64, i64, i64)> = sqlx::query_as(
        "SELECT (SELECT COUNT(*) FROM tracks), (SELECT COUNT(*) FROM analysis WHERE vector IS NOT NULL), \
         (SELECT COUNT(*) FROM analysis WHERE vector IS NULL)",
    )
    .fetch_optional(&st.db)
    .await
    .ok()
    .flatten();
    if let Some((t, a, f)) = r {
        let c = &st.analysis;
        c.total.store(t as u64, Ordering::Relaxed);
        c.analyzed.store(a as u64, Ordering::Relaxed);
        c.failed.store(f as u64, Ordering::Relaxed);
    }
}

type Outcome = (Id, Result<Vec<f32>, String>);

/// The job loop (runs for the life of the process).
pub(super) async fn run(st: AppState) {
    let c: &Control = &st.analysis;
    if let Some(p) = setting(&st.db, KEY_PAUSED).await {
        c.paused.store(p == "true", Ordering::Relaxed);
    }
    if let Some(n) = setting(&st.db, KEY_WORKERS)
        .await
        .and_then(|v| v.parse::<u32>().ok())
    {
        c.workers
            .store(n.clamp(1, MAX_WORKERS) as usize, Ordering::Relaxed);
    }
    refresh_counts(&st).await;
    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<Outcome>();
    let mut queue: VecDeque<(Id, String)> = VecDeque::new();
    let mut in_flight: HashSet<Id> = HashSet::new();
    let mut worked = false;
    let mut last_scan = st.scan_status().last_finished;
    let exe = if c.in_process.load(Ordering::Relaxed) {
        None
    } else {
        std::env::current_exe().ok()
    };
    loop {
        let paused = c.paused.load(Ordering::Relaxed);
        if !paused {
            if queue.is_empty() {
                // New tracks, plus transient failures whose back-off (5 min, then 30) is over.
                queue = sqlx::query_as::<_, (Id, String)>(
                    "SELECT t.id, t.path FROM tracks t WHERE NOT EXISTS \
                     (SELECT 1 FROM analysis a WHERE a.track_id = t.id) OR EXISTS \
                     (SELECT 1 FROM analysis a WHERE a.track_id = t.id AND a.vector IS NULL AND a.transient = 1 \
                      AND a.attempts < ?1 AND a.analyzed_at <= ?2 - CASE a.attempts WHEN 1 THEN 300 ELSE 1800 END) \
                     ORDER BY t.id LIMIT 32",
                )
                .bind(MAX_ATTEMPTS)
                .bind(now())
                .fetch_all(&st.db)
                .await
                .unwrap_or_default()
                .into_iter()
                .filter(|(id, _)| !in_flight.contains(id))
                .collect();
            }
            while in_flight.len() < c.workers.load(Ordering::Relaxed).max(1) {
                let Some((id, path)) = queue.pop_front() else {
                    break;
                };
                in_flight.insert(id);
                start(id, path, st.config.ffmpeg.clone(), exe.clone(), tx.clone());
            }
        }
        c.in_flight.store(in_flight.len(), Ordering::Relaxed);
        if in_flight.is_empty() {
            if worked {
                // Batch done: count, drop the stale index, hand freed decoder memory back to the OS.
                worked = false;
                refresh_counts(&st).await;
                c.drop_index();
                trim();
                tracing::info!(
                    "audio analysis idle: {} analysed, {} failed",
                    c.analyzed.load(Ordering::Relaxed),
                    c.failed.load(Ordering::Relaxed)
                );
            }
            if c.drop_index_if_idle(INDEX_IDLE) {
                trim();
            }
            // Idle: look again on wake, when a scan finishes, or after a minute.
            let until = Instant::now() + Duration::from_secs(60);
            loop {
                if tokio::time::timeout(Duration::from_secs(5), c.wake.notified())
                    .await
                    .is_ok()
                {
                    break;
                }
                let scan = st.scan_status();
                if !scan.running && scan.last_finished != last_scan {
                    last_scan = scan.last_finished;
                    break;
                }
                if Instant::now() > until {
                    break;
                }
            }
            continue;
        }
        tokio::select! {
            Some((id, res)) = rx.recv() => {
                in_flight.remove(&id);
                worked = true;
                let (vector, error) = match res {
                    Ok(v) => (Some(engine::encode(&v)), None),
                    Err(e) => {
                        tracing::debug!("analysis of track {id} failed: {e}");
                        (None, Some(e))
                    }
                };
                let transient = error.as_deref().is_some_and(is_transient);
                // Fails harmlessly if the track was deleted meanwhile.
                let _ = sqlx::query("INSERT INTO analysis(track_id, vector, error, analyzed_at, attempts, transient) VALUES (?, ?, ?, ?, 1, ?) \
                    ON CONFLICT(track_id) DO UPDATE SET vector = excluded.vector, error = excluded.error, analyzed_at = excluded.analyzed_at, \
                    transient = excluded.transient, attempts = analysis.attempts + 1")
                    .bind(id).bind(vector).bind(error).bind(now()).bind(transient).execute(&st.db).await;
                refresh_counts(&st).await;
            }
            _ = c.wake.notified() => {}
        }
    }
}

fn start(
    id: Id,
    path: String,
    ffmpeg: String,
    exe: Option<PathBuf>,
    tx: tokio::sync::mpsc::UnboundedSender<Outcome>,
) {
    let t2 = tx.clone();
    let spawned = std::thread::Builder::new()
        .name("analysis".into())
        .spawn(move || {
            lowest_priority();
            let t = Instant::now();
            let res = match &exe {
                Some(exe) => analyze_in_child(exe, &path, &ffmpeg),
                None => analyze_file(Path::new(&path), &ffmpeg),
            };
            tracing::debug!("analysed {path} in {:?}", t.elapsed());
            let _ = tx.send((id, res));
        });
    if let Err(e) = spawned {
        let _ = t2.send((id, Err(format!("thread: {e}"))));
    }
}

/// Longest a single file may take before its child is killed.
const CHILD_TIMEOUT: Duration = Duration::from_secs(600);

fn analyze_in_child(exe: &Path, path: &str, ffmpeg: &str) -> Result<Vec<f32>, String> {
    let mut child = std::process::Command::new(exe)
        .args(["analyze-audio", path, ffmpeg])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .env("RUST_LOG", "error")
        .spawn()
        .map_err(|e| format!("spawn: {e}"))?;
    let started = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(s)) => break s,
            Ok(None) if started.elapsed() > CHILD_TIMEOUT => {
                let _ = child.kill();
                let _ = child.wait();
                return Err("analysis timed out".into());
            }
            Ok(None) => std::thread::sleep(Duration::from_millis(50)),
            Err(e) => return Err(e.to_string()),
        }
    };
    let mut out = String::new();
    if let Some(mut s) = child.stdout.take() {
        let _ = s.read_to_string(&mut out);
    }
    if status.success() {
        serde_json::from_str::<Vec<f32>>(out.trim())
            .map_err(|e| format!("bad analyser output: {e}"))
            .and_then(check)
    } else if out.trim().is_empty() {
        Err(format!("analyser exited with {status}"))
    } else {
        Err(out.trim().to_string())
    }
}

/// Entry point of `mesic-server analyze-audio <file> [ffmpeg]`: prints the feature vector as a
/// JSON array (exit 0) or the error (exit 2).
pub fn analyze_cli(args: &[String]) -> ! {
    lowest_priority();
    let Some(path) = args.first() else {
        eprintln!("usage: mesic-server analyze-audio <file> [ffmpeg]");
        std::process::exit(2);
    };
    let ffmpeg = args.get(1).map(String::as_str).unwrap_or("ffmpeg");
    match analyze_file(Path::new(path), ffmpeg) {
        Ok(v) => {
            println!("{}", serde_json::to_string(&v).unwrap_or_default());
            std::process::exit(0)
        }
        Err(e) => {
            println!("{e}");
            std::process::exit(2)
        }
    }
}

/// SCHED_IDLE + nice 19 + idle I/O class for the calling thread; threads and processes it
/// starts inherit all three.
fn lowest_priority() {
    #[cfg(target_os = "linux")]
    unsafe {
        let tid = libc::gettid();
        let param = libc::sched_param { sched_priority: 0 };
        libc::sched_setscheduler(tid, libc::SCHED_IDLE, &param);
        libc::setpriority(libc::PRIO_PROCESS, tid as libc::id_t, 19);
        // ioprio_set(IOPRIO_WHO_PROCESS, tid, IOPRIO_CLASS_IDLE << 13)
        libc::syscall(libc::SYS_ioprio_set, 1, tid, 3 << 13);
    }
}

/// Returns freed heap memory to the OS (glibc keeps it otherwise).
pub fn trim() {
    #[cfg(all(target_os = "linux", target_env = "gnu"))]
    unsafe {
        libc::malloc_trim(0);
    }
}

/// Analyses one file. bliss decodes with symphonia (streaming, so only ~seconds of audio are
/// in memory); formats symphonia can't read (Opus) are decoded by an ffmpeg child instead.
pub fn analyze_file(path: &Path, ffmpeg: &str) -> Result<Vec<f32>, String> {
    use bliss_audio::decoder::symphonia::SymphoniaDecoder;
    use bliss_audio::decoder::Decoder;
    let first = std::panic::catch_unwind(|| SymphoniaDecoder::song_from_path(path));
    let err = match first {
        Ok(Ok(song)) => return check(song.analysis.as_vec()),
        Ok(Err(e)) => e.to_string(),
        Err(_) => "decoder panicked".to_string(),
    };
    if !path.exists() {
        return Err("file not found".into());
    }
    match std::panic::catch_unwind(|| analyze_with_ffmpeg(path, ffmpeg)) {
        Ok(Ok(v)) => check(v),
        Ok(Err(e2)) => Err(format!("{err}; ffmpeg: {e2}")),
        Err(_) => Err(format!("{err}; ffmpeg analysis panicked")),
    }
}

fn check(v: Vec<f32>) -> Result<Vec<f32>, String> {
    if v.len() == DIM && v.iter().all(|x| x.is_finite()) {
        Ok(v)
    } else {
        Err("invalid analysis".into())
    }
}

fn analyze_with_ffmpeg(path: &Path, ffmpeg: &str) -> Result<Vec<f32>, String> {
    let mut child = std::process::Command::new(ffmpeg)
        .args(["-nostdin", "-hide_banner", "-loglevel", "error", "-i"])
        .arg(path)
        .args(["-vn", "-ac", "1", "-ar", "22050", "-f", "f32le", "-"])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .spawn()
        .map_err(|e| format!("spawn: {e}"))?;
    let mut out = child.stdout.take().ok_or("no stdout")?;
    let mut analyzer = bliss_audio::Analyzer::new().map_err(|e| e.to_string())?;
    let mut buf = vec![0u8; 64 * 1024];
    let mut fill = 0;
    let mut samples = Vec::with_capacity(buf.len() / 4);
    let res = loop {
        let n = match out.read(&mut buf[fill..]) {
            Ok(0) => break Ok(()),
            Ok(n) => n,
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(e) => break Err(e.to_string()),
        };
        fill += n;
        let whole = fill / 4 * 4;
        samples.clear();
        samples.extend(
            buf[..whole]
                .as_chunks::<4>()
                .0
                .iter()
                .map(|c| f32::from_le_bytes(*c)),
        );
        buf.copy_within(whole..fill, 0);
        fill -= whole;
        if let Err(e) = analyzer.push(&samples) {
            break Err(e.to_string());
        }
    };
    drop(out);
    let status = child.wait().map_err(|e| e.to_string())?;
    res?;
    if !status.success() {
        return Err(format!("ffmpeg exited with {status}"));
    }
    analyzer
        .finish()
        .map(|a| a.as_vec())
        .map_err(|e| e.to_string())
}
