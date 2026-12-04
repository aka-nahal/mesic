//! Browsing, lists, search, playlists, stars, scrobbles, user and scan endpoints.
use super::{iso, sid, want, want_id, Ctx, Kind, Params, SubErr, SubResult};
use crate::db::now;
use mesic_core::Id;
use serde_json::{json, Map, Value};
use sqlx::sqlite::SqliteRow;
use sqlx::Row;
use std::collections::BTreeMap;

const IGNORED_ARTICLES: &str = "The El La Los Las Le Les";

/// Song SELECT; bind the user id as ?1.
pub const SONG_SELECT: &str = "SELECT t.id, t.title, t.album_id, al.title AS album, t.artist_id, ar.name AS artist, \
    al.artist_id AS album_artist_id, aar.name AS album_artist, t.track_no, t.disc_no, COALESCE(t.year, al.year) AS year, \
    COALESCE(t.genre, al.genre) AS genre, COALESCE(t.cover_id, al.cover_id) AS cover_id, t.size, t.format, t.bitrate, \
    t.duration_ms, t.sample_rate, t.channels, t.gain_db, t.added_at, \
    lk.created_at AS starred_at, lk.rating AS rating, \
    (SELECT COUNT(*) FROM plays p WHERE p.user_id = ?1 AND p.track_id = t.id) AS play_count, \
    (SELECT MAX(played_at) FROM plays p WHERE p.user_id = ?1 AND p.track_id = t.id) AS played_at \
    FROM tracks t JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id \
    JOIN artists aar ON aar.id = al.artist_id LEFT JOIN likes lk ON lk.track_id = t.id AND lk.user_id = ?1";

/// Album SELECT; bind the user id as ?1.
pub const ALBUM_SELECT: &str = "SELECT al.id, al.title, al.artist_id, ar.name AS artist, al.year, al.genre, al.cover_id, al.added_at, \
    (SELECT COUNT(*) FROM tracks t WHERE t.album_id = al.id) AS song_count, \
    (SELECT COALESCE(SUM(t.duration_ms), 0) FROM tracks t WHERE t.album_id = al.id) AS duration_ms, \
    (SELECT COUNT(*) FROM plays p JOIN tracks t ON t.id = p.track_id WHERE t.album_id = al.id AND p.user_id = ?1) AS play_count, \
    sa.created_at AS starred_at \
    FROM albums al JOIN artists ar ON ar.id = al.artist_id \
    LEFT JOIN saved_albums sa ON sa.album_id = al.id AND sa.user_id = ?1";

/// Only albums that still have tracks.
const HAS_TRACKS: &str = "EXISTS (SELECT 1 FROM tracks t WHERE t.album_id = al.id)";

/// Artist SELECT; bind the user id as ?1.
pub const ARTIST_SELECT: &str = "SELECT ar.id, ar.name, (SELECT COUNT(*) FROM albums al WHERE al.artist_id = ar.id AND \
    EXISTS (SELECT 1 FROM tracks t WHERE t.album_id = al.id)) AS album_count, \
    COALESCE(ar.cover_id, (SELECT cover_id FROM albums al WHERE al.artist_id = ar.id AND al.cover_id IS NOT NULL LIMIT 1)) AS cover_id, \
    fa.created_at AS starred_at \
    FROM artists ar LEFT JOIN followed_artists fa ON fa.artist_id = ar.id AND fa.user_id = ?1";

/// Playlist SELECT (no binds).
const PLAYLIST_SELECT: &str = "SELECT p.id, p.name, p.description, p.owner_id, u.username AS owner, p.public, p.collaborative, \
    p.created_at, p.updated_at, \
    COALESCE(p.cover_id, (SELECT COALESCE(t.cover_id, al.cover_id) FROM playlist_tracks pt JOIN tracks t ON t.id = pt.track_id \
      JOIN albums al ON al.id = t.album_id WHERE pt.playlist_id = p.id AND COALESCE(t.cover_id, al.cover_id) IS NOT NULL \
      ORDER BY pt.position LIMIT 1)) AS cover_id, \
    (SELECT COUNT(*) FROM playlist_tracks pt WHERE pt.playlist_id = p.id) AS song_count, \
    (SELECT COALESCE(SUM(t.duration_ms), 0) FROM playlist_tracks pt JOIN tracks t ON t.id = pt.track_id WHERE pt.playlist_id = p.id) AS duration_ms \
    FROM playlists p JOIN users u ON u.id = p.owner_id";

/// Object from pairs, dropping nulls.
fn obj<const N: usize>(pairs: [(&str, Value); N]) -> Value {
    Value::Object(
        pairs
            .into_iter()
            .filter(|(_, v)| !v.is_null())
            .map(|(k, v)| (k.to_string(), v))
            .collect::<Map<_, _>>(),
    )
}

pub fn mime_for(suffix: &str) -> &'static str {
    match suffix {
        "mp3" => "audio/mpeg",
        "flac" => "audio/flac",
        "m4a" | "mp4" | "aac" => "audio/mp4",
        "ogg" | "opus" => "audio/ogg",
        "wav" => "audio/wav",
        _ => "application/octet-stream",
    }
}

fn secs(ms: i64) -> i64 {
    (ms + 500) / 1000
}

fn path_part(s: &str) -> String {
    s.replace(['/', '\\'], "_")
}

pub fn song(r: &SqliteRow) -> Value {
    let id: Id = r.get("id");
    let album_id: Id = r.get("album_id");
    let artist_id: Id = r.get("artist_id");
    let aa_id: Id = r.get("album_artist_id");
    let title: String = r.get("title");
    let album: String = r.get("album");
    let artist: String = r.get("artist");
    let album_artist: String = r.get("album_artist");
    let suffix: String = r.get::<Option<String>, _>("format").unwrap_or_default();
    let genre: Option<String> = r.get("genre");
    let path = format!(
        "{}/{}/{}.{suffix}",
        path_part(&album_artist),
        path_part(&album),
        path_part(&title)
    );
    obj([
        ("id", json!(sid(Kind::Track, id))),
        ("parent", json!(sid(Kind::Album, album_id))),
        ("isDir", json!(false)),
        ("title", json!(title)),
        ("album", json!(album)),
        ("artist", json!(artist)),
        ("track", json!(r.get::<Option<i64>, _>("track_no"))),
        ("discNumber", json!(r.get::<Option<i64>, _>("disc_no"))),
        ("year", json!(r.get::<Option<i64>, _>("year"))),
        ("genre", json!(genre)),
        ("coverArt", json!(r.get::<Option<String>, _>("cover_id"))),
        ("size", json!(r.get::<i64, _>("size"))),
        ("contentType", json!(mime_for(&suffix))),
        ("suffix", json!(suffix)),
        ("transcodedContentType", json!("audio/mp4")),
        ("transcodedSuffix", json!("m4a")),
        ("duration", json!(secs(r.get("duration_ms")))),
        ("bitRate", json!(r.get::<Option<i64>, _>("bitrate"))),
        (
            "samplingRate",
            json!(r.get::<Option<i64>, _>("sample_rate")),
        ),
        ("channelCount", json!(r.get::<Option<i64>, _>("channels"))),
        ("path", json!(path)),
        ("created", json!(iso(r.get("added_at")))),
        ("albumId", json!(sid(Kind::Album, album_id))),
        ("artistId", json!(sid(Kind::Artist, artist_id))),
        ("type", json!("music")),
        ("mediaType", json!("song")),
        ("isVideo", json!(false)),
        (
            "starred",
            json!(r.get::<Option<i64>, _>("starred_at").map(iso)),
        ),
        ("userRating", json!(r.get::<Option<i64>, _>("rating"))),
        ("playCount", json!(r.get::<i64, _>("play_count"))),
        (
            "played",
            json!(r.get::<Option<i64>, _>("played_at").map(iso)),
        ),
        ("bpm", json!(0)),
        ("comment", json!("")),
        ("musicBrainzId", json!("")),
        (
            "genres",
            json!(genre
                .iter()
                .map(|g| json!({ "name": g }))
                .collect::<Vec<_>>()),
        ),
        (
            "artists",
            json!([{ "id": sid(Kind::Artist, artist_id), "name": artist }]),
        ),
        ("displayArtist", json!(artist)),
        (
            "albumArtists",
            json!([{ "id": sid(Kind::Artist, aa_id), "name": album_artist }]),
        ),
        ("displayAlbumArtist", json!(album_artist)),
        (
            "replayGain",
            json!(r
                .get::<Option<f64>, _>("gain_db")
                .map(|g| json!({ "trackGain": g }))),
        ),
    ])
}

/// AlbumID3; `dir` = the folder-style Child shape used by getAlbumList / getStarred / getMusicDirectory.
pub fn album(r: &SqliteRow, dir: bool) -> Value {
    let id: Id = r.get("id");
    let artist_id: Id = r.get("artist_id");
    let title: String = r.get("title");
    let artist: String = r.get("artist");
    let genre: Option<String> = r.get("genre");
    let mut v = obj([
        ("id", json!(sid(Kind::Album, id))),
        ("name", json!(title)),
        ("artist", json!(artist)),
        ("artistId", json!(sid(Kind::Artist, artist_id))),
        ("coverArt", json!(r.get::<Option<String>, _>("cover_id"))),
        ("songCount", json!(r.get::<i64, _>("song_count"))),
        ("duration", json!(secs(r.get("duration_ms")))),
        ("playCount", json!(r.get::<i64, _>("play_count"))),
        ("created", json!(iso(r.get("added_at")))),
        ("year", json!(r.get::<Option<i64>, _>("year"))),
        ("genre", json!(genre)),
        (
            "starred",
            json!(r.get::<Option<i64>, _>("starred_at").map(iso)),
        ),
        ("sortName", json!(title.to_lowercase())),
        ("musicBrainzId", json!("")),
        ("isCompilation", json!(false)),
        ("releaseTypes", json!([])),
        (
            "genres",
            json!(genre
                .iter()
                .map(|g| json!({ "name": g }))
                .collect::<Vec<_>>()),
        ),
        (
            "artists",
            json!([{ "id": sid(Kind::Artist, artist_id), "name": artist }]),
        ),
        ("displayArtist", json!(artist)),
    ]);
    if dir {
        let m = v.as_object_mut().expect("object");
        m.insert("isDir".into(), true.into());
        m.insert("title".into(), title.clone().into());
        m.insert("album".into(), title.into());
        m.insert("parent".into(), sid(Kind::Artist, artist_id).into());
    }
    v
}

pub fn artist(r: &SqliteRow) -> Value {
    let name: String = r.get("name");
    obj([
        ("id", json!(sid(Kind::Artist, r.get("id")))),
        ("name", json!(name)),
        ("coverArt", json!(r.get::<Option<String>, _>("cover_id"))),
        ("albumCount", json!(r.get::<i64, _>("album_count"))),
        (
            "starred",
            json!(r.get::<Option<i64>, _>("starred_at").map(iso)),
        ),
        ("sortName", json!(sort_name(&name).to_lowercase())),
        ("musicBrainzId", json!("")),
    ])
}

fn playlist(r: &SqliteRow) -> Value {
    obj([
        ("id", json!(sid(Kind::Playlist, r.get("id")))),
        ("name", json!(r.get::<String, _>("name"))),
        ("comment", json!(r.get::<Option<String>, _>("description"))),
        ("owner", json!(r.get::<String, _>("owner"))),
        ("public", json!(r.get::<bool, _>("public"))),
        ("songCount", json!(r.get::<i64, _>("song_count"))),
        ("duration", json!(secs(r.get("duration_ms")))),
        ("created", json!(iso(r.get("created_at")))),
        ("changed", json!(iso(r.get("updated_at")))),
        ("coverArt", json!(r.get::<Option<String>, _>("cover_id"))),
    ])
}

fn sort_name(name: &str) -> &str {
    for a in IGNORED_ARTICLES.split(' ') {
        if let Some(rest) = name.get(a.len()..) {
            if name[..a.len()].eq_ignore_ascii_case(a) && rest.starts_with(' ') {
                return rest.trim_start();
            }
        }
    }
    name
}

fn index_letter(name: &str) -> String {
    match sort_name(name).chars().next() {
        Some(c) if c.is_alphabetic() => c.to_uppercase().collect(),
        _ => "#".into(),
    }
}

async fn indexed_artists(c: &Ctx) -> SubResult<Vec<Value>> {
    let rows = sqlx::query(&format!(
        "{ARTIST_SELECT} WHERE EXISTS (SELECT 1 FROM albums al WHERE al.artist_id = ar.id AND {HAS_TRACKS})"
    ))
    .bind(c.user.id)
    .fetch_all(&c.st.db)
    .await?;
    let mut groups: BTreeMap<String, Vec<(String, Value)>> = BTreeMap::new();
    for r in &rows {
        let name: String = r.get("name");
        groups
            .entry(index_letter(&name))
            .or_default()
            .push((sort_name(&name).to_lowercase(), artist(r)));
    }
    Ok(groups
        .into_iter()
        .map(|(letter, mut list)| {
            list.sort_by(|a, b| a.0.cmp(&b.0));
            json!({ "name": letter, "artist": list.into_iter().map(|x| x.1).collect::<Vec<_>>() })
        })
        .collect())
}

pub async fn get_artists(c: &Ctx) -> SubResult<Value> {
    Ok(
        json!({ "artists": { "ignoredArticles": IGNORED_ARTICLES, "index": indexed_artists(c).await? } }),
    )
}

pub async fn get_indexes(c: &Ctx) -> SubResult<Value> {
    let last = c.st.scan_status().last_finished.unwrap_or(0) * 1000;
    Ok(json!({ "indexes": {
        "ignoredArticles": IGNORED_ARTICLES,
        "lastModified": last,
        "index": indexed_artists(c).await?,
    }}))
}

async fn artist_albums(c: &Ctx, id: Id, dir: bool) -> SubResult<Vec<Value>> {
    let rows = sqlx::query(&format!(
        "{ALBUM_SELECT} WHERE al.artist_id = ?2 AND {HAS_TRACKS} ORDER BY al.year, al.title"
    ))
    .bind(c.user.id)
    .bind(id)
    .fetch_all(&c.st.db)
    .await?;
    Ok(rows.iter().map(|r| album(r, dir)).collect())
}

async fn album_songs(c: &Ctx, id: Id) -> SubResult<Vec<Value>> {
    let rows = sqlx::query(&format!(
        "{SONG_SELECT} WHERE t.album_id = ?2 ORDER BY t.disc_no, t.track_no, t.title"
    ))
    .bind(c.user.id)
    .bind(id)
    .fetch_all(&c.st.db)
    .await?;
    Ok(rows.iter().map(song).collect())
}

async fn artist_row(c: &Ctx, id: Id) -> SubResult<SqliteRow> {
    sqlx::query(&format!("{ARTIST_SELECT} WHERE ar.id = ?2"))
        .bind(c.user.id)
        .bind(id)
        .fetch_optional(&c.st.db)
        .await?
        .ok_or_else(SubErr::not_found)
}

async fn album_row(c: &Ctx, id: Id) -> SubResult<SqliteRow> {
    sqlx::query(&format!("{ALBUM_SELECT} WHERE al.id = ?2"))
        .bind(c.user.id)
        .bind(id)
        .fetch_optional(&c.st.db)
        .await?
        .ok_or_else(SubErr::not_found)
}

pub async fn get_artist(c: &Ctx, p: &Params) -> SubResult<Value> {
    let id = want_id(p, "id", Kind::Artist)?;
    let mut a = artist(&artist_row(c, id).await?);
    a["album"] = json!(artist_albums(c, id, false).await?);
    Ok(json!({ "artist": a }))
}

pub async fn get_album(c: &Ctx, p: &Params) -> SubResult<Value> {
    let id = want_id(p, "id", Kind::Album)?;
    let mut a = album(&album_row(c, id).await?, false);
    a["song"] = json!(album_songs(c, id).await?);
    Ok(json!({ "album": a }))
}

pub async fn get_song(c: &Ctx, p: &Params) -> SubResult<Value> {
    let id = want_id(p, "id", Kind::Track)?;
    let r = sqlx::query(&format!("{SONG_SELECT} WHERE t.id = ?2"))
        .bind(c.user.id)
        .bind(id)
        .fetch_optional(&c.st.db)
        .await?
        .ok_or_else(SubErr::not_found)?;
    Ok(json!({ "song": song(&r) }))
}

/// Folder view: artist → albums, album → songs.
pub async fn get_music_directory(c: &Ctx, p: &Params) -> SubResult<Value> {
    let raw = p.req("id")?;
    match super::parse_id(raw) {
        Some((Kind::Artist, id)) => {
            let r = artist_row(c, id).await?;
            Ok(json!({ "directory": {
                "id": sid(Kind::Artist, id),
                "name": r.get::<String, _>("name"),
                "child": artist_albums(c, id, true).await?,
            }}))
        }
        Some((Kind::Album, id)) => {
            let r = album_row(c, id).await?;
            Ok(json!({ "directory": {
                "id": sid(Kind::Album, id),
                "parent": sid(Kind::Artist, r.get("artist_id")),
                "name": r.get::<String, _>("title"),
                "child": album_songs(c, id).await?,
            }}))
        }
        _ => Err(SubErr::not_found()),
    }
}

pub async fn get_album_list(c: &Ctx, p: &Params, id3: bool) -> SubResult<Value> {
    let kind = p.req("type")?;
    let size = p.count("size", 10, 500)?;
    let offset = p.offset("offset")?;
    let uid = c.user.id;
    // (extra JOIN, WHERE, ORDER BY); extra binds are ?2, ?3 (sqlx counts bare `?` separately, so number them).
    let mut binds: Vec<Value> = vec![];
    let (join, cond, order) = match kind {
        "random" => ("", "", "RANDOM()"),
        "newest" => ("", "", "al.added_at DESC, al.id DESC"),
        "alphabeticalByName" => ("", "", "al.title, al.id"),
        "alphabeticalByArtist" => ("", "", "ar.name, al.year, al.title, al.id"),
        "frequent" => (
            "JOIN (SELECT t.album_id, COUNT(*) AS n FROM plays p JOIN tracks t ON t.id = p.track_id \
             WHERE p.user_id = ?1 GROUP BY t.album_id) x ON x.album_id = al.id",
            "",
            "x.n DESC, al.id",
        ),
        "recent" => (
            "JOIN (SELECT t.album_id, MAX(p.played_at) AS n FROM plays p JOIN tracks t ON t.id = p.track_id \
             WHERE p.user_id = ?1 GROUP BY t.album_id) x ON x.album_id = al.id",
            "",
            "x.n DESC, al.id",
        ),
        "starred" | "highest" => ("", "AND sa.created_at IS NOT NULL", "sa.created_at DESC, al.id"),
        "byYear" => {
            let from = p.int("fromYear")?.ok_or_else(|| SubErr::missing("fromYear"))?;
            let to = p.int("toYear")?.ok_or_else(|| SubErr::missing("toYear"))?;
            binds.push(from.min(to).into());
            binds.push(from.max(to).into());
            let order = if from > to {
                "al.year DESC, al.title"
            } else {
                "al.year, al.title"
            };
            ("", "AND al.year BETWEEN ?2 AND ?3", order)
        }
        "byGenre" => {
            let g = p.req("genre")?;
            binds.push(g.into());
            (
                "",
                "AND (al.genre = ?2 COLLATE NOCASE OR EXISTS (SELECT 1 FROM tracks t WHERE t.album_id = al.id AND t.genre = ?2 COLLATE NOCASE))",
                "al.title, al.id",
            )
        }
        _ => return Err(SubErr::new(0, format!("Unknown list type: {kind}"))),
    };
    let n = binds.len() + 2;
    let sql = format!(
        "{ALBUM_SELECT} {join} WHERE {HAS_TRACKS} {cond} ORDER BY {order} LIMIT ?{n} OFFSET ?{}",
        n + 1
    );
    let mut q = sqlx::query(&sql).bind(uid);
    for b in &binds {
        q = match b {
            Value::String(s) => q.bind(s.clone()),
            other => q.bind(other.as_i64()),
        };
    }
    let rows = q.bind(size).bind(offset).fetch_all(&c.st.db).await?;
    let list: Vec<Value> = rows.iter().map(|r| album(r, !id3)).collect();
    Ok(if id3 {
        json!({ "albumList2": { "album": list } })
    } else {
        json!({ "albumList": { "album": list } })
    })
}

pub async fn get_genres(c: &Ctx) -> SubResult<Value> {
    let rows: Vec<(String, i64, i64)> = sqlx::query_as(
        "SELECT COALESCE(t.genre, al.genre) AS g, COUNT(*), COUNT(DISTINCT t.album_id) FROM tracks t \
         JOIN albums al ON al.id = t.album_id WHERE g IS NOT NULL AND g != '' GROUP BY g ORDER BY g",
    )
    .fetch_all(&c.st.db)
    .await?;
    let list: Vec<Value> = rows
        .into_iter()
        .map(|(g, s, a)| json!({ "value": g, "songCount": s, "albumCount": a }))
        .collect();
    Ok(json!({ "genres": { "genre": list } }))
}

pub async fn get_random_songs(c: &Ctx, p: &Params) -> SubResult<Value> {
    let size = p.count("size", 10, 500)?;
    let rows = sqlx::query(&format!(
        "{SONG_SELECT} WHERE (?2 IS NULL OR COALESCE(t.genre, al.genre) = ?2 COLLATE NOCASE) \
         AND (?3 IS NULL OR COALESCE(t.year, al.year) >= ?3) AND (?4 IS NULL OR COALESCE(t.year, al.year) <= ?4) \
         ORDER BY RANDOM() LIMIT ?5"
    ))
    .bind(c.user.id)
    .bind(p.get("genre").filter(|g| !g.is_empty()))
    .bind(p.int("fromYear")?)
    .bind(p.int("toYear")?)
    .bind(size)
    .fetch_all(&c.st.db)
    .await?;
    Ok(json!({ "randomSongs": { "song": rows.iter().map(song).collect::<Vec<_>>() } }))
}

pub async fn get_songs_by_genre(c: &Ctx, p: &Params) -> SubResult<Value> {
    let genre = p.req("genre")?;
    let rows = sqlx::query(&format!(
        "{SONG_SELECT} WHERE COALESCE(t.genre, al.genre) = ?2 COLLATE NOCASE ORDER BY t.id LIMIT ?3 OFFSET ?4"
    ))
    .bind(c.user.id)
    .bind(genre)
    .bind(p.count("count", 10, 500)?)
    .bind(p.offset("offset")?)
    .fetch_all(&c.st.db)
    .await?;
    Ok(json!({ "songsByGenre": { "song": rows.iter().map(song).collect::<Vec<_>>() } }))
}

/// Most played songs (all users) by an artist name.
pub async fn get_top_songs(c: &Ctx, p: &Params) -> SubResult<Value> {
    let name = p.req("artist")?;
    let rows = sqlx::query(&format!(
        "{SONG_SELECT} WHERE ar.name = ?2 ORDER BY (SELECT COUNT(*) FROM plays p WHERE p.track_id = t.id) DESC, t.title LIMIT ?3"
    ))
    .bind(c.user.id)
    .bind(name)
    .bind(p.count("count", 50, 500)?)
    .fetch_all(&c.st.db)
    .await?;
    Ok(json!({ "topSongs": { "song": rows.iter().map(song).collect::<Vec<_>>() } }))
}

fn like_escape(s: &str) -> String {
    s.replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_")
}

/// search3: trigram FTS for songs (LIKE prefix under 3 chars), LIKE for artists/albums.
/// An empty query (or `""`) lists everything, which clients use to sync the library.
pub async fn search3(c: &Ctx, p: &Params) -> SubResult<Value> {
    let raw = p.get("query").unwrap_or("");
    // Control characters (NUL ends an FTS5 string early) are dropped.
    let cleaned: String = raw.chars().filter(|c| !c.is_control()).collect();
    let text: String = cleaned
        .trim()
        .trim_matches('"')
        .trim_end_matches('*')
        .trim()
        .chars()
        .take(100)
        .collect();
    let (ac, ao) = (p.count("artistCount", 20, 500)?, p.offset("artistOffset")?);
    let (bc, bo) = (p.count("albumCount", 20, 500)?, p.offset("albumOffset")?);
    let (sc, so) = (p.count("songCount", 20, 500)?, p.offset("songOffset")?);
    let db = &c.st.db;
    let uid = c.user.id;
    let (artists, albums, songs) = if text.is_empty() {
        (
            sqlx::query(&format!("{ARTIST_SELECT} WHERE EXISTS (SELECT 1 FROM albums al WHERE al.artist_id = ar.id AND {HAS_TRACKS}) ORDER BY ar.id LIMIT ?2 OFFSET ?3"))
                .bind(uid).bind(ac).bind(ao).fetch_all(db).await?,
            sqlx::query(&format!("{ALBUM_SELECT} WHERE {HAS_TRACKS} ORDER BY al.id LIMIT ?2 OFFSET ?3"))
                .bind(uid).bind(bc).bind(bo).fetch_all(db).await?,
            sqlx::query(&format!("{SONG_SELECT} ORDER BY t.id LIMIT ?2 OFFSET ?3"))
                .bind(uid).bind(sc).bind(so).fetch_all(db).await?,
        )
    } else {
        let short = text.chars().count() < 3;
        let pat = format!("%{}%", like_escape(&text));
        let songs = if short {
            sqlx::query(&format!("{SONG_SELECT} WHERE t.title LIKE ?2 ESCAPE '\\' ORDER BY t.title LIMIT ?3 OFFSET ?4"))
                .bind(uid).bind(format!("{}%", like_escape(&text))).bind(sc).bind(so).fetch_all(db).await?
        } else {
            let fts = format!("{{title artist album}} : \"{}\"", text.replace('"', "\"\""));
            sqlx::query(&format!("{SONG_SELECT} JOIN tracks_fts f ON f.rowid = t.id WHERE tracks_fts MATCH ?2 ORDER BY f.rank LIMIT ?3 OFFSET ?4"))
                .bind(uid).bind(fts).bind(sc).bind(so).fetch_all(db).await?
        };
        (
            sqlx::query(&format!("{ARTIST_SELECT} WHERE ar.name LIKE ?2 ESCAPE '\\' AND EXISTS (SELECT 1 FROM albums al WHERE al.artist_id = ar.id) \
                ORDER BY length(ar.name), ar.name LIMIT ?3 OFFSET ?4"))
                .bind(uid).bind(&pat).bind(ac).bind(ao).fetch_all(db).await?,
            sqlx::query(&format!("{ALBUM_SELECT} WHERE (al.title LIKE ?2 ESCAPE '\\' OR ar.name LIKE ?2 ESCAPE '\\') AND {HAS_TRACKS} \
                ORDER BY length(al.title), al.title LIMIT ?3 OFFSET ?4"))
                .bind(uid).bind(&pat).bind(bc).bind(bo).fetch_all(db).await?,
            songs,
        )
    };
    Ok(json!({ "searchResult3": {
        "artist": artists.iter().map(artist).collect::<Vec<_>>(),
        "album": albums.iter().map(|r| album(r, false)).collect::<Vec<_>>(),
        "song": songs.iter().map(song).collect::<Vec<_>>(),
    }}))
}

// ---------- playlists ----------

struct Access {
    owner: bool,
    edit: bool,
}

/// Visible playlist row and the user's rights on it (70 when not visible).
async fn playlist_access(c: &Ctx, id: Id) -> SubResult<(SqliteRow, Access)> {
    let r = sqlx::query(&format!("{PLAYLIST_SELECT} WHERE p.id = ?"))
        .bind(id)
        .fetch_optional(&c.st.db)
        .await?
        .ok_or_else(SubErr::not_found)?;
    let collab: bool = sqlx::query_scalar(
        "SELECT EXISTS(SELECT 1 FROM playlist_collaborators WHERE playlist_id = ? AND user_id = ?)",
    )
    .bind(id)
    .bind(c.user.id)
    .fetch_one(&c.st.db)
    .await?;
    let owner = r.get::<Id, _>("owner_id") == c.user.id;
    if !(owner || collab || r.get::<bool, _>("public")) {
        return Err(SubErr::not_found());
    }
    let edit = owner || (collab && r.get::<bool, _>("collaborative"));
    Ok((r, Access { owner, edit }))
}

async fn playlist_with_entries(c: &Ctx, id: Id) -> SubResult<Value> {
    let (r, _) = playlist_access(c, id).await?;
    let rows = sqlx::query(&format!(
        "{SONG_SELECT} JOIN playlist_tracks pt ON pt.track_id = t.id WHERE pt.playlist_id = ?2 ORDER BY pt.position"
    ))
    .bind(c.user.id)
    .bind(id)
    .fetch_all(&c.st.db)
    .await?;
    let mut v = playlist(&r);
    v["entry"] = json!(rows.iter().map(song).collect::<Vec<_>>());
    Ok(v)
}

pub async fn get_playlists(c: &Ctx) -> SubResult<Value> {
    let rows = sqlx::query(&format!(
        "{PLAYLIST_SELECT} WHERE p.owner_id = ?1 OR p.public = 1 OR EXISTS (SELECT 1 FROM playlist_collaborators pc \
         WHERE pc.playlist_id = p.id AND pc.user_id = ?1) ORDER BY p.name"
    ))
    .bind(c.user.id)
    .fetch_all(&c.st.db)
    .await?;
    Ok(json!({ "playlists": { "playlist": rows.iter().map(playlist).collect::<Vec<_>>() } }))
}

pub async fn get_playlist(c: &Ctx, p: &Params) -> SubResult<Value> {
    let id = want_id(p, "id", Kind::Playlist)?;
    Ok(json!({ "playlist": playlist_with_entries(c, id).await? }))
}

/// Song ids from repeated params; 70 if any does not exist.
async fn song_ids(c: &Ctx, raw: &[&str]) -> SubResult<Vec<Id>> {
    let mut out = Vec::with_capacity(raw.len());
    for r in raw.iter().filter(|r| !r.is_empty()) {
        let id = want(r, Kind::Track)?;
        let found: Option<i64> = sqlx::query_scalar("SELECT 1 FROM tracks WHERE id = ?")
            .bind(id)
            .fetch_optional(&c.st.db)
            .await?;
        found.ok_or_else(SubErr::not_found)?;
        out.push(id);
    }
    Ok(out)
}

/// Rewrites a playlist's entries: drops positions in `remove`, then appends `add`.
async fn edit_entries(
    c: &Ctx,
    id: Id,
    remove: &[usize],
    add: &[Id],
    replace: bool,
) -> SubResult<()> {
    let mut tx = c.st.db.begin().await?;
    let mut rows: Vec<(Id, Option<Id>, i64)> = if replace {
        vec![]
    } else {
        sqlx::query_as("SELECT track_id, added_by, added_at FROM playlist_tracks WHERE playlist_id = ? ORDER BY position")
            .bind(id).fetch_all(&mut *tx).await?
    };
    let mut i = 0;
    rows.retain(|_| {
        i += 1;
        !remove.contains(&(i - 1))
    });
    let t = now();
    rows.extend(add.iter().map(|tid| (*tid, Some(c.user.id), t)));
    if rows.len() > 10_000 {
        return Err(SubErr::new(0, "Playlist too long"));
    }
    sqlx::query("DELETE FROM playlist_tracks WHERE playlist_id = ?")
        .bind(id)
        .execute(&mut *tx)
        .await?;
    for (pos, (tid, by, at)) in rows.iter().enumerate() {
        sqlx::query("INSERT INTO playlist_tracks(playlist_id, position, track_id, added_by, added_at) VALUES (?, ?, ?, ?, ?)")
            .bind(id).bind(pos as i64).bind(tid).bind(by).bind(at).execute(&mut *tx).await?;
    }
    sqlx::query("UPDATE playlists SET updated_at = ? WHERE id = ?")
        .bind(t)
        .bind(id)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(())
}

fn check_name(n: &str) -> SubResult<String> {
    let n = n.trim();
    if n.is_empty() || n.len() > 200 {
        return Err(SubErr::new(0, "Invalid playlist name"));
    }
    Ok(n.to_string())
}

/// createPlaylist: new playlist from `name`, or replaces the songs of `playlistId`.
pub async fn create_playlist(c: &Ctx, p: &Params) -> SubResult<Value> {
    let songs = song_ids(c, &p.all("songId")).await?;
    let id = match p.get("playlistId").filter(|s| !s.is_empty()) {
        Some(raw) => {
            let id = want(raw, Kind::Playlist)?;
            let (_, acc) = playlist_access(c, id).await?;
            if !acc.edit {
                return Err(SubErr::forbidden());
            }
            if let Some(n) = p.get("name").filter(|s| !s.is_empty()) {
                if acc.owner {
                    sqlx::query("UPDATE playlists SET name = ? WHERE id = ?")
                        .bind(check_name(n)?)
                        .bind(id)
                        .execute(&c.st.db)
                        .await?;
                }
            }
            id
        }
        None => {
            let name = check_name(p.req("name")?)?;
            sqlx::query(
                "INSERT INTO playlists(owner_id, name, created_at, updated_at) VALUES (?, ?, ?, ?)",
            )
            .bind(c.user.id)
            .bind(name)
            .bind(now())
            .bind(now())
            .execute(&c.st.db)
            .await?
            .last_insert_rowid()
        }
    };
    edit_entries(c, id, &[], &songs, true).await?;
    Ok(json!({ "playlist": playlist_with_entries(c, id).await? }))
}

pub async fn update_playlist(c: &Ctx, p: &Params) -> SubResult<Value> {
    let id = want_id(p, "playlistId", Kind::Playlist)?;
    let (_, acc) = playlist_access(c, id).await?;
    if !acc.edit {
        return Err(SubErr::forbidden());
    }
    let name = p.get("name").map(check_name).transpose()?;
    let comment = p.get("comment");
    let public = p.bool("public");
    if name.is_some() || comment.is_some() || public.is_some() {
        if !acc.owner {
            return Err(SubErr::forbidden());
        }
        sqlx::query("UPDATE playlists SET name = COALESCE(?, name), description = COALESCE(?, description), \
            public = COALESCE(?, public), updated_at = ? WHERE id = ?")
            .bind(name).bind(comment).bind(public).bind(now()).bind(id)
            .execute(&c.st.db).await?;
    }
    let add = song_ids(c, &p.all("songIdToAdd")).await?;
    let mut remove = vec![];
    for r in p.all("songIndexToRemove") {
        remove.push(
            r.parse::<usize>()
                .map_err(|_| SubErr::new(0, "Invalid songIndexToRemove"))?,
        );
    }
    if !add.is_empty() || !remove.is_empty() {
        edit_entries(c, id, &remove, &add, false).await?;
    }
    Ok(json!({}))
}

pub async fn delete_playlist(c: &Ctx, p: &Params) -> SubResult<Value> {
    let id = want_id(p, "id", Kind::Playlist)?;
    let (_, acc) = playlist_access(c, id).await?;
    if !acc.owner {
        return Err(SubErr::forbidden());
    }
    sqlx::query("DELETE FROM playlists WHERE id = ?")
        .bind(id)
        .execute(&c.st.db)
        .await?;
    Ok(json!({}))
}

// ---------- stars / scrobbles ----------

/// star / unstar: `id` (any prefixed id), `albumId`, `artistId`, each repeatable.
pub async fn star(c: &Ctx, p: &Params, on: bool) -> SubResult<Value> {
    let mut targets = vec![];
    for raw in p.all("id").into_iter().filter(|s| !s.is_empty()) {
        targets.push(super::parse_id(raw).ok_or_else(SubErr::not_found)?);
    }
    for raw in p.all("albumId").into_iter().filter(|s| !s.is_empty()) {
        targets.push((Kind::Album, want(raw, Kind::Album)?));
    }
    for raw in p.all("artistId").into_iter().filter(|s| !s.is_empty()) {
        targets.push((Kind::Artist, want(raw, Kind::Artist)?));
    }
    if targets.is_empty() {
        return Err(SubErr::missing("id"));
    }
    for (kind, id) in targets {
        let (table, rel, col) = match kind {
            Kind::Track => ("tracks", "likes", "track_id"),
            Kind::Album => ("albums", "saved_albums", "album_id"),
            Kind::Artist => ("artists", "followed_artists", "artist_id"),
            Kind::Playlist => return Err(SubErr::not_found()),
        };
        if on {
            let found: Option<i64> =
                sqlx::query_scalar(&format!("SELECT 1 FROM {table} WHERE id = ?"))
                    .bind(id)
                    .fetch_optional(&c.st.db)
                    .await?;
            found.ok_or_else(SubErr::not_found)?;
            sqlx::query(&format!(
                "INSERT OR IGNORE INTO {rel}(user_id, {col}, created_at) VALUES (?, ?, ?)"
            ))
            .bind(c.user.id)
            .bind(id)
            .bind(now())
            .execute(&c.st.db)
            .await?;
        } else {
            sqlx::query(&format!(
                "DELETE FROM {rel} WHERE user_id = ? AND {col} = ?"
            ))
            .bind(c.user.id)
            .bind(id)
            .execute(&c.st.db)
            .await?;
        }
    }
    Ok(json!({}))
}

pub async fn get_starred(c: &Ctx, id3: bool) -> SubResult<Value> {
    let db = &c.st.db;
    let uid = c.user.id;
    let artists = sqlx::query(&format!(
        "{ARTIST_SELECT} WHERE fa.created_at IS NOT NULL ORDER BY fa.created_at DESC"
    ))
    .bind(uid)
    .fetch_all(db)
    .await?;
    let albums = sqlx::query(&format!(
        "{ALBUM_SELECT} WHERE sa.created_at IS NOT NULL ORDER BY sa.created_at DESC"
    ))
    .bind(uid)
    .fetch_all(db)
    .await?;
    let songs = sqlx::query(&format!(
        "{SONG_SELECT} WHERE lk.created_at IS NOT NULL ORDER BY lk.created_at DESC"
    ))
    .bind(uid)
    .fetch_all(db)
    .await?;
    let body = json!({
        "artist": artists.iter().map(artist).collect::<Vec<_>>(),
        "album": albums.iter().map(|r| album(r, !id3)).collect::<Vec<_>>(),
        "song": songs.iter().map(song).collect::<Vec<_>>(),
    });
    Ok(if id3 {
        json!({ "starred2": body })
    } else {
        json!({ "starred": body })
    })
}

/// scrobble: `submission=false` (now playing) is accepted and ignored; otherwise each `id`
/// (with optional `time` in ms) is recorded as a full play.
pub async fn scrobble(c: &Ctx, p: &Params) -> SubResult<Value> {
    let ids = p.all("id");
    if ids.iter().all(|s| s.is_empty()) {
        return Err(SubErr::missing("id"));
    }
    if p.bool("submission") == Some(false) {
        return Ok(json!({}));
    }
    let times = p.all("time");
    let t_now = now();
    for (i, raw) in ids.iter().enumerate() {
        let id = want(raw, Kind::Track)?;
        let dur: i64 = sqlx::query_scalar("SELECT duration_ms FROM tracks WHERE id = ?")
            .bind(id)
            .fetch_optional(&c.st.db)
            .await?
            .ok_or_else(SubErr::not_found)?;
        let at = times
            .get(i)
            .and_then(|t| t.parse::<i64>().ok())
            .map(|ms| ms / 1000)
            .filter(|s| *s > 0 && *s <= t_now + 60)
            .unwrap_or(t_now);
        let play_id = sqlx::query("INSERT INTO plays(user_id, track_id, played_at, listened_ms, skipped) VALUES (?, ?, ?, ?, 0)")
            .bind(c.user.id).bind(id).bind(at).bind(dur.max(0))
            .execute(&c.st.db).await?
            .last_insert_rowid();
        crate::social::on_play(&c.st, play_id).await;
    }
    Ok(json!({}))
}

// ---------- user / scan ----------

pub async fn get_user(c: &Ctx, p: &Params) -> SubResult<Value> {
    let name = p.get("username").unwrap_or(&c.user.username);
    if !name.eq_ignore_ascii_case(&c.user.username) && !c.user.admin {
        return Err(SubErr::forbidden());
    }
    let (username, role, downloads): (String, String, bool) =
        sqlx::query_as("SELECT username, role, downloads_enabled FROM users WHERE username = ?")
            .bind(name)
            .fetch_optional(&c.st.db)
            .await?
            .ok_or_else(SubErr::not_found)?;
    let admin = role == "admin";
    Ok(json!({ "user": {
        "username": username,
        "email": "",
        "scrobblingEnabled": true,
        "adminRole": admin,
        "settingsRole": false,
        "downloadRole": downloads,
        "uploadRole": false,
        "playlistRole": true,
        "coverArtRole": true,
        "commentRole": false,
        "podcastRole": false,
        "streamRole": true,
        "jukeboxRole": false,
        "shareRole": false,
        "videoConversionRole": false,
        "folder": [1],
    }}))
}

/// getScanStatus / startScan (admin only).
pub async fn scan_status(c: &Ctx, start: bool) -> SubResult<Value> {
    if !c.user.admin {
        return Err(SubErr::forbidden());
    }
    if start {
        crate::scanner::trigger_scan(&c.st).await;
    }
    let s = c.st.scan_status();
    let count: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM tracks")
        .fetch_one(&c.st.db)
        .await?;
    Ok(json!({ "scanStatus": {
        "scanning": s.running || start,
        "count": if s.running { s.scanned as i64 } else { count },
    }}))
}
