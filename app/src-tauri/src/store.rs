//! Local SQLite: track metadata for downloads (never inside the .mcache files), download
//! state, licence/check-in state and the offline sync queue (likes, plays).
use std::{path::Path, sync::Mutex};

use mesic_core::{Id, Track};
use rusqlite::{params, Connection, OptionalExtension};
use serde::Serialize;

pub struct Db(Mutex<Connection>);

type R<T> = rusqlite::Result<T>;

#[derive(Debug, Clone, Serialize)]
pub struct DlItem {
    pub track: Track,
    /// queued | downloading | done | failed
    pub state: String,
    pub source: String,
    /// Plaintext bytes fetched so far (in progress) or bytes on disk (done).
    pub bytes: i64,
    pub total: Option<i64>,
    pub error: Option<String>,
    pub done_at: Option<i64>,
}

/// A download row as the worker sees it.
#[derive(Debug, Clone)]
pub struct Job {
    pub track_id: Id,
    pub file: Option<String>,
    pub key_fp: Option<String>,
    pub attempts: i64,
}

pub struct Done {
    pub file: String,
    pub mime: String,
    pub key_fp: String,
}

pub fn now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}

impl Db {
    pub fn open(path: &Path) -> R<Self> {
        let c = Connection::open(path)?;
        c.execute_batch(
            "PRAGMA journal_mode=WAL;
             CREATE TABLE IF NOT EXISTS kv(k TEXT PRIMARY KEY, v TEXT NOT NULL);
             CREATE TABLE IF NOT EXISTS tracks(id INTEGER PRIMARY KEY, json TEXT NOT NULL);
             CREATE TABLE IF NOT EXISTS downloads(
                track_id INTEGER PRIMARY KEY, seq INTEGER NOT NULL, state TEXT NOT NULL,
                source TEXT NOT NULL DEFAULT 'manual', file TEXT, mime TEXT, key_fp TEXT,
                progress INTEGER NOT NULL DEFAULT 0, total INTEGER, size INTEGER NOT NULL DEFAULT 0,
                attempts INTEGER NOT NULL DEFAULT 0, retry_at INTEGER, error TEXT, done_at INTEGER);
             CREATE TABLE IF NOT EXISTS pending(id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL, body TEXT NOT NULL);
             -- A download interrupted by quitting resumes from its .part file.
             UPDATE downloads SET state = 'queued' WHERE state = 'downloading';",
        )?;
        Ok(Db(Mutex::new(c)))
    }

    fn c(&self) -> std::sync::MutexGuard<'_, Connection> {
        self.0.lock().unwrap()
    }

    // ---------- kv ----------
    pub fn get(&self, k: &str) -> Option<String> {
        self.c().query_row("SELECT v FROM kv WHERE k = ?", [k], |r| r.get(0)).optional().ok().flatten()
    }
    pub fn get_i64(&self, k: &str) -> Option<i64> {
        self.get(k)?.parse().ok()
    }
    pub fn set(&self, k: &str, v: impl ToString) {
        let _ = self.c().execute("INSERT OR REPLACE INTO kv(k, v) VALUES (?, ?)", params![k, v.to_string()]);
    }
    pub fn del(&self, k: &str) {
        let _ = self.c().execute("DELETE FROM kv WHERE k = ?", [k]);
    }

    // ---------- tracks ----------
    pub fn track(&self, id: Id) -> Option<Track> {
        let j: String = self.c().query_row("SELECT json FROM tracks WHERE id = ?", [id], |r| r.get(0)).optional().ok()??;
        serde_json::from_str(&j).ok()
    }

    // ---------- downloads ----------
    /// Queues tracks (keeps finished ones; a manual add upgrades an auto "liked" one).
    pub fn enqueue(&self, tracks: &[Track], source: &str) -> R<()> {
        let mut c = self.c();
        let tx = c.transaction()?;
        for t in tracks {
            tx.execute("INSERT OR REPLACE INTO tracks(id, json) VALUES (?, ?)", params![t.id, serde_json::to_string(t).unwrap()])?;
            tx.execute(
                "INSERT INTO downloads(track_id, seq, state, source) VALUES (?1, (SELECT IFNULL(MAX(seq), 0) + 1 FROM downloads), 'queued', ?2)
                 ON CONFLICT(track_id) DO UPDATE SET
                   source = CASE WHEN ?2 = 'manual' THEN 'manual' ELSE source END,
                   state = CASE WHEN state IN ('failed', 'evicted') THEN 'queued' ELSE state END,
                   attempts = CASE WHEN state IN ('failed', 'evicted') THEN 0 ELSE attempts END,
                   retry_at = NULL",
                params![t.id, source],
            )?;
        }
        tx.commit()
    }

    pub fn list(&self) -> R<Vec<DlItem>> {
        let c = self.c();
        let mut st = c.prepare(
            "SELECT t.json, d.state, d.source, CASE WHEN d.state = 'done' THEN d.size ELSE d.progress END, d.total, d.error, d.done_at
             FROM downloads d JOIN tracks t ON t.id = d.track_id WHERE d.state != 'evicted' ORDER BY d.seq",
        )?;
        let out = st
            .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?, r.get(6)?)))?
            .filter_map(|r| r.ok())
            .filter_map(|(j, state, source, bytes, total, error, done_at)| {
                Some(DlItem { track: serde_json::from_str(&j).ok()?, state, source, bytes, total, error, done_at })
            })
            .collect();
        Ok(out)
    }

    pub fn next_job(&self, now: i64) -> Option<Job> {
        self.c()
            .query_row(
                "SELECT track_id, file, key_fp, attempts FROM downloads
                 WHERE state = 'queued' AND (retry_at IS NULL OR retry_at <= ?) ORDER BY seq LIMIT 1",
                [now],
                |r| Ok(Job { track_id: r.get(0)?, file: r.get(1)?, key_fp: r.get(2)?, attempts: r.get(3)? }),
            )
            .optional()
            .ok()
            .flatten()
    }

    /// Soonest retry time of a queued job waiting on backoff.
    pub fn next_retry(&self) -> Option<i64> {
        self.c().query_row("SELECT MIN(retry_at) FROM downloads WHERE state = 'queued'", [], |r| r.get(0)).ok().flatten()
    }

    pub fn exists(&self, id: Id) -> bool {
        self.c().query_row("SELECT 1 FROM downloads WHERE track_id = ? AND state != 'evicted'", [id], |_| Ok(())).is_ok()
    }

    pub fn start(&self, id: Id, file: &str, key_fp: &str) {
        let _ = self.c().execute("UPDATE downloads SET state = 'downloading', file = ?, key_fp = ?, error = NULL WHERE track_id = ?", params![file, key_fp, id]);
    }
    pub fn progress(&self, id: Id, bytes: u64, total: Option<u64>) {
        let _ = self.c().execute("UPDATE downloads SET progress = ?, total = ? WHERE track_id = ?", params![bytes as i64, total.map(|t| t as i64), id]);
    }
    pub fn retry_later(&self, id: Id, at: i64, err: &str) {
        let _ = self.c().execute(
            "UPDATE downloads SET state = 'queued', attempts = attempts + 1, retry_at = ?, error = ? WHERE track_id = ? AND state = 'downloading'",
            params![at, err, id],
        );
    }
    pub fn fail(&self, id: Id, err: &str) {
        let _ = self.c().execute("UPDATE downloads SET state = 'failed', error = ? WHERE track_id = ? AND state = 'downloading'", params![err, id]);
    }
    pub fn requeue(&self, id: Id) {
        let _ = self.c().execute("UPDATE downloads SET state = 'queued' WHERE track_id = ? AND state = 'downloading'", [id]);
    }
    pub fn retry(&self, ids: &[Id]) {
        for id in ids {
            let _ = self.c().execute("UPDATE downloads SET state = 'queued', attempts = 0, retry_at = NULL, error = NULL WHERE track_id = ? AND state = 'failed'", [id]);
        }
    }
    pub fn finish(&self, id: Id, size: u64, mime: &str, now: i64) -> bool {
        self.c()
            .execute(
                "UPDATE downloads SET state = 'done', size = ?, mime = ?, done_at = ?, error = NULL, retry_at = NULL WHERE track_id = ? AND state = 'downloading'",
                params![size as i64, mime, now, id],
            )
            .is_ok_and(|n| n == 1)
    }

    /// A finished download playable with the key `key_fp`.
    pub fn done(&self, id: Id) -> Option<Done> {
        self.c()
            .query_row(
                "SELECT file, IFNULL(mime, 'audio/mp4'), key_fp FROM downloads WHERE track_id = ? AND state = 'done'",
                [id],
                |r| Ok(Done { file: r.get(0)?, mime: r.get(1)?, key_fp: r.get(2)? }),
            )
            .optional()
            .ok()
            .flatten()
    }

    /// Removes rows; returns their file names so the caller can delete them.
    pub fn remove(&self, ids: &[Id]) -> Vec<String> {
        let c = self.c();
        ids.iter()
            .filter_map(|id| c.query_row("DELETE FROM downloads WHERE track_id = ? RETURNING file", [id], |r| r.get::<_, Option<String>>(0)).ok().flatten())
            .collect()
    }
    /// Marks rows as evicted (kept so auto-download doesn't fetch them again); returns their files.
    pub fn evict(&self, ids: &[Id]) -> Vec<String> {
        let c = self.c();
        ids.iter()
            .filter_map(|id| {
                let f = c.query_row("SELECT file FROM downloads WHERE track_id = ?", [id], |r| r.get::<_, Option<String>>(0)).ok().flatten();
                let _ = c.execute("UPDATE downloads SET state = 'evicted', size = 0, progress = 0, file = NULL WHERE track_id = ?", [id]);
                f
            })
            .collect()
    }
    /// Every file name the table knows (done or partial).
    pub fn files(&self) -> Vec<String> {
        let c = self.c();
        let mut st = c.prepare("SELECT file FROM downloads WHERE file IS NOT NULL").unwrap();
        st.query_map([], |r| r.get(0)).unwrap().filter_map(|r| r.ok()).collect()
    }
    pub fn clear(&self) {
        let _ = self.c().execute_batch("DELETE FROM downloads; DELETE FROM pending; DELETE FROM kv;");
    }
    /// Downloads made with another key can't be decrypted: queue them again from scratch.
    pub fn reset_other_keys(&self, key_fp: &str) -> Vec<String> {
        let c = self.c();
        let files = {
            let mut st = c.prepare("SELECT file FROM downloads WHERE key_fp IS NOT NULL AND key_fp != ? AND file IS NOT NULL").unwrap();
            st.query_map([key_fp], |r| r.get(0)).unwrap().filter_map(|r| r.ok()).collect()
        };
        let _ = c.execute(
            "UPDATE downloads SET state = CASE WHEN state = 'evicted' THEN 'evicted' ELSE 'queued' END, file = NULL, key_fp = NULL,
               progress = 0, size = 0, attempts = 0, retry_at = NULL
             WHERE key_fp IS NOT NULL AND key_fp != ?",
            [key_fp],
        );
        files
    }
    /// (track_id, done_at, size) of finished downloads.
    pub fn done_sizes(&self) -> Vec<(Id, i64, u64)> {
        let c = self.c();
        let mut st = c.prepare("SELECT track_id, IFNULL(done_at, 0), size FROM downloads WHERE state = 'done'").unwrap();
        st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get::<_, i64>(2)? as u64))).unwrap().filter_map(|r| r.ok()).collect()
    }
    /// Auto-downloaded liked tracks.
    pub fn liked_sourced(&self) -> Vec<Id> {
        let c = self.c();
        let mut st = c.prepare("SELECT track_id FROM downloads WHERE source = 'liked'").unwrap();
        st.query_map([], |r| r.get(0)).unwrap().filter_map(|r| r.ok()).collect()
    }
    pub fn known(&self, id: Id) -> bool {
        self.c().query_row("SELECT 1 FROM downloads WHERE track_id = ?", [id], |_| Ok(())).is_ok()
    }

    // ---------- offline sync queue ----------
    pub fn push_pending(&self, kind: &str, body: &serde_json::Value, replace_like_of: Option<Id>) {
        let c = self.c();
        if let Some(id) = replace_like_of {
            let _ = c.execute("DELETE FROM pending WHERE kind = 'like' AND json_extract(body, '$.id') = ?", [id]);
        }
        let _ = c.execute("INSERT INTO pending(kind, body) VALUES (?, ?)", params![kind, body.to_string()]);
    }
    pub fn pending(&self) -> Vec<(i64, String, serde_json::Value)> {
        let c = self.c();
        let mut st = c.prepare("SELECT id, kind, body FROM pending ORDER BY id").unwrap();
        st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get::<_, String>(2)?)))
            .unwrap()
            .filter_map(|r| r.ok())
            .filter_map(|(id, k, b)| Some((id, k, serde_json::from_str(&b).ok()?)))
            .collect()
    }
    pub fn drop_pending(&self, id: i64) {
        let _ = self.c().execute("DELETE FROM pending WHERE id = ?", [id]);
    }
}
