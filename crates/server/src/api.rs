//! JSON API under /api/v1 (OpenAPI at /api/docs/openapi.json, docs page at /api/docs).
use crate::auth::{self, AdminUser, AuthUser, ClientIp};
use crate::db::{now, setting, setting_bool};
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use axum::extract::{Path, Query, State};
use axum::http::{header, StatusCode};
use axum::response::{Html, IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use mesic_core::*;
use serde::Deserialize;
use sqlx::sqlite::SqliteRow;
use sqlx::Row;
use utoipa::openapi::security::{HttpAuthScheme, HttpBuilder, SecurityScheme};
use utoipa::{IntoParams, OpenApi};
use utoipa_axum::{router::OpenApiRouter, routes};

#[derive(OpenApi)]
#[openapi(
    info(title = "Mesic API", description = "Mesic music server JSON API"),
    security(("bearer" = [])),
    modifiers(&BearerAuth),
    // Routed outside the OpenAPI router (per-route body limit, web player), documented here.
    paths(
        crate::social::cover::get_cover,
        crate::social::cover::upload_cover,
        crate::social::cover::delete_cover,
        crate::web::web_login,
        crate::web::web_logout
    )
)]
struct ApiDoc;

struct BearerAuth;
impl utoipa::Modify for BearerAuth {
    fn modify(&self, api: &mut utoipa::openapi::OpenApi) {
        let c = api.components.get_or_insert_with(Default::default);
        c.add_security_scheme(
            "bearer",
            SecurityScheme::Http(
                HttpBuilder::new()
                    .scheme(HttpAuthScheme::Bearer)
                    .bearer_format("JWT")
                    .build(),
            ),
        );
    }
}

/// All /api/v1 routes plus /api/docs and /health.
pub fn router() -> Router<AppState> {
    let (router, api) = OpenApiRouter::with_openapi(ApiDoc::openapi())
        .routes(routes!(login))
        .routes(routes!(refresh))
        .routes(routes!(logout))
        .routes(routes!(me))
        .routes(routes!(device_checkin))
        .routes(routes!(list_artists))
        .routes(routes!(get_artist))
        .routes(routes!(list_albums))
        .routes(routes!(get_album))
        .routes(routes!(get_track))
        .routes(routes!(search))
        .routes(routes!(recent_searches, clear_recent_searches))
        .routes(routes!(like_track, unlike_track))
        .routes(routes!(liked_tracks))
        .routes(routes!(save_album, unsave_album))
        .routes(routes!(saved_albums))
        .routes(routes!(follow_artist, unfollow_artist))
        .routes(routes!(followed_artists))
        .routes(routes!(list_playlists, create_playlist))
        .routes(routes!(get_playlist, update_playlist, delete_playlist))
        .routes(routes!(add_playlist_tracks, remove_playlist_tracks))
        .routes(routes!(reorder_playlist))
        .routes(routes!(list_collaborators, add_collaborator))
        .routes(routes!(remove_collaborator))
        .routes(routes!(home))
        .routes(routes!(report_play))
        .routes(routes!(cover))
        .routes(routes!(stream_url))
        .routes(routes!(lyrics))
        .routes(routes!(refresh_lyrics))
        .routes(routes!(lyrics_matches))
        .routes(routes!(attach_lyrics_match, detach_lyrics_match))
        .routes(routes!(crate::spectrum::track_spectrum))
        .routes(routes!(admin_ping))
        .routes(routes!(scan_status, start_scan))
        .routes(routes!(crate::update::version))
        .merge(crate::social::api_routes())
        .merge(crate::recommend::api_routes())
        .merge(crate::ws::api_routes())
        .merge(crate::subsonic::api_routes())
        .split_for_parts();
    let spec = api.to_json().expect("openapi json");
    router
        .route(
            "/api/docs/openapi.json",
            get(move || async move { ([(header::CONTENT_TYPE, "application/json")], spec) }),
        )
        .route("/api/docs", get(|| async { Html(DOCS_HTML) }))
        .route("/health", get(|| async { "ok" }))
}

const DOCS_HTML: &str = r#"<!doctype html><html><head><meta charset="utf-8"><title>Mesic API</title>
<meta name="viewport" content="width=device-width,initial-scale=1"></head><body>
<script id="api-reference" data-url="/api/docs/openapi.json"></script>
<script src="https://cdn.jsdelivr.net/npm/@scalar/api-reference@1.25.0"></script></body></html>"#;

// ---------- row mapping ----------

/// Track SELECT; bind the current user id as ?1.
pub const TRACK_SELECT: &str = "SELECT t.id, t.title, t.artist_id, ar.name AS artist, t.album_id, al.title AS album, t.track_no, t.disc_no, \
    t.year, t.genre, t.duration_ms, t.cover_id, t.gain_db, EXISTS(SELECT 1 FROM likes l WHERE l.user_id = ?1 AND l.track_id = t.id) AS liked \
    FROM tracks t JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id";
pub const ALBUM_SELECT: &str =
    "SELECT al.id, al.title, al.artist_id, ar.name AS artist, al.year, al.genre, al.cover_id, \
    (SELECT COUNT(*) FROM tracks t WHERE t.album_id = al.id) AS track_count, \
    (SELECT COALESCE(SUM(t.duration_ms), 0) FROM tracks t WHERE t.album_id = al.id) AS duration_ms \
    FROM albums al JOIN artists ar ON ar.id = al.artist_id";
pub const ARTIST_SELECT: &str = "SELECT ar.id, ar.name, (SELECT COUNT(*) FROM albums al WHERE al.artist_id = ar.id) AS album_count, \
    COALESCE(ar.cover_id, (SELECT cover_id FROM albums al WHERE al.artist_id = ar.id AND al.cover_id IS NOT NULL LIMIT 1)) AS cover_id \
    FROM artists ar";
pub const PLAYLIST_SELECT: &str = "SELECT p.id, p.name, p.owner_id, u.username AS owner, p.collaborative, p.smart_rules, p.cover_id, p.description, \
    (SELECT COUNT(*) FROM playlist_tracks pt WHERE pt.playlist_id = p.id) AS track_count, \
    (SELECT COALESCE(SUM(t.duration_ms), 0) FROM playlist_tracks pt JOIN tracks t ON t.id = pt.track_id WHERE pt.playlist_id = p.id) AS duration_ms \
    FROM playlists p JOIN users u ON u.id = p.owner_id";

fn opt_i32(r: &SqliteRow, c: &str) -> Option<i32> {
    r.get::<Option<i64>, _>(c).map(|v| v as i32)
}
pub fn track_row(r: &SqliteRow) -> Track {
    Track {
        id: r.get("id"),
        title: r.get("title"),
        artist_id: r.get("artist_id"),
        artist: r.get("artist"),
        album_id: r.get("album_id"),
        album: r.get("album"),
        track_no: opt_i32(r, "track_no"),
        disc_no: opt_i32(r, "disc_no"),
        year: opt_i32(r, "year"),
        genre: r.get("genre"),
        duration_ms: r.get("duration_ms"),
        cover_id: r.get("cover_id"),
        gain_db: r.get::<Option<f64>, _>("gain_db").map(|g| g as f32),
        liked: r.get("liked"),
    }
}
pub fn album_row(r: &SqliteRow) -> Album {
    Album {
        id: r.get("id"),
        title: r.get("title"),
        artist_id: r.get("artist_id"),
        artist: r.get("artist"),
        year: opt_i32(r, "year"),
        genre: r.get("genre"),
        track_count: r.get("track_count"),
        duration_ms: r.get("duration_ms"),
        cover_id: r.get("cover_id"),
    }
}
pub fn artist_row(r: &SqliteRow) -> Artist {
    Artist {
        id: r.get("id"),
        name: r.get("name"),
        album_count: r.get("album_count"),
        cover_id: r.get("cover_id"),
    }
}
pub fn playlist_row(r: &SqliteRow) -> Playlist {
    Playlist {
        id: r.get("id"),
        name: r.get("name"),
        owner_id: r.get("owner_id"),
        owner: r.get("owner"),
        track_count: r.get("track_count"),
        duration_ms: r.get("duration_ms"),
        collaborative: r.get("collaborative"),
        smart_rules: r
            .get::<Option<String>, _>("smart_rules")
            .and_then(|s| serde_json::from_str(&s).ok()),
        cover_id: r.get("cover_id"),
        description: r.get("description"),
    }
}

/// 404 unless a row with `id` exists in `table` (a fixed table name).
async fn ensure(st: &AppState, table: &'static str, id: Id) -> AppResult<()> {
    let found: Option<i64> = sqlx::query_scalar(&format!("SELECT 1 FROM {table} WHERE id = ?"))
        .bind(id)
        .fetch_optional(&st.db)
        .await?;
    found.map(|_| ()).ok_or(AppError::NotFound)
}

#[derive(Deserialize, IntoParams)]
struct ListQuery {
    offset: Option<i64>,
    limit: Option<i64>,
    /// albums: `newest` or `name` (default)
    sort: Option<String>,
}
impl ListQuery {
    fn page(&self) -> (i64, i64) {
        (
            self.limit.unwrap_or(100).clamp(1, 500),
            self.offset.unwrap_or(0).max(0),
        )
    }
}

// ---------- auth ----------

#[utoipa::path(post, path = "/api/v1/auth/login", tag = "auth", security(()), request_body = LoginRequest,
    responses((status = 200, body = TokenPair), (status = 401), (status = 429)))]
async fn login(
    State(st): State<AppState>,
    ClientIp(ip): ClientIp,
    Json(req): Json<LoginRequest>,
) -> AppResult<Json<TokenPair>> {
    Ok(Json(auth::login(&st, &ip, &req).await?))
}

#[utoipa::path(post, path = "/api/v1/auth/refresh", tag = "auth", security(()), request_body = RefreshRequest,
    responses((status = 200, body = TokenPair), (status = 401)))]
async fn refresh(
    State(st): State<AppState>,
    Json(req): Json<RefreshRequest>,
) -> AppResult<Json<TokenPair>> {
    Ok(Json(auth::refresh(&st, &req.refresh_token).await?))
}

#[utoipa::path(post, path = "/api/v1/auth/logout", tag = "auth", request_body = RefreshRequest, responses((status = 204)))]
async fn logout(
    State(st): State<AppState>,
    u: AuthUser,
    Json(req): Json<RefreshRequest>,
) -> AppResult<StatusCode> {
    auth::logout(&st, u.id, &req.refresh_token).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// The signed-in user, plus `allow_original` so clients can offer the Original tier without
/// probing for a 403.
#[utoipa::path(get, path = "/api/v1/me", tag = "auth", responses((status = 200, body = Me)))]
async fn me(State(st): State<AppState>, u: AuthUser) -> Json<Me> {
    Json(Me {
        user: u.user(),
        allow_original: setting_bool(&st.db, "allow_original", false).await,
    })
}

#[utoipa::path(post, path = "/api/v1/devices/checkin", tag = "auth", responses((status = 200, body = DeviceCheckin)))]
async fn device_checkin(State(st): State<AppState>, u: AuthUser) -> AppResult<Json<DeviceCheckin>> {
    let did = u
        .device_id
        .ok_or_else(|| AppError::BadRequest("token has no device".into()))?;
    let (key, dl): (String, bool) = sqlx::query_as(
        "UPDATE devices SET last_checkin = ?1, last_seen = ?1 WHERE id = ?2 AND user_id = ?3 AND revoked = 0 \
         RETURNING download_key, (SELECT downloads_enabled FROM users WHERE id = ?3)",
    )
    .bind(now()).bind(&did).bind(u.id).fetch_optional(&st.db).await?.ok_or(AppError::Unauthorized)?;
    let days = setting(&st.db, "download_checkin_days")
        .await
        .and_then(|v| v.parse().ok())
        .unwrap_or(30);
    Ok(Json(DeviceCheckin {
        device_id: did,
        download_key: key,
        downloads_allowed: dl,
        checkin_interval_days: days,
        server_time: now(),
    }))
}

// ---------- library ----------

#[utoipa::path(get, path = "/api/v1/artists", tag = "library", params(ListQuery), responses((status = 200, body = Vec<Artist>)))]
async fn list_artists(
    State(st): State<AppState>,
    _u: AuthUser,
    Query(q): Query<ListQuery>,
) -> AppResult<Json<Vec<Artist>>> {
    let (limit, offset) = q.page();
    let rows = sqlx::query(&format!("{ARTIST_SELECT} WHERE EXISTS (SELECT 1 FROM albums al WHERE al.artist_id = ar.id) ORDER BY ar.name LIMIT ? OFFSET ?"))
        .bind(limit).bind(offset).fetch_all(&st.db).await?;
    Ok(Json(rows.iter().map(artist_row).collect()))
}

#[utoipa::path(get, path = "/api/v1/artists/{id}", tag = "library", params(("id" = i64, Path)), responses((status = 200, body = ArtistDetail), (status = 404)))]
async fn get_artist(
    State(st): State<AppState>,
    _u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<Json<ArtistDetail>> {
    let artist = sqlx::query(&format!("{ARTIST_SELECT} WHERE ar.id = ?"))
        .bind(id)
        .fetch_optional(&st.db)
        .await?
        .ok_or(AppError::NotFound)?;
    let albums = sqlx::query(&format!(
        "{ALBUM_SELECT} WHERE al.artist_id = ? ORDER BY al.year DESC, al.title"
    ))
    .bind(id)
    .fetch_all(&st.db)
    .await?;
    Ok(Json(ArtistDetail {
        artist: artist_row(&artist),
        albums: albums.iter().map(album_row).collect(),
    }))
}

#[utoipa::path(get, path = "/api/v1/albums", tag = "library", params(ListQuery), responses((status = 200, body = Vec<Album>)))]
async fn list_albums(
    State(st): State<AppState>,
    _u: AuthUser,
    Query(q): Query<ListQuery>,
) -> AppResult<Json<Vec<Album>>> {
    let (limit, offset) = q.page();
    let order = if q.sort.as_deref() == Some("newest") {
        "al.added_at DESC, al.id DESC"
    } else {
        "al.title, al.id"
    };
    let rows = sqlx::query(&format!("{ALBUM_SELECT} ORDER BY {order} LIMIT ? OFFSET ?"))
        .bind(limit)
        .bind(offset)
        .fetch_all(&st.db)
        .await?;
    Ok(Json(rows.iter().map(album_row).collect()))
}

#[utoipa::path(get, path = "/api/v1/albums/{id}", tag = "library", params(("id" = i64, Path)), responses((status = 200, body = AlbumDetail), (status = 404)))]
async fn get_album(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<Json<AlbumDetail>> {
    let album = sqlx::query(&format!("{ALBUM_SELECT} WHERE al.id = ?"))
        .bind(id)
        .fetch_optional(&st.db)
        .await?
        .ok_or(AppError::NotFound)?;
    let tracks = sqlx::query(&format!(
        "{TRACK_SELECT} WHERE t.album_id = ?2 ORDER BY t.disc_no, t.track_no, t.title"
    ))
    .bind(u.id)
    .bind(id)
    .fetch_all(&st.db)
    .await?;
    Ok(Json(AlbumDetail {
        album: album_row(&album),
        tracks: tracks.iter().map(track_row).collect(),
    }))
}

#[utoipa::path(get, path = "/api/v1/tracks/{id}", tag = "library", params(("id" = i64, Path)), responses((status = 200, body = Track), (status = 404)))]
async fn get_track(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<Json<Track>> {
    let r = sqlx::query(&format!("{TRACK_SELECT} WHERE t.id = ?2"))
        .bind(u.id)
        .bind(id)
        .fetch_optional(&st.db)
        .await?
        .ok_or(AppError::NotFound)?;
    Ok(Json(track_row(&r)))
}

// ---------- search ----------

#[derive(Deserialize, IntoParams)]
struct SearchQuery {
    q: String,
    limit: Option<i64>,
}

fn like_escape(s: &str) -> String {
    s.replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_")
}

#[utoipa::path(get, path = "/api/v1/search", tag = "search", params(SearchQuery), responses((status = 200, body = SearchResults)))]
async fn search(
    State(st): State<AppState>,
    u: AuthUser,
    Query(q): Query<SearchQuery>,
) -> AppResult<Json<SearchResults>> {
    let text: String = q.q.trim().chars().take(100).collect();
    let limit = q.limit.unwrap_or(20).clamp(1, 100);
    if text.is_empty() {
        return Ok(Json(SearchResults::default()));
    }
    let short = text.chars().count() < 3;
    let pat = if short {
        format!("{}%", like_escape(&text))
    } else {
        format!("%{}%", like_escape(&text))
    };
    let tracks = if short {
        sqlx::query(&format!(
            "{TRACK_SELECT} WHERE t.title LIKE ?2 ESCAPE '\\' ORDER BY t.title LIMIT ?3"
        ))
        .bind(u.id)
        .bind(&pat)
        .bind(limit)
        .fetch_all(&st.db)
        .await?
    } else {
        let fts = format!("\"{}\"", text.replace('"', "\"\""));
        sqlx::query(&format!("{TRACK_SELECT} JOIN tracks_fts f ON f.rowid = t.id WHERE tracks_fts MATCH ?2 ORDER BY f.rank LIMIT ?3"))
            .bind(u.id).bind(&fts).bind(limit).fetch_all(&st.db).await?
    };
    let artists = sqlx::query(&format!("{ARTIST_SELECT} WHERE ar.name LIKE ?1 ESCAPE '\\' ORDER BY length(ar.name), ar.name LIMIT ?2"))
        .bind(&pat).bind(limit).fetch_all(&st.db).await?;
    let albums = sqlx::query(&format!("{ALBUM_SELECT} WHERE al.title LIKE ?1 ESCAPE '\\' ORDER BY length(al.title), al.title LIMIT ?2"))
        .bind(&pat).bind(limit).fetch_all(&st.db).await?;
    let playlists = sqlx::query(&format!("{PLAYLIST_SELECT} WHERE p.name LIKE ?1 ESCAPE '\\' AND (p.owner_id = ?2 OR p.public = 1 OR \
        EXISTS (SELECT 1 FROM playlist_collaborators c WHERE c.playlist_id = p.id AND c.user_id = ?2)) ORDER BY p.name LIMIT ?3"))
        .bind(&pat).bind(u.id).bind(limit).fetch_all(&st.db).await?;
    let mut res = SearchResults {
        top: None,
        tracks: tracks.iter().map(track_row).collect(),
        artists: artists.iter().map(artist_row).collect(),
        albums: albums.iter().map(album_row).collect(),
        playlists: playlists.iter().map(playlist_row).collect(),
    };
    let eq = |s: &str| s.eq_ignore_ascii_case(&text);
    res.top = res
        .artists
        .iter()
        .find(|a| eq(&a.name))
        .cloned()
        .map(SearchHit::Artist)
        .or_else(|| {
            res.albums
                .iter()
                .find(|a| eq(&a.title))
                .cloned()
                .map(SearchHit::Album)
        })
        .or_else(|| res.tracks.first().cloned().map(SearchHit::Track))
        .or_else(|| res.artists.first().cloned().map(SearchHit::Artist))
        .or_else(|| res.albums.first().cloned().map(SearchHit::Album))
        .or_else(|| res.playlists.first().cloned().map(SearchHit::Playlist));
    if text.chars().count() >= 2 {
        sqlx::query(
            "INSERT OR REPLACE INTO recent_searches(user_id, query, searched_at) VALUES (?, ?, ?)",
        )
        .bind(u.id)
        .bind(&text)
        .bind(now())
        .execute(&st.db)
        .await?;
        sqlx::query("DELETE FROM recent_searches WHERE user_id = ?1 AND query NOT IN \
            (SELECT query FROM recent_searches WHERE user_id = ?1 ORDER BY searched_at DESC LIMIT 20)").bind(u.id).execute(&st.db).await?;
    }
    Ok(Json(res))
}

#[utoipa::path(get, path = "/api/v1/search/recent", tag = "search", responses((status = 200, body = Vec<String>)))]
async fn recent_searches(State(st): State<AppState>, u: AuthUser) -> AppResult<Json<Vec<String>>> {
    Ok(Json(sqlx::query_scalar("SELECT query FROM recent_searches WHERE user_id = ? ORDER BY searched_at DESC LIMIT 20").bind(u.id).fetch_all(&st.db).await?))
}

#[utoipa::path(delete, path = "/api/v1/search/recent", tag = "search", responses((status = 204)))]
async fn clear_recent_searches(State(st): State<AppState>, u: AuthUser) -> AppResult<StatusCode> {
    sqlx::query("DELETE FROM recent_searches WHERE user_id = ?")
        .bind(u.id)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

// ---------- likes / saves / follows ----------

/// Inserts or deletes a (user, target) row in one of the fixed relation tables.
async fn relation(
    st: &AppState,
    uid: Id,
    sql: &'static str,
    id: Id,
    target: &'static str,
) -> AppResult<StatusCode> {
    ensure(st, target, id).await?;
    sqlx::query(sql)
        .bind(uid)
        .bind(id)
        .bind(now())
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

#[utoipa::path(put, path = "/api/v1/tracks/{id}/like", tag = "library", params(("id" = i64, Path)), responses((status = 204), (status = 404)))]
async fn like_track(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<StatusCode> {
    relation(
        &st,
        u.id,
        "INSERT OR IGNORE INTO likes(user_id, track_id, created_at) VALUES (?, ?, ?)",
        id,
        "tracks",
    )
    .await
}
#[utoipa::path(delete, path = "/api/v1/tracks/{id}/like", tag = "library", params(("id" = i64, Path)), responses((status = 204)))]
async fn unlike_track(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<StatusCode> {
    sqlx::query("DELETE FROM likes WHERE user_id = ? AND track_id = ?")
        .bind(u.id)
        .bind(id)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}
#[utoipa::path(get, path = "/api/v1/me/liked", tag = "library", responses((status = 200, body = Vec<Track>)))]
async fn liked_tracks(State(st): State<AppState>, u: AuthUser) -> AppResult<Json<Vec<Track>>> {
    let rows = sqlx::query(&format!("{TRACK_SELECT} JOIN likes lk ON lk.track_id = t.id AND lk.user_id = ?1 ORDER BY lk.created_at DESC"))
        .bind(u.id).fetch_all(&st.db).await?;
    Ok(Json(rows.iter().map(track_row).collect()))
}

#[utoipa::path(put, path = "/api/v1/albums/{id}/save", tag = "library", params(("id" = i64, Path)), responses((status = 204), (status = 404)))]
async fn save_album(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<StatusCode> {
    relation(
        &st,
        u.id,
        "INSERT OR IGNORE INTO saved_albums(user_id, album_id, created_at) VALUES (?, ?, ?)",
        id,
        "albums",
    )
    .await
}
#[utoipa::path(delete, path = "/api/v1/albums/{id}/save", tag = "library", params(("id" = i64, Path)), responses((status = 204)))]
async fn unsave_album(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<StatusCode> {
    sqlx::query("DELETE FROM saved_albums WHERE user_id = ? AND album_id = ?")
        .bind(u.id)
        .bind(id)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}
#[utoipa::path(get, path = "/api/v1/me/albums", tag = "library", responses((status = 200, body = Vec<Album>)))]
async fn saved_albums(State(st): State<AppState>, u: AuthUser) -> AppResult<Json<Vec<Album>>> {
    let rows = sqlx::query(&format!("{ALBUM_SELECT} JOIN saved_albums s ON s.album_id = al.id AND s.user_id = ? ORDER BY s.created_at DESC"))
        .bind(u.id).fetch_all(&st.db).await?;
    Ok(Json(rows.iter().map(album_row).collect()))
}

#[utoipa::path(put, path = "/api/v1/artists/{id}/follow", tag = "library", params(("id" = i64, Path)), responses((status = 204), (status = 404)))]
async fn follow_artist(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<StatusCode> {
    relation(
        &st,
        u.id,
        "INSERT OR IGNORE INTO followed_artists(user_id, artist_id, created_at) VALUES (?, ?, ?)",
        id,
        "artists",
    )
    .await
}
#[utoipa::path(delete, path = "/api/v1/artists/{id}/follow", tag = "library", params(("id" = i64, Path)), responses((status = 204)))]
async fn unfollow_artist(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<StatusCode> {
    sqlx::query("DELETE FROM followed_artists WHERE user_id = ? AND artist_id = ?")
        .bind(u.id)
        .bind(id)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}
#[utoipa::path(get, path = "/api/v1/me/artists", tag = "library", responses((status = 200, body = Vec<Artist>)))]
async fn followed_artists(State(st): State<AppState>, u: AuthUser) -> AppResult<Json<Vec<Artist>>> {
    let rows = sqlx::query(&format!("{ARTIST_SELECT} JOIN followed_artists f ON f.artist_id = ar.id AND f.user_id = ? ORDER BY ar.name"))
        .bind(u.id).fetch_all(&st.db).await?;
    Ok(Json(rows.iter().map(artist_row).collect()))
}

// ---------- playlists ----------

/// Loads a playlist the user may read; `edit` also requires owner or collaborator of a collaborative playlist.
pub(crate) async fn playlist_for(
    st: &AppState,
    u: &AuthUser,
    id: Id,
    edit: bool,
) -> AppResult<Playlist> {
    let r = sqlx::query(&format!("{PLAYLIST_SELECT} WHERE p.id = ?"))
        .bind(id)
        .fetch_optional(&st.db)
        .await?
        .ok_or(AppError::NotFound)?;
    let p = playlist_row(&r);
    let (public, collab): (bool, bool) = sqlx::query_as(
        "SELECT public, EXISTS(SELECT 1 FROM playlist_collaborators WHERE playlist_id = ?1 AND user_id = ?2) FROM playlists WHERE id = ?1",
    )
    .bind(id).bind(u.id).fetch_one(&st.db).await?;
    let owner = p.owner_id == u.id;
    if !(owner || collab || public) {
        return Err(AppError::NotFound);
    }
    if edit && !(owner || (collab && p.collaborative)) {
        return Err(AppError::Forbidden);
    }
    Ok(p)
}

pub(crate) async fn playlist_owned(st: &AppState, u: &AuthUser, id: Id) -> AppResult<Playlist> {
    let p = playlist_for(st, u, id, false).await?;
    if p.owner_id != u.id {
        return Err(AppError::Forbidden);
    }
    Ok(p)
}

#[utoipa::path(get, path = "/api/v1/playlists", tag = "playlists", responses((status = 200, body = Vec<Playlist>)))]
async fn list_playlists(State(st): State<AppState>, u: AuthUser) -> AppResult<Json<Vec<Playlist>>> {
    let rows = sqlx::query(&format!("{PLAYLIST_SELECT} WHERE p.owner_id = ?1 OR EXISTS (SELECT 1 FROM playlist_collaborators c \
        WHERE c.playlist_id = p.id AND c.user_id = ?1) ORDER BY p.name")).bind(u.id).fetch_all(&st.db).await?;
    Ok(Json(rows.iter().map(playlist_row).collect()))
}

fn check_name(n: &str) -> AppResult<String> {
    let n = n.trim();
    if n.is_empty() || n.len() > 200 {
        return Err(AppError::BadRequest("invalid name".into()));
    }
    Ok(n.to_string())
}

/// Longest playlist description, in characters.
pub const MAX_DESCRIPTION: usize = 300;

/// Trimmed description; blank becomes `None` (cleared).
fn check_description(d: &str) -> AppResult<Option<String>> {
    let d = d.trim();
    if d.chars().count() > MAX_DESCRIPTION {
        return Err(AppError::BadRequest(format!(
            "description too long (max {MAX_DESCRIPTION} characters)"
        )));
    }
    Ok((!d.is_empty()).then(|| d.to_string()))
}

async fn check_folder(st: &AppState, uid: Id, folder: Option<Id>) -> AppResult<()> {
    if let Some(f) = folder {
        let ok: Option<i64> =
            sqlx::query_scalar("SELECT 1 FROM playlist_folders WHERE id = ? AND user_id = ?")
                .bind(f)
                .bind(uid)
                .fetch_optional(&st.db)
                .await?;
        ok.ok_or_else(|| AppError::BadRequest("unknown folder".into()))?;
    }
    Ok(())
}

#[utoipa::path(post, path = "/api/v1/playlists", tag = "playlists", request_body = CreatePlaylist, responses((status = 200, body = Playlist)))]
async fn create_playlist(
    State(st): State<AppState>,
    u: AuthUser,
    Json(req): Json<CreatePlaylist>,
) -> AppResult<Json<Playlist>> {
    let name = check_name(&req.name)?;
    check_folder(&st, u.id, req.folder_id).await?;
    if let Some(r) = &req.smart_rules {
        crate::social::smart::validate(r)?;
    }
    let description = req
        .description
        .as_deref()
        .map(check_description)
        .transpose()?
        .flatten();
    let rules = req.smart_rules.as_ref().map(|v| v.to_string());
    let id = sqlx::query("INSERT INTO playlists(owner_id, name, folder_id, collaborative, smart_rules, description, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
        .bind(u.id).bind(name).bind(req.folder_id).bind(req.collaborative).bind(rules).bind(description).bind(now()).bind(now())
        .execute(&st.db).await?.last_insert_rowid();
    Ok(Json(playlist_for(&st, &u, id, false).await?))
}

#[utoipa::path(get, path = "/api/v1/playlists/{id}", tag = "playlists", params(("id" = i64, Path)), responses((status = 200, body = PlaylistDetail), (status = 404)))]
async fn get_playlist(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<Json<PlaylistDetail>> {
    let mut playlist = playlist_for(&st, &u, id, false).await?;
    if let Some(rules) = &playlist.smart_rules {
        // Smart playlist: evaluated on every read with the owner's stats.
        let tracks = crate::social::smart::evaluate(&st, u.id, playlist.owner_id, rules).await?;
        playlist.track_count = tracks.len() as i64;
        playlist.duration_ms = tracks.iter().map(|t| t.duration_ms).sum();
        return Ok(Json(PlaylistDetail { playlist, tracks }));
    }
    let rows = sqlx::query(&format!("{TRACK_SELECT} JOIN playlist_tracks pt ON pt.track_id = t.id WHERE pt.playlist_id = ?2 ORDER BY pt.position"))
        .bind(u.id).bind(id).fetch_all(&st.db).await?;
    Ok(Json(PlaylistDetail {
        playlist,
        tracks: rows.iter().map(track_row).collect(),
    }))
}

#[utoipa::path(patch, path = "/api/v1/playlists/{id}", tag = "playlists", params(("id" = i64, Path)), request_body = UpdatePlaylist, responses((status = 200, body = Playlist)))]
async fn update_playlist(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
    Json(req): Json<UpdatePlaylist>,
) -> AppResult<Json<Playlist>> {
    playlist_owned(&st, &u, id).await?;
    let name = req.name.as_deref().map(check_name).transpose()?;
    // Some(None) clears the description, None leaves it as it is.
    let description = req
        .description
        .as_deref()
        .map(check_description)
        .transpose()?;
    check_folder(&st, u.id, req.folder_id).await?;
    if let Some(r) = &req.smart_rules {
        crate::social::smart::validate(r)?;
    }
    sqlx::query("UPDATE playlists SET name = COALESCE(?, name), collaborative = COALESCE(?, collaborative), \
        smart_rules = COALESCE(?, smart_rules), folder_id = COALESCE(?, folder_id), \
        description = CASE WHEN ? THEN ? ELSE description END, updated_at = ? WHERE id = ?")
        .bind(name).bind(req.collaborative).bind(req.smart_rules.map(|v| v.to_string())).bind(req.folder_id)
        .bind(description.is_some()).bind(description.flatten()).bind(now()).bind(id)
        .execute(&st.db).await?;
    Ok(Json(playlist_for(&st, &u, id, false).await?))
}

#[utoipa::path(delete, path = "/api/v1/playlists/{id}", tag = "playlists", params(("id" = i64, Path)), responses((status = 204)))]
async fn delete_playlist(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<StatusCode> {
    playlist_owned(&st, &u, id).await?;
    sqlx::query("DELETE FROM playlists WHERE id = ?")
        .bind(id)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Rewrites a playlist's entries after `f` edits the (track_id, added_by, added_at) list.
async fn edit_entries(
    st: &AppState,
    id: Id,
    f: impl FnOnce(&mut Vec<(Id, Option<Id>, i64)>) -> AppResult<()>,
) -> AppResult<()> {
    let mut tx = st.db.begin().await?;
    let mut rows: Vec<(Id, Option<Id>, i64)> = sqlx::query_as("SELECT track_id, added_by, added_at FROM playlist_tracks WHERE playlist_id = ? ORDER BY position")
        .bind(id).fetch_all(&mut *tx).await?;
    f(&mut rows)?;
    if rows.len() > 10_000 {
        return Err(AppError::BadRequest("playlist too long".into()));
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
        .bind(now())
        .bind(id)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(())
}

#[utoipa::path(post, path = "/api/v1/playlists/{id}/tracks", tag = "playlists", params(("id" = i64, Path)), request_body = AddTracks, responses((status = 204)))]
async fn add_playlist_tracks(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
    Json(req): Json<AddTracks>,
) -> AppResult<StatusCode> {
    if playlist_for(&st, &u, id, true).await?.smart_rules.is_some() {
        return Err(AppError::BadRequest(
            "smart playlists are filled by their rules".into(),
        ));
    }
    for t in &req.track_ids {
        ensure(&st, "tracks", *t)
            .await
            .map_err(|_| AppError::BadRequest(format!("unknown track {t}")))?;
    }
    let (uid, t) = (u.id, now());
    edit_entries(&st, id, |rows| {
        let at = req.position.unwrap_or(rows.len()).min(rows.len());
        rows.splice(at..at, req.track_ids.iter().map(|tid| (*tid, Some(uid), t)));
        Ok(())
    })
    .await?;
    Ok(StatusCode::NO_CONTENT)
}

#[utoipa::path(delete, path = "/api/v1/playlists/{id}/tracks", tag = "playlists", params(("id" = i64, Path)), request_body = RemoveTracks, responses((status = 204)))]
async fn remove_playlist_tracks(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
    Json(req): Json<RemoveTracks>,
) -> AppResult<StatusCode> {
    playlist_for(&st, &u, id, true).await?;
    edit_entries(&st, id, |rows| {
        let mut i = 0;
        rows.retain(|_| {
            i += 1;
            !req.positions.contains(&(i - 1))
        });
        Ok(())
    })
    .await?;
    Ok(StatusCode::NO_CONTENT)
}

#[utoipa::path(post, path = "/api/v1/playlists/{id}/reorder", tag = "playlists", params(("id" = i64, Path)), request_body = ReorderTrack, responses((status = 204), (status = 400)))]
async fn reorder_playlist(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
    Json(req): Json<ReorderTrack>,
) -> AppResult<StatusCode> {
    playlist_for(&st, &u, id, true).await?;
    edit_entries(&st, id, |rows| {
        if req.from >= rows.len() || req.to >= rows.len() {
            return Err(AppError::BadRequest("position out of range".into()));
        }
        let e = rows.remove(req.from);
        rows.insert(req.to, e);
        Ok(())
    })
    .await?;
    Ok(StatusCode::NO_CONTENT)
}

#[utoipa::path(get, path = "/api/v1/playlists/{id}/collaborators", tag = "playlists", params(("id" = i64, Path)), responses((status = 200, body = Vec<User>)))]
async fn list_collaborators(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<Json<Vec<User>>> {
    playlist_for(&st, &u, id, false).await?;
    let rows: Vec<(Id, String, String)> = sqlx::query_as("SELECT u.id, u.username, u.role FROM playlist_collaborators c JOIN users u ON u.id = c.user_id WHERE c.playlist_id = ? ORDER BY u.username")
        .bind(id).fetch_all(&st.db).await?;
    Ok(Json(
        rows.into_iter()
            .map(|(id, username, role)| User {
                id,
                username,
                role: auth::parse_role(&role),
            })
            .collect(),
    ))
}

#[utoipa::path(post, path = "/api/v1/playlists/{id}/collaborators", tag = "playlists", params(("id" = i64, Path)), request_body = AddCollaborator, responses((status = 204), (status = 400)))]
async fn add_collaborator(
    State(st): State<AppState>,
    u: AuthUser,
    Path(id): Path<Id>,
    Json(req): Json<AddCollaborator>,
) -> AppResult<StatusCode> {
    playlist_owned(&st, &u, id).await?;
    let uid: Id = sqlx::query_scalar("SELECT id FROM users WHERE username = ?")
        .bind(req.username.trim())
        .fetch_optional(&st.db)
        .await?
        .ok_or_else(|| AppError::BadRequest("unknown user".into()))?;
    if uid != u.id {
        sqlx::query("INSERT OR IGNORE INTO playlist_collaborators(playlist_id, user_id, added_at) VALUES (?, ?, ?)").bind(id).bind(uid).bind(now()).execute(&st.db).await?;
    }
    Ok(StatusCode::NO_CONTENT)
}

#[utoipa::path(delete, path = "/api/v1/playlists/{id}/collaborators/{user_id}", tag = "playlists", params(("id" = i64, Path), ("user_id" = i64, Path)), responses((status = 204)))]
async fn remove_collaborator(
    State(st): State<AppState>,
    u: AuthUser,
    Path((id, uid)): Path<(Id, Id)>,
) -> AppResult<StatusCode> {
    // Owner removes anyone; a collaborator may remove themselves.
    let p = playlist_for(&st, &u, id, false).await?;
    if p.owner_id != u.id && uid != u.id {
        return Err(AppError::Forbidden);
    }
    sqlx::query("DELETE FROM playlist_collaborators WHERE playlist_id = ? AND user_id = ?")
        .bind(id)
        .bind(uid)
        .execute(&st.db)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

// ---------- home / plays ----------

#[utoipa::path(get, path = "/api/v1/home", tag = "home", responses((status = 200, body = Vec<HomeSection>)))]
async fn home(State(st): State<AppState>, u: AuthUser) -> AppResult<Json<Vec<HomeSection>>> {
    let db = &st.db;
    let tracks = |rows: Vec<SqliteRow>| {
        rows.iter()
            .map(|r| HomeItem::Track(track_row(r)))
            .collect::<Vec<_>>()
    };
    let albums = |rows: Vec<SqliteRow>| {
        rows.iter()
            .map(|r| HomeItem::Album(album_row(r)))
            .collect::<Vec<_>>()
    };
    let jump = sqlx::query(&format!("{ALBUM_SELECT} JOIN (SELECT t.album_id, MAX(p.played_at) AS last FROM plays p JOIN tracks t ON t.id = p.track_id \
        WHERE p.user_id = ?1 GROUP BY t.album_id ORDER BY last DESC LIMIT 10) x ON x.album_id = al.id ORDER BY x.last DESC")).bind(u.id).fetch_all(db).await?;
    let recent = sqlx::query(&format!("{TRACK_SELECT} JOIN (SELECT track_id, MAX(played_at) AS last FROM plays WHERE user_id = ?1 \
        GROUP BY track_id ORDER BY last DESC LIMIT 20) x ON x.track_id = t.id ORDER BY x.last DESC")).bind(u.id).fetch_all(db).await?;
    let new = sqlx::query(&format!(
        "{ALBUM_SELECT} ORDER BY al.added_at DESC, al.id DESC LIMIT 20"
    ))
    .fetch_all(db)
    .await?;
    let top = sqlx::query(&format!("{TRACK_SELECT} JOIN (SELECT track_id, COUNT(*) AS c FROM plays WHERE user_id = ?1 AND played_at > ?2 AND skipped = 0 \
        GROUP BY track_id ORDER BY c DESC LIMIT 20) x ON x.track_id = t.id ORDER BY x.c DESC")).bind(u.id).bind(now() - 30 * 86400).fetch_all(db).await?;
    let forgotten = sqlx::query(&format!("{TRACK_SELECT} JOIN likes lk ON lk.track_id = t.id AND lk.user_id = ?1 WHERE lk.created_at < ?2 AND NOT EXISTS \
        (SELECT 1 FROM plays p WHERE p.user_id = ?1 AND p.track_id = t.id AND p.played_at > ?2) ORDER BY RANDOM() LIMIT 20"))
        .bind(u.id).bind(now() - 60 * 86400).fetch_all(db).await?;
    let s = |id: &str, title: &str, items| HomeSection {
        id: id.into(),
        title: title.into(),
        items,
    };
    Ok(Json(vec![
        s("jump_back_in", "Jump back in", albums(jump)),
        s("recently_played", "Recently played", tracks(recent)),
        s(
            "made_for_you",
            "Made for you",
            crate::recommend::made_for_you(&st, u.id).await,
        ),
        s("new_in_library", "New in library", albums(new)),
        s("top_songs_month", "Top songs this month", tracks(top)),
        s(
            "forgotten_favorites",
            "Forgotten favorites",
            tracks(forgotten),
        ),
    ]))
}

#[utoipa::path(post, path = "/api/v1/plays", tag = "home", request_body = PlayReport, responses((status = 204), (status = 404)))]
async fn report_play(
    State(st): State<AppState>,
    u: AuthUser,
    Json(p): Json<PlayReport>,
) -> AppResult<StatusCode> {
    ensure(&st, "tracks", p.track_id).await?;
    let t = now();
    let at = if p.played_at <= 0 || p.played_at > t + 60 {
        t
    } else {
        p.played_at
    };
    let play_id = sqlx::query("INSERT INTO plays(user_id, track_id, played_at, listened_ms, skipped, device_id) VALUES (?, ?, ?, ?, ?, ?)")
        .bind(u.id).bind(p.track_id).bind(at).bind(p.listened_ms.clamp(0, 86_400_000)).bind(p.skipped).bind(&u.device_id)
        .execute(&st.db).await?.last_insert_rowid();
    crate::social::on_play(&st, play_id).await;
    Ok(StatusCode::NO_CONTENT)
}

// ---------- media ----------

#[derive(Deserialize, IntoParams)]
struct CoverQuery {
    /// Thumbnail edge in px (rounded up to 64/128/256/512); omit for the original.
    size: Option<u32>,
}

/// Covers are public: ids are unguessable content hashes, so `<img src>` works without auth.
#[utoipa::path(get, path = "/api/v1/covers/{cover_id}", tag = "media", security(()), params(("cover_id" = String, Path), CoverQuery),
    responses((status = 200, content_type = "image/jpeg"), (status = 404)))]
async fn cover(
    State(st): State<AppState>,
    Path(cover_id): Path<String>,
    Query(q): Query<CoverQuery>,
) -> AppResult<Response> {
    let path = crate::scanner::cover_file(&st, &cover_id, q.size).await?;
    let data = tokio::fs::read(path).await?;
    let mime = match image::guess_format(&data) {
        Ok(image::ImageFormat::Png) => "image/png",
        Ok(image::ImageFormat::WebP) => "image/webp",
        _ => "image/jpeg",
    };
    Ok((
        [
            (header::CONTENT_TYPE, mime),
            (header::CACHE_CONTROL, "public, max-age=31536000, immutable"),
        ],
        data,
    )
        .into_response())
}

#[derive(Deserialize, IntoParams)]
struct TierQuery {
    /// low | normal | high | original (default normal)
    tier: Option<Tier>,
}

#[utoipa::path(get, path = "/api/v1/tracks/{id}/stream-url", tag = "media", params(("id" = i64, Path), TierQuery),
    responses((status = 200, body = StreamUrl), (status = 403), (status = 404)))]
async fn stream_url(
    State(st): State<AppState>,
    _u: AuthUser,
    Path(id): Path<Id>,
    Query(q): Query<TierQuery>,
) -> AppResult<Json<StreamUrl>> {
    ensure(&st, "tracks", id).await?;
    let tier = q.tier.unwrap_or(Tier::Normal);
    if tier == Tier::Original && !setting_bool(&st.db, "allow_original", false).await {
        return Err(AppError::Forbidden);
    }
    let url = crate::stream::signed_url_with_info(&st, id, tier)
        .await?
        .ok_or(AppError::NotFound)?;
    Ok(Json(url))
}

#[utoipa::path(get, path = "/api/v1/tracks/{id}/lyrics", tag = "media", params(("id" = i64, Path)), responses((status = 200, body = Lyrics), (status = 404)))]
async fn lyrics(
    State(st): State<AppState>,
    _u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<Json<Lyrics>> {
    Ok(Json(crate::lyrics::get_lyrics(&st, id).await?))
}

/// Looks the track up on LRCLIB again (drops a cached LRCLIB answer or "none"; embedded and
/// sidecar lyrics are never touched). Within 30 s of the last lookup the cached answer is returned.
#[utoipa::path(post, path = "/api/v1/tracks/{id}/lyrics/refresh", tag = "media", params(("id" = i64, Path)), responses((status = 200, body = Lyrics), (status = 404)))]
async fn refresh_lyrics(
    State(st): State<AppState>,
    _u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<Json<Lyrics>> {
    Ok(Json(crate::lyrics::refresh_lyrics(&st, id).await?))
}

/// Songs on LRCLIB whose name is close to this track's (best first), for when no lyrics were
/// found: the user confirms one with `PUT .../lyrics/match`. 403 when online lookup is off.
#[utoipa::path(get, path = "/api/v1/tracks/{id}/lyrics/matches", tag = "media", params(("id" = i64, Path)), responses((status = 200, body = Vec<LyricsMatch>), (status = 403), (status = 404)))]
async fn lyrics_matches(
    State(st): State<AppState>,
    _u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<Json<Vec<LyricsMatch>>> {
    Ok(Json(crate::lyrics::find_matches(&st, id).await?))
}

#[derive(Deserialize, utoipa::ToSchema)]
struct LyricsMatchBody {
    lrclib_id: i64,
}

/// Keeps the lyrics of the LRCLIB record the user picked for this track, for good (only
/// synced lyrics in the file or an .lrc next to it take over).
#[utoipa::path(put, path = "/api/v1/tracks/{id}/lyrics/match", tag = "media", params(("id" = i64, Path)), request_body = LyricsMatchBody, responses((status = 200, body = Lyrics), (status = 400), (status = 404)))]
async fn attach_lyrics_match(
    State(st): State<AppState>,
    _u: AuthUser,
    Path(id): Path<Id>,
    Json(b): Json<LyricsMatchBody>,
) -> AppResult<Json<Lyrics>> {
    Ok(Json(
        crate::lyrics::attach_match(&st, id, b.lrclib_id).await?,
    ))
}

/// Forgets lyrics matched by hand; they are looked up as usual again.
#[utoipa::path(delete, path = "/api/v1/tracks/{id}/lyrics/match", tag = "media", params(("id" = i64, Path)), responses((status = 204)))]
async fn detach_lyrics_match(
    State(st): State<AppState>,
    _u: AuthUser,
    Path(id): Path<Id>,
) -> AppResult<StatusCode> {
    crate::lyrics::detach_match(&st, id).await?;
    Ok(StatusCode::NO_CONTENT)
}

// ---------- admin (JSON) ----------

#[utoipa::path(get, path = "/api/v1/admin/ping", tag = "admin", responses((status = 200, body = String), (status = 403)))]
async fn admin_ping(_a: AdminUser) -> &'static str {
    "pong"
}

#[utoipa::path(get, path = "/api/v1/admin/scan", tag = "admin", responses((status = 200, body = ScanStatus)))]
async fn scan_status(State(st): State<AppState>, _a: AdminUser) -> Json<ScanStatus> {
    Json(st.scan_status())
}

#[utoipa::path(post, path = "/api/v1/admin/scan", tag = "admin", responses((status = 202)))]
async fn start_scan(State(st): State<AppState>, _a: AdminUser) -> StatusCode {
    crate::scanner::trigger_scan(&st).await;
    StatusCode::ACCEPTED
}
