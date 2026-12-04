//! Lyrics: embedded tag -> sidecar .lrc -> LRCLIB (cached in `lyrics_cache`), and an LRC parser.
use crate::db::{now, setting_bool};
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use mesic_core::{Id, LyricLine, Lyrics};

/// Parses LRC (`[mm:ss.xx]text`, several stamps per line, `[offset:ms]`); text without stamps → unsynced.
pub fn parse_lrc(src: &str, source: &str) -> Lyrics {
    let mut lines = Vec::new();
    let mut plain = Vec::new();
    let mut offset = 0i64;
    for raw in src.lines() {
        let mut rest = raw.trim();
        let mut stamps = Vec::new();
        while let Some(end) = rest.strip_prefix('[').and_then(|r| r.find(']')) {
            let tag = &rest[1..end + 1];
            if let Some(o) = tag.strip_prefix("offset:") {
                offset = o.trim().parse().unwrap_or(0);
            } else if let Some(ms) = parse_stamp(tag) {
                stamps.push(ms);
            }
            rest = rest[end + 2..].trim_start();
        }
        if stamps.is_empty() {
            if !raw.trim_start().starts_with('[') && !raw.trim().is_empty() {
                plain.push(raw.trim().to_string());
            }
        } else {
            for ms in stamps {
                lines.push(LyricLine {
                    time_ms: Some((ms - offset).max(0)),
                    text: rest.to_string(),
                });
            }
        }
    }
    if lines.is_empty() {
        return Lyrics {
            synced: false,
            lines: plain
                .into_iter()
                .map(|text| LyricLine {
                    time_ms: None,
                    text,
                })
                .collect(),
            source: source.into(),
        };
    }
    lines.sort_by_key(|l| l.time_ms);
    Lyrics {
        synced: true,
        lines,
        source: source.into(),
    }
}

/// "mm:ss.xx" / "mm:ss" -> ms
fn parse_stamp(t: &str) -> Option<i64> {
    let (m, s) = t.split_once(':')?;
    let m: i64 = m.trim().parse().ok()?;
    let secs: f64 = s.trim().replace(':', ".").parse().ok()?;
    (secs >= 0.0).then(|| m * 60_000 + (secs * 1000.0).round() as i64)
}

/// Lyrics for a track, or 404.
pub async fn get_lyrics(state: &AppState, id: Id) -> AppResult<Lyrics> {
    let row: Option<(String, Option<String>, String, String, String, i64)> = sqlx::query_as(
        "SELECT t.path, t.lyrics, t.title, ar.name, al.title, t.duration_ms FROM tracks t \
         JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id WHERE t.id = ?",
    )
    .bind(id).fetch_optional(&state.db).await?;
    let (path, embedded, title, artist, album, duration_ms) = row.ok_or(AppError::NotFound)?;
    if let Some(l) = embedded {
        return Ok(parse_lrc(&l, "embedded"));
    }
    if let Ok(l) =
        tokio::fs::read_to_string(std::path::Path::new(&path).with_extension("lrc")).await
    {
        // Cached so the text is searchable (search inside lyrics); only written when it changed.
        let _ = sqlx::query("INSERT INTO lyrics_cache(track_id, lyrics, source, fetched_at) VALUES (?, ?, 'sidecar', ?) \
            ON CONFLICT(track_id) DO UPDATE SET lyrics = excluded.lyrics, source = excluded.source, fetched_at = excluded.fetched_at \
            WHERE lyrics IS NOT excluded.lyrics")
            .bind(id).bind(&l).bind(now()).execute(&state.db).await;
        return Ok(parse_lrc(&l, "sidecar"));
    }
    let cached: Option<(Option<String>, String)> =
        sqlx::query_as("SELECT lyrics, source FROM lyrics_cache WHERE track_id = ?")
            .bind(id)
            .fetch_optional(&state.db)
            .await?;
    if let Some((l, source)) = cached {
        return l.map(|l| parse_lrc(&l, &source)).ok_or(AppError::NotFound);
    }
    if !setting_bool(&state.db, "lyrics_online", true).await {
        return Err(AppError::NotFound);
    }
    let found = match lrclib(state, &title, &artist, &album, duration_ms).await {
        Ok(v) => v,
        Err(e) => {
            tracing::debug!("lrclib: {e:#}");
            return Err(AppError::NotFound); // not cached: retry next time
        }
    };
    sqlx::query("INSERT OR REPLACE INTO lyrics_cache(track_id, lyrics, source, fetched_at) VALUES (?, ?, 'lrclib', ?)")
        .bind(id).bind(&found).bind(now()).execute(&state.db).await?;
    found
        .map(|l| parse_lrc(&l, "lrclib"))
        .ok_or(AppError::NotFound)
}

/// Ok(None) = LRCLIB has no lyrics for this track.
async fn lrclib(
    state: &AppState,
    title: &str,
    artist: &str,
    album: &str,
    duration_ms: i64,
) -> anyhow::Result<Option<String>> {
    let dur = (duration_ms / 1000).to_string();
    let res = state
        .http
        .get("https://lrclib.net/api/get")
        .query(&[
            ("track_name", title),
            ("artist_name", artist),
            ("album_name", album),
            ("duration", dur.as_str()),
        ])
        .send()
        .await?;
    if res.status() == reqwest::StatusCode::NOT_FOUND {
        return Ok(None);
    }
    let v: serde_json::Value = res.error_for_status()?.json().await?;
    let pick = |k: &str| {
        v.get(k)
            .and_then(|s| s.as_str())
            .filter(|s| !s.trim().is_empty())
            .map(String::from)
    };
    Ok(pick("syncedLyrics").or_else(|| pick("plainLyrics")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lrc_parsing() {
        let l = parse_lrc(
            "[ar:X]\n[00:12.50]Hello\n[00:01.00][01:02.3]Chorus\n\n[offset:0]",
            "t",
        );
        assert!(l.synced);
        let t: Vec<_> = l
            .lines
            .iter()
            .map(|l| (l.time_ms.unwrap(), l.text.as_str()))
            .collect();
        assert_eq!(
            t,
            vec![(1000, "Chorus"), (12500, "Hello"), (62300, "Chorus")]
        );
        let o = parse_lrc("[offset:500]\n[00:02.00]a", "t");
        assert_eq!(o.lines[0].time_ms, Some(1500));
        let p = parse_lrc("line one\nline two", "t");
        assert!(!p.synced);
        assert_eq!(p.lines.len(), 2);
        assert_eq!(p.lines[1].time_ms, None);
    }
}
