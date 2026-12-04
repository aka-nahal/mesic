//! Public share links for a track, album or playlist, with a small web player page at `/s/{token}`.
use crate::api::{track_row, TRACK_SELECT};
use crate::auth::AuthUser;
use crate::db::now;
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use axum::extract::{Path, Query, State};
use axum::http::{header, HeaderValue, StatusCode};
use axum::response::{Html, IntoResponse, Redirect, Response};
use axum::Json;
use mesic_core::*;
use serde::Deserialize;
use sqlx::Row;

const MAX_SHARES_PER_USER: i64 = 1000;

struct ShareRow {
    token: String,
    user_id: Id,
    owner: String,
    kind: ShareKind,
    target_id: Id,
    created_at: i64,
    expires_at: Option<i64>,
    views: i64,
}

fn parse_kind(s: &str) -> Option<ShareKind> {
    match s {
        "track" => Some(ShareKind::Track),
        "album" => Some(ShareKind::Album),
        "playlist" => Some(ShareKind::Playlist),
        _ => None,
    }
}

const SHARE_SELECT: &str = "SELECT s.token, s.user_id, u.username, s.kind, s.target_id, s.created_at, s.expires_at, s.views \
    FROM share_links s JOIN users u ON u.id = s.user_id";

fn share_row(r: &sqlx::sqlite::SqliteRow) -> Option<ShareRow> {
    Some(ShareRow {
        token: r.get(0),
        user_id: r.get(1),
        owner: r.get(2),
        kind: parse_kind(&r.get::<String, _>(3))?,
        target_id: r.get(4),
        created_at: r.get(5),
        expires_at: r.get(6),
        views: r.get(7),
    })
}

/// Name of the shared item (None when it no longer exists).
async fn target_title(st: &AppState, kind: ShareKind, id: Id) -> AppResult<Option<String>> {
    let sql = match kind {
        ShareKind::Track => "SELECT title FROM tracks WHERE id = ?",
        ShareKind::Album => "SELECT title FROM albums WHERE id = ?",
        ShareKind::Playlist => "SELECT name FROM playlists WHERE id = ?",
    };
    Ok(sqlx::query_scalar(sql)
        .bind(id)
        .fetch_optional(&st.db)
        .await?)
}

async fn to_link(st: &AppState, s: ShareRow) -> AppResult<ShareLink> {
    let title = target_title(st, s.kind, s.target_id)
        .await?
        .unwrap_or_default();
    Ok(ShareLink {
        url: format!("{}/s/{}", st.config.public_url, s.token),
        token: s.token,
        kind: s.kind,
        target_id: s.target_id,
        title,
        owner_id: s.user_id,
        owner: s.owner,
        created_at: s.created_at,
        expires_at: s.expires_at,
        views: s.views,
    })
}

async fn links(st: &AppState, rows: Vec<sqlx::sqlite::SqliteRow>) -> AppResult<Vec<ShareLink>> {
    let mut out = Vec::with_capacity(rows.len());
    for r in rows.iter().filter_map(share_row) {
        out.push(to_link(st, r).await?);
    }
    Ok(out)
}

/// All share links on the server, newest first (admin panel).
pub async fn list_all_shares(st: &AppState) -> AppResult<Vec<ShareLink>> {
    let rows = sqlx::query(&format!("{SHARE_SELECT} ORDER BY s.created_at DESC"))
        .fetch_all(&st.db)
        .await?;
    links(st, rows).await
}

/// Revokes (deletes) a share link; false when it did not exist. The link then answers 404.
pub async fn revoke_share(st: &AppState, token: &str) -> AppResult<bool> {
    let n = sqlx::query("DELETE FROM share_links WHERE token = ?")
        .bind(token)
        .execute(&st.db)
        .await?
        .rows_affected();
    Ok(n > 0)
}

#[utoipa::path(post, path = "/api/v1/shares", tag = "shares", request_body = CreateShare,
    responses((status = 200, body = ShareLink), (status = 400), (status = 404)))]
pub async fn create_share(
    State(st): State<AppState>,
    u: AuthUser,
    Json(req): Json<CreateShare>,
) -> AppResult<Json<ShareLink>> {
    match req.kind {
        ShareKind::Playlist => {
            crate::api::playlist_for(&st, &u, req.id, false).await?;
        }
        k => {
            target_title(&st, k, req.id)
                .await?
                .ok_or(AppError::NotFound)?;
        }
    }
    let expires_at = match req.expires_in_days {
        Some(d) if (1..=3650).contains(&d) => Some(now() + d as i64 * 86_400),
        Some(_) => {
            return Err(AppError::BadRequest(
                "expires_in_days must be 1-3650".into(),
            ))
        }
        None => None,
    };
    let n: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM share_links WHERE user_id = ?")
        .bind(u.id)
        .fetch_one(&st.db)
        .await?;
    if n >= MAX_SHARES_PER_USER {
        return Err(AppError::BadRequest("too many share links".into()));
    }
    let token = crate::auth::random_token(12);
    sqlx::query("INSERT INTO share_links(token, user_id, kind, target_id, created_at, expires_at) VALUES (?, ?, ?, ?, ?, ?)")
        .bind(&token).bind(u.id).bind(req.kind.as_str()).bind(req.id).bind(now()).bind(expires_at)
        .execute(&st.db).await?;
    let row = sqlx::query(&format!("{SHARE_SELECT} WHERE s.token = ?"))
        .bind(&token)
        .fetch_one(&st.db)
        .await?;
    Ok(Json(
        to_link(&st, share_row(&row).ok_or(AppError::NotFound)?).await?,
    ))
}

/// The caller's links plus every link to a playlist the caller owns (made by collaborators),
/// so the owner can see and revoke them.
#[utoipa::path(get, path = "/api/v1/shares", tag = "shares", responses((status = 200, body = Vec<ShareLink>)))]
pub async fn my_shares(State(st): State<AppState>, u: AuthUser) -> AppResult<Json<Vec<ShareLink>>> {
    let rows = sqlx::query(&format!(
        "{SHARE_SELECT} WHERE s.user_id = ?1 OR (s.kind = 'playlist' AND s.target_id IN \
         (SELECT id FROM playlists WHERE owner_id = ?1)) ORDER BY s.created_at DESC"
    ))
    .bind(u.id)
    .fetch_all(&st.db)
    .await?;
    Ok(Json(links(&st, rows).await?))
}

/// The link's creator, the owner of the shared playlist, or an admin revokes a link.
#[utoipa::path(delete, path = "/api/v1/shares/{token}", tag = "shares", params(("token" = String, Path)), responses((status = 204), (status = 404)))]
pub async fn delete_share(
    State(st): State<AppState>,
    u: AuthUser,
    Path(token): Path<String>,
) -> AppResult<StatusCode> {
    let owner: Option<(Id, Option<Id>)> = sqlx::query_as(
        "SELECT s.user_id, (SELECT p.owner_id FROM playlists p WHERE s.kind = 'playlist' AND p.id = s.target_id) \
         FROM share_links s WHERE s.token = ?",
    )
    .bind(&token)
    .fetch_optional(&st.db)
    .await?;
    match owner {
        Some((o, p)) if o == u.id || p == Some(u.id) || u.role == Role::Admin => {
            revoke_share(&st, &token).await?;
            Ok(StatusCode::NO_CONTENT)
        }
        _ => Err(AppError::NotFound),
    }
}

// ---------- public pages ----------

enum Lookup {
    Ok(ShareRow),
    Gone,
    Missing,
}

async fn lookup(st: &AppState, token: &str) -> AppResult<Lookup> {
    if token.len() > 64 {
        return Ok(Lookup::Missing);
    }
    let row = sqlx::query(&format!("{SHARE_SELECT} WHERE s.token = ?"))
        .bind(token)
        .fetch_optional(&st.db)
        .await?;
    let Some(s) = row.as_ref().and_then(share_row) else {
        return Ok(Lookup::Missing);
    };
    if s.expires_at.is_some_and(|e| e <= now()) {
        return Ok(Lookup::Gone);
    }
    // A playlist link only works while its creator may still read the playlist (owner,
    // collaborator, or public): removing a collaborator also ends their links.
    if s.kind == ShareKind::Playlist {
        let can_read: bool = sqlx::query_scalar(
            "SELECT EXISTS(SELECT 1 FROM playlists p WHERE p.id = ?1 AND (p.owner_id = ?2 OR p.public = 1 \
             OR EXISTS(SELECT 1 FROM playlist_collaborators c WHERE c.playlist_id = p.id AND c.user_id = ?2)))",
        )
        .bind(s.target_id)
        .bind(s.user_id)
        .fetch_one(&st.db)
        .await?;
        if !can_read {
            return Ok(Lookup::Missing);
        }
    }
    Ok(Lookup::Ok(s))
}

struct Shared {
    title: String,
    subtitle: String,
    tracks: Vec<Track>,
}

/// Tracks of a playlist as the share exposes them (smart playlists evaluated with the owner's stats).
async fn playlist_tracks(
    st: &AppState,
    id: Id,
    owner: Id,
    rules: Option<String>,
) -> AppResult<Vec<Track>> {
    match rules.and_then(|r| serde_json::from_str(&r).ok()) {
        Some(r) => crate::social::smart::evaluate(st, 0, owner, &r).await,
        None => Ok(sqlx::query(&format!(
            "{TRACK_SELECT} JOIN playlist_tracks pt ON pt.track_id = t.id WHERE pt.playlist_id = ?2 ORDER BY pt.position"
        ))
        .bind(0)
        .bind(id)
        .fetch_all(&st.db)
        .await?
        .iter()
        .map(track_row)
        .collect()),
    }
}

async fn shared_items(st: &AppState, s: &ShareRow) -> AppResult<Option<Shared>> {
    Ok(match s.kind {
        ShareKind::Track => {
            let rows = sqlx::query(&format!("{TRACK_SELECT} WHERE t.id = ?2"))
                .bind(0)
                .bind(s.target_id)
                .fetch_all(&st.db)
                .await?;
            let tracks: Vec<Track> = rows.iter().map(track_row).collect();
            tracks.first().cloned().map(|t| Shared {
                title: t.title.clone(),
                subtitle: format!("{} · {}", t.artist, t.album),
                tracks,
            })
        }
        ShareKind::Album => {
            let head: Option<(String, String, Option<i64>)> = sqlx::query_as(
                "SELECT al.title, ar.name, al.year FROM albums al JOIN artists ar ON ar.id = al.artist_id WHERE al.id = ?",
            )
            .bind(s.target_id).fetch_optional(&st.db).await?;
            match head {
                None => None,
                Some((title, artist, year)) => {
                    let rows = sqlx::query(&format!(
                        "{TRACK_SELECT} WHERE t.album_id = ?2 ORDER BY t.disc_no, t.track_no, t.title"
                    ))
                    .bind(0)
                    .bind(s.target_id)
                    .fetch_all(&st.db)
                    .await?;
                    Some(Shared {
                        title,
                        subtitle: match year {
                            Some(y) => format!("{artist} · {y}"),
                            None => artist,
                        },
                        tracks: rows.iter().map(track_row).collect(),
                    })
                }
            }
        }
        ShareKind::Playlist => {
            let head: Option<(String, Id, String, Option<String>)> = sqlx::query_as(
                "SELECT p.name, p.owner_id, u.username, p.smart_rules FROM playlists p JOIN users u ON u.id = p.owner_id WHERE p.id = ?",
            )
            .bind(s.target_id).fetch_optional(&st.db).await?;
            match head {
                None => None,
                Some((title, owner_id, owner, rules)) => Some(Shared {
                    title,
                    subtitle: format!("Playlist by {owner}"),
                    tracks: playlist_tracks(st, s.target_id, owner_id, rules).await?,
                }),
            }
        }
    })
}

pub(crate) fn esc(s: &str) -> String {
    let mut o = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => o.push_str("&amp;"),
            '<' => o.push_str("&lt;"),
            '>' => o.push_str("&gt;"),
            '"' => o.push_str("&quot;"),
            '\'' => o.push_str("&#39;"),
            c => o.push(c),
        }
    }
    o
}

fn fmt_dur(ms: i64) -> String {
    let s = ms / 1000;
    format!("{}:{:02}", s / 60, s % 60)
}

/// Public page shell (dark style, strict CSP, noindex); shared with the group invite page.
pub(crate) fn page(status: StatusCode, title: &str, body: &str) -> Response {
    let html = format!(
        r#"<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex"><title>{t}</title><style>{CSS}</style></head><body>{body}</body></html>"#,
        t = esc(title)
    );
    let mut res = (status, Html(html)).into_response();
    let h = res.headers_mut();
    h.insert(
        header::CONTENT_SECURITY_POLICY,
        HeaderValue::from_static("default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src 'self'; media-src *; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"),
    );
    h.insert(
        header::REFERRER_POLICY,
        HeaderValue::from_static("no-referrer"),
    );
    h.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    h.insert("x-robots-tag", HeaderValue::from_static("noindex"));
    res
}

pub(crate) fn message(status: StatusCode, title: &str, text: &str) -> Response {
    page(
        status,
        title,
        &format!(
            r#"<main class="msg"><h1>{}</h1><p>{}</p></main>"#,
            esc(title),
            esc(text)
        ),
    )
}

const CSS: &str = "*{box-sizing:border-box}body{margin:0;background:#0f0f12;color:#e8e8ee;font:15px/1.4 system-ui,-apple-system,Segoe UI,Roboto,sans-serif}\
main{max-width:720px;margin:0 auto;padding:24px 16px 120px}header{display:flex;gap:20px;align-items:flex-end;flex-wrap:wrap}\
header img{width:180px;height:180px;object-fit:cover;border-radius:8px;background:#222;box-shadow:0 8px 30px #0008}\
h1{margin:0 0 6px;font-size:28px;word-break:break-word}.sub{color:#9a9aa8}.btn{margin-top:14px;background:#1db954;color:#000;border:0;border-radius:999px;padding:10px 22px;font-weight:600;font-size:15px;cursor:pointer}\
ol{list-style:none;padding:0;margin:24px 0 0}li{display:flex;gap:12px;align-items:center;padding:8px 10px;border-radius:6px;cursor:pointer}\
li:hover{background:#1c1c22}li.on{background:#23232b}li.on .tt{color:#1db954}.n{width:22px;text-align:right;color:#777}.m{flex:1;min-width:0}\
.tt,.ar{white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.ar,.d{color:#9a9aa8;font-size:13px}\
footer{position:fixed;left:0;right:0;bottom:0;background:#16161bee;padding:10px 16px;border-top:1px solid #26262e}\
audio{width:100%}.msg{text-align:center;padding-top:20vh}.brand{color:#666;font-size:12px;margin-top:30px;text-align:center}\
a.btn{display:inline-block;text-decoration:none}.now{margin:24px 0 12px}";

const JS: &str = r#"(function(){var a=document.getElementById('a'),rows=[].slice.call(document.querySelectorAll('li[data-src]')),cur=-1;
function play(i){if(i<0||i>=rows.length)return;rows.forEach(function(r){r.classList.remove('on')});cur=i;rows[i].classList.add('on');a.src=rows[i].getAttribute('data-src');a.play();}
rows.forEach(function(r,i){r.addEventListener('click',function(){play(i)})});
a.addEventListener('ended',function(){play(cur+1)});
var im=document.getElementById('c');if(im)im.addEventListener('error',function(){im.style.visibility='hidden'});
var b=document.getElementById('p');if(b)b.addEventListener('click',function(){if(cur<0)play(0);else if(a.paused)a.play();else a.pause();});})();"#;

/// `GET /s/{token}`: the web player page. Expired → 410, unknown/revoked → 404.
pub async fn share_page(
    State(st): State<AppState>,
    Path(token): Path<String>,
) -> AppResult<Response> {
    let s = match lookup(&st, &token).await? {
        Lookup::Ok(s) => s,
        Lookup::Gone => {
            return Ok(message(
                StatusCode::GONE,
                "Link expired",
                "This share link has expired.",
            ))
        }
        Lookup::Missing => {
            return Ok(message(
                StatusCode::NOT_FOUND,
                "Not found",
                "This share link does not exist or was removed.",
            ))
        }
    };
    let Some(sh) = shared_items(&st, &s).await? else {
        return Ok(message(
            StatusCode::NOT_FOUND,
            "Not found",
            "The shared item is no longer available.",
        ));
    };
    sqlx::query("UPDATE share_links SET views = views + 1 WHERE token = ?")
        .bind(&token)
        .execute(&st.db)
        .await?;
    let tok = esc(&token);
    let mut list = String::new();
    for (i, t) in sh.tracks.iter().enumerate() {
        list.push_str(&format!(
            r#"<li data-src="/s/{tok}/stream/{id}"><span class="n">{n}</span><div class="m"><div class="tt">{title}</div><div class="ar">{artist}</div></div><span class="d">{d}</span></li>"#,
            id = t.id,
            n = i + 1,
            title = esc(&t.title),
            artist = esc(&t.artist),
            d = fmt_dur(t.duration_ms)
        ));
    }
    let body = format!(
        r#"<main><header><img id="c" src="/s/{tok}/cover?size=512" alt=""><div><div class="sub">{kind}</div><h1>{title}</h1><div class="sub">{sub} · {n} songs</div>
<button class="btn" id="p" type="button">Play</button></div></header><ol>{list}</ol><div class="brand">Shared from Mesic</div></main>
<footer><audio id="a" controls preload="none"></audio></footer><script>{JS}</script>"#,
        kind = match s.kind {
            ShareKind::Track => "Song",
            ShareKind::Album => "Album",
            ShareKind::Playlist => "Playlist",
        },
        title = esc(&sh.title),
        sub = esc(&sh.subtitle),
        n = sh.tracks.len(),
    );
    Ok(page(StatusCode::OK, &sh.title, &body))
}

/// `GET /s/{token}/stream/{track_id}`: redirect to a fresh signed URL (normal tier), only for a
/// track that belongs to the share.
pub async fn share_stream(
    State(st): State<AppState>,
    Path((token, track_id)): Path<(String, Id)>,
) -> AppResult<Response> {
    let s = match lookup(&st, &token).await? {
        Lookup::Ok(s) => s,
        Lookup::Gone => return Ok(StatusCode::GONE.into_response()),
        Lookup::Missing => return Err(AppError::NotFound),
    };
    let allowed = match s.kind {
        ShareKind::Track => s.target_id == track_id,
        ShareKind::Album => {
            let r: Option<i64> =
                sqlx::query_scalar("SELECT 1 FROM tracks WHERE id = ? AND album_id = ?")
                    .bind(track_id)
                    .bind(s.target_id)
                    .fetch_optional(&st.db)
                    .await?;
            r.is_some()
        }
        ShareKind::Playlist => {
            let p: Option<(Id, Option<String>)> =
                sqlx::query_as("SELECT owner_id, smart_rules FROM playlists WHERE id = ?")
                    .bind(s.target_id)
                    .fetch_optional(&st.db)
                    .await?;
            match p {
                // Random order: the page and this request see different samples, so check
                // the rules' conditions instead of the current sample.
                Some((owner, Some(rules)))
                    if serde_json::from_str::<serde_json::Value>(&rules)
                        .ok()
                        .and_then(|v| crate::social::smart::parse(&v).ok())
                        .is_some_and(|r| r.sort == Some(crate::social::smart::SortKey::Random)) =>
                {
                    let v: serde_json::Value = serde_json::from_str(&rules)?;
                    crate::social::smart::matches(&st, owner, &v, track_id).await?
                }
                Some((owner, rules)) => playlist_tracks(&st, s.target_id, owner, rules)
                    .await?
                    .iter()
                    .any(|t| t.id == track_id),
                None => false,
            }
        }
    };
    let exists: Option<i64> = sqlx::query_scalar("SELECT 1 FROM tracks WHERE id = ?")
        .bind(track_id)
        .fetch_optional(&st.db)
        .await?;
    if !allowed || exists.is_none() {
        return Err(AppError::NotFound);
    }
    let url = crate::stream::signed_url(&st, track_id, Tier::Normal).url;
    let mut res = Redirect::temporary(&url).into_response();
    res.headers_mut()
        .insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    Ok(res)
}

#[derive(Deserialize)]
pub struct SizeQuery {
    size: Option<u32>,
}

/// `GET /s/{token}/cover?size=`: cover of the shared item.
pub async fn share_cover(
    State(st): State<AppState>,
    Path(token): Path<String>,
    Query(q): Query<SizeQuery>,
) -> AppResult<Response> {
    let Lookup::Ok(s) = lookup(&st, &token).await? else {
        return Err(AppError::NotFound);
    };
    let path = match s.kind {
        ShareKind::Playlist => {
            let r = sqlx::query(&format!("{} WHERE p.id = ?", crate::api::PLAYLIST_SELECT))
                .bind(s.target_id)
                .fetch_optional(&st.db)
                .await?
                .ok_or(AppError::NotFound)?;
            crate::social::cover::cover_path(&st, &crate::api::playlist_row(&r), q.size).await?
        }
        ShareKind::Album | ShareKind::Track => {
            let sql = if s.kind == ShareKind::Album {
                "SELECT COALESCE(cover_id, (SELECT cover_id FROM tracks WHERE album_id = albums.id AND cover_id IS NOT NULL LIMIT 1)) FROM albums WHERE id = ?"
            } else {
                "SELECT COALESCE(t.cover_id, al.cover_id) FROM tracks t JOIN albums al ON al.id = t.album_id WHERE t.id = ?"
            };
            let c: Option<String> = sqlx::query_scalar(sql)
                .bind(s.target_id)
                .fetch_optional(&st.db)
                .await?
                .flatten();
            crate::scanner::cover_file(&st, &c.ok_or(AppError::NotFound)?, q.size).await?
        }
    };
    crate::social::cover::image_response(path, "public, max-age=300").await
}
