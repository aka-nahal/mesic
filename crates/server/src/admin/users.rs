//! Users (create, password, role, downloads, delete), devices, per-user stats, playlists, share links.
use super::{flash, fmt_time, render, Admin, Ctx, FlashQ, OrFail, PageResult};
use crate::auth;
use crate::state::AppState;
use askama::Template;
use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::Form;
use mesic_core::{Id, Role};
use serde::Deserialize;

type UserTuple = (Id, String, String, bool, i64, i64, bool);
type DeviceTuple = (String, String, String, i64, Option<i64>, Option<i64>, bool);
type PlaylistTuple = (Id, String, String, i64, bool, bool, bool, i64);
type ShareTuple = (
    String,
    String,
    String,
    Option<String>,
    i64,
    Option<i64>,
    i64,
);

pub(crate) struct UserRow {
    pub id: Id,
    pub username: String,
    pub admin: bool,
    pub downloads: bool,
    pub devices: i64,
    pub created: String,
    pub me: bool,
    pub subsonic: bool,
}

#[derive(Template)]
#[template(path = "admin/users.html")]
struct UsersPage {
    c: Ctx,
    users: Vec<UserRow>,
}

pub(crate) async fn list(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> PageResult {
    let rows: Vec<UserTuple> = sqlx::query_as(
        "SELECT u.id, u.username, u.role, u.downloads_enabled, \
         (SELECT COUNT(*) FROM devices d WHERE d.user_id = u.id AND d.revoked = 0), u.created_at, \
         u.subsonic_password IS NOT NULL FROM users u ORDER BY u.username",
    )
    .fetch_all(&st.db)
    .await
    .or_fail()?;
    let users = rows
        .into_iter()
        .map(
            |(id, username, role, downloads, devices, created, subsonic)| UserRow {
                me: id == a.0.id,
                subsonic,
                id,
                username,
                admin: role == "admin",
                downloads,
                devices,
                created: fmt_time(Some(created)),
            },
        )
        .collect();
    Ok(render(&UsersPage {
        c: Ctx::new(&st, &a, "users", &f),
        users,
    }))
}

#[derive(Deserialize)]
pub(crate) struct CreateForm {
    username: String,
    password: String,
    role: String,
}

pub(crate) async fn create(
    State(st): State<AppState>,
    a: Admin,
    Form(f): Form<CreateForm>,
) -> Response {
    let role = if f.role == "admin" {
        Role::Admin
    } else {
        Role::User
    };
    match auth::create_user(&st, &f.username, &f.password, role).await {
        Ok(_) => {
            tracing::info!("user '{}' created by {}", f.username.trim(), a.0.username);
            flash(
                &st,
                "/admin/users",
                &format!("Created user {}.", f.username.trim()),
            )
        }
        Err(crate::error::AppError::BadRequest(m)) => flash(
            &st,
            "/admin/users",
            &format!("!Could not create user: {m} (password needs 4+ characters)."),
        ),
        Err(e) => super::fail(format!("{e:?}")),
    }
}

async fn username(st: &AppState, id: Id) -> Result<String, Response> {
    sqlx::query_scalar::<_, String>("SELECT username FROM users WHERE id = ?")
        .bind(id)
        .fetch_optional(&st.db)
        .await
        .or_fail()?
        .ok_or_else(|| StatusCode::NOT_FOUND.into_response())
}

#[derive(Deserialize)]
pub(crate) struct PasswordForm {
    password: String,
}

pub(crate) async fn password(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    Form(f): Form<PasswordForm>,
) -> PageResult {
    let name = username(&st, id).await?;
    let back = format!("/admin/users/{id}");
    Ok(match auth::set_password(&st, id, &f.password).await {
        Ok(()) => {
            tracing::info!("password of '{name}' reset by {}", a.0.username);
            if id == a.0.id {
                // set_password ends all sessions, including this one.
                return Ok(axum::response::Redirect::to("/admin/login").into_response());
            }
            flash(
                &st,
                &back,
                &format!(
                    "Password of {name} changed; their sessions and app logins were signed out."
                ),
            )
        }
        Err(_) => flash(&st, &back, "!Password must be at least 4 characters."),
    })
}

#[derive(Deserialize)]
pub(crate) struct RoleForm {
    role: String,
}

pub(crate) async fn role(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    Form(f): Form<RoleForm>,
) -> PageResult {
    let name = username(&st, id).await?;
    if id == a.0.id {
        return Ok(flash(
            &st,
            "/admin/users",
            "!You can't change your own role.",
        ));
    }
    let role = if f.role == "admin" { "admin" } else { "user" };
    sqlx::query("UPDATE users SET role = ? WHERE id = ?")
        .bind(role)
        .bind(id)
        .execute(&st.db)
        .await
        .or_fail()?;
    if role == "user" {
        // Drop admin panel sessions and app tokens (their JWTs carry the old role).
        sqlx::query("DELETE FROM sessions WHERE user_id = ?")
            .bind(id)
            .execute(&st.db)
            .await
            .or_fail()?;
        sqlx::query("DELETE FROM refresh_tokens WHERE user_id = ?")
            .bind(id)
            .execute(&st.db)
            .await
            .or_fail()?;
    }
    tracing::info!("role of '{name}' set to {role} by {}", a.0.username);
    Ok(flash(
        &st,
        "/admin/users",
        &format!("{name} is now {role}."),
    ))
}

#[derive(Deserialize)]
pub(crate) struct ToggleForm {
    enabled: String,
}

pub(crate) async fn downloads(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    Form(f): Form<ToggleForm>,
) -> PageResult {
    let name = username(&st, id).await?;
    let on = f.enabled == "1";
    sqlx::query("UPDATE users SET downloads_enabled = ? WHERE id = ?")
        .bind(on)
        .bind(id)
        .execute(&st.db)
        .await
        .or_fail()?;
    tracing::info!("downloads for '{name}' set to {on} by {}", a.0.username);
    let msg = if on {
        format!("Downloads enabled for {name}.")
    } else {
        format!("Downloads disabled for {name}; their offline files lock at the next check-in.")
    };
    Ok(flash(&st, "/admin/users", &msg))
}

pub(crate) async fn delete(State(st): State<AppState>, a: Admin, Path(id): Path<Id>) -> PageResult {
    let name = username(&st, id).await?;
    if id == a.0.id {
        return Ok(flash(
            &st,
            "/admin/users",
            "!You can't delete your own account.",
        ));
    }
    sqlx::query("DELETE FROM users WHERE id = ?")
        .bind(id)
        .execute(&st.db)
        .await
        .or_fail()?;
    tracing::info!("user '{name}' deleted by {}", a.0.username);
    Ok(flash(&st, "/admin/users", &format!("Deleted {name}.")))
}

// ---------- user detail: devices + stats ----------

pub(crate) struct DeviceRow {
    pub id: String,
    pub name: String,
    pub platform: String,
    pub created: String,
    pub last_seen: String,
    pub last_checkin: String,
    pub revoked: bool,
    pub expired: bool,
}

pub(crate) struct Count {
    pub name: String,
    pub plays: i64,
}

pub(crate) struct UserStats {
    pub plays: i64,
    pub minutes: i64,
    pub plays_30d: i64,
    pub skips: i64,
    pub last_played: String,
    pub top_artists: Vec<Count>,
    pub top_tracks: Vec<Count>,
}

async fn user_stats(st: &AppState, id: Id, top: i64) -> sqlx::Result<UserStats> {
    let (plays, ms, plays_30d, skips, last): (i64, i64, i64, i64, Option<i64>) = sqlx::query_as(
        "SELECT COUNT(*), COALESCE(SUM(listened_ms), 0), COALESCE(SUM(played_at > ?2), 0), \
         COALESCE(SUM(skipped), 0), MAX(played_at) FROM plays WHERE user_id = ?1",
    )
    .bind(id)
    .bind(crate::db::now() - 30 * 86400)
    .fetch_one(&st.db)
    .await?;
    let top_artists = sqlx::query_as::<_, (String, i64)>(
        "SELECT ar.name, COUNT(*) AS n FROM plays p JOIN tracks t ON t.id = p.track_id \
         JOIN artists ar ON ar.id = t.artist_id WHERE p.user_id = ? GROUP BY ar.id ORDER BY n DESC, ar.name LIMIT ?",
    )
    .bind(id)
    .bind(top)
    .fetch_all(&st.db)
    .await?;
    let top_tracks = sqlx::query_as::<_, (String, i64)>(
        "SELECT t.title || ' — ' || ar.name, COUNT(*) AS n FROM plays p JOIN tracks t ON t.id = p.track_id \
         JOIN artists ar ON ar.id = t.artist_id WHERE p.user_id = ? GROUP BY t.id ORDER BY n DESC, t.title LIMIT ?",
    )
    .bind(id)
    .bind(top)
    .fetch_all(&st.db)
    .await?;
    let c = |v: Vec<(String, i64)>| {
        v.into_iter()
            .map(|(name, plays)| Count { name, plays })
            .collect()
    };
    Ok(UserStats {
        plays,
        minutes: ms / 60_000,
        plays_30d,
        skips,
        last_played: fmt_time(last),
        top_artists: c(top_artists),
        top_tracks: c(top_tracks),
    })
}

#[derive(Template)]
#[template(path = "admin/user.html")]
struct UserPage {
    c: Ctx,
    id: Id,
    username: String,
    admin: bool,
    downloads: bool,
    me: bool,
    devices: Vec<DeviceRow>,
    stats: UserStats,
    checkin_days: i64,
    has_subsonic: bool,
    new_subsonic: Option<String>,
}

pub(crate) async fn detail(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    Query(f): Query<FlashQ>,
) -> PageResult {
    detail_page(&st, &a, id, Ctx::new(&st, &a, "users", &f), None).await
}

/// User page; `new_subsonic` is a freshly generated app password, shown once (never in a URL).
async fn detail_page(
    st: &AppState,
    a: &Admin,
    id: Id,
    c: Ctx,
    new_subsonic: Option<String>,
) -> PageResult {
    let st = st.clone();
    let (username, role, downloads, has_subsonic): (String, String, bool, bool) =
        sqlx::query_as("SELECT username, role, downloads_enabled, subsonic_password IS NOT NULL FROM users WHERE id = ?")
            .bind(id)
            .fetch_optional(&st.db)
            .await
            .or_fail()?
            .ok_or_else(|| StatusCode::NOT_FOUND.into_response())?;
    let days: i64 = crate::db::setting(&st.db, "download_checkin_days")
        .await
        .and_then(|v| v.parse().ok())
        .unwrap_or(30);
    let cutoff = crate::db::now() - days * 86400;
    let rows: Vec<DeviceTuple> = sqlx::query_as(
        "SELECT id, name, platform, created_at, last_seen, last_checkin, revoked FROM devices \
         WHERE user_id = ? ORDER BY revoked, COALESCE(last_seen, created_at) DESC",
    )
    .bind(id)
    .fetch_all(&st.db)
    .await
    .or_fail()?;
    let devices = rows
        .into_iter()
        .map(
            |(did, name, platform, created, seen, checkin, revoked)| DeviceRow {
                id: did,
                name,
                platform,
                created: fmt_time(Some(created)),
                last_seen: fmt_time(seen),
                last_checkin: fmt_time(checkin),
                revoked,
                expired: checkin.is_none_or(|c| c < cutoff),
            },
        )
        .collect();
    let stats = user_stats(&st, id, 10).await.or_fail()?;
    Ok(render(&UserPage {
        c,
        has_subsonic,
        new_subsonic,
        me: id == a.0.id,
        id,
        username,
        admin: role == "admin",
        downloads,
        devices,
        stats,
        checkin_days: days,
    }))
}

#[derive(Deserialize)]
pub(crate) struct SubsonicForm {
    action: String,
    #[serde(default)]
    password: String,
}

/// Generate / set / clear a user's Subsonic app password (token auth for Feishin, Symfonium, ...).
pub(crate) async fn subsonic(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    Form(f): Form<SubsonicForm>,
) -> PageResult {
    let name = username(&st, id).await?;
    let back = format!("/admin/users/{id}");
    let (pw, msg) = match f.action.as_str() {
        "generate" => (
            Some(auth::random_token(18)),
            "New Subsonic app password generated.",
        ),
        "set" => {
            let p = f.password.trim().to_string();
            if p.len() < 8 || p.len() > 128 {
                return Ok(flash(
                    &st,
                    &back,
                    "!Subsonic app password must be 8-128 characters.",
                ));
            }
            (Some(p), "Subsonic app password set.")
        }
        "clear" => (
            None,
            "Subsonic app password cleared; token logins are disabled for this user.",
        ),
        _ => return Err(StatusCode::BAD_REQUEST.into_response()),
    };
    let saved = crate::subsonic::auth::set_subsonic_password(&st, id, pw.as_deref()).await;
    if saved.is_err() {
        return Ok(flash(
            &st,
            &back,
            "!Could not save the Subsonic app password (it may be in use by another account).",
        ));
    }
    tracing::info!(
        "subsonic app password of '{name}' {} by {}",
        f.action,
        a.0.username
    );
    if f.action == "generate" {
        // Render directly so the password is shown once and never lands in a URL or history.
        let c = Ctx {
            user: a.0.username.clone(),
            active: "users",
            msg: Some(msg.into()),
            err: false,
        };
        return detail_page(&st, &a, id, c, pw).await;
    }
    Ok(flash(&st, &back, msg))
}

pub(crate) async fn revoke_device(
    State(st): State<AppState>,
    a: Admin,
    Path(did): Path<String>,
) -> PageResult {
    let row: Option<(Id, String)> =
        sqlx::query_as("UPDATE devices SET revoked = 1 WHERE id = ? RETURNING user_id, name")
            .bind(&did)
            .fetch_optional(&st.db)
            .await
            .or_fail()?;
    let (uid, name) = row.ok_or_else(|| StatusCode::NOT_FOUND.into_response())?;
    sqlx::query("DELETE FROM refresh_tokens WHERE device_id = ?")
        .bind(&did)
        .execute(&st.db)
        .await
        .or_fail()?;
    tracing::info!("device '{name}' of user {uid} revoked by {}", a.0.username);
    Ok(flash(
        &st,
        &format!("/admin/users/{uid}"),
        &format!("Revoked {name}; its downloads lock at the next check-in."),
    ))
}

// ---------- stats overview ----------

pub(crate) struct StatsRow {
    pub id: Id,
    pub username: String,
    pub stats: UserStats,
}

#[derive(Template)]
#[template(path = "admin/stats.html")]
struct StatsPage {
    c: Ctx,
    rows: Vec<StatsRow>,
}

pub(crate) async fn stats(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> PageResult {
    let users: Vec<(Id, String)> =
        sqlx::query_as("SELECT id, username FROM users ORDER BY username")
            .fetch_all(&st.db)
            .await
            .or_fail()?;
    let mut rows = Vec::with_capacity(users.len());
    for (id, username) in users {
        rows.push(StatsRow {
            id,
            username,
            stats: user_stats(&st, id, 3).await.or_fail()?,
        });
    }
    rows.sort_by(|a, b| {
        b.stats
            .minutes
            .cmp(&a.stats.minutes)
            .then(b.stats.plays.cmp(&a.stats.plays))
    });
    Ok(render(&StatsPage {
        c: Ctx::new(&st, &a, "stats", &f),
        rows,
    }))
}

// ---------- playlists ----------

pub(crate) struct PlaylistRow {
    pub id: Id,
    pub name: String,
    pub owner: String,
    pub tracks: i64,
    pub kind: &'static str,
    pub updated: String,
}

#[derive(Template)]
#[template(path = "admin/playlists.html")]
struct PlaylistsPage {
    c: Ctx,
    rows: Vec<PlaylistRow>,
}

pub(crate) async fn playlists(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> PageResult {
    let rows: Vec<PlaylistTuple> = sqlx::query_as(
        "SELECT p.id, p.name, u.username, (SELECT COUNT(*) FROM playlist_tracks pt WHERE pt.playlist_id = p.id), \
         p.smart_rules IS NOT NULL, p.collaborative, p.public, p.updated_at \
         FROM playlists p JOIN users u ON u.id = p.owner_id ORDER BY u.username, p.name",
    )
    .fetch_all(&st.db)
    .await
    .or_fail()?;
    let rows = rows
        .into_iter()
        .map(
            |(id, name, owner, tracks, smart, collab, public, updated)| PlaylistRow {
                id,
                name,
                owner,
                tracks,
                kind: if smart {
                    "smart"
                } else if collab {
                    "collaborative"
                } else if public {
                    "public"
                } else {
                    "private"
                },
                updated: fmt_time(Some(updated)),
            },
        )
        .collect();
    Ok(render(&PlaylistsPage {
        c: Ctx::new(&st, &a, "playlists", &f),
        rows,
    }))
}

pub(crate) async fn delete_playlist(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
) -> PageResult {
    let name: Option<String> =
        sqlx::query_scalar("DELETE FROM playlists WHERE id = ? RETURNING name")
            .bind(id)
            .fetch_optional(&st.db)
            .await
            .or_fail()?;
    let name = name.ok_or_else(|| StatusCode::NOT_FOUND.into_response())?;
    tracing::info!("playlist '{name}' deleted by {}", a.0.username);
    Ok(flash(
        &st,
        "/admin/playlists",
        &format!("Deleted playlist {name}."),
    ))
}

// ---------- share links ----------

pub(crate) struct ShareRow {
    pub token: String,
    pub short: String,
    pub owner: String,
    pub kind: String,
    pub target: String,
    pub created: String,
    pub expires: String,
    pub expired: bool,
    pub views: i64,
}

#[derive(Template)]
#[template(path = "admin/shares.html")]
struct SharesPage {
    c: Ctx,
    rows: Vec<ShareRow>,
}

pub(crate) async fn shares(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
) -> PageResult {
    let rows: Vec<ShareTuple> = sqlx::query_as(
        "SELECT s.token, u.username, s.kind, CASE s.kind \
           WHEN 'track' THEN (SELECT title FROM tracks WHERE id = s.target_id) \
           WHEN 'album' THEN (SELECT title FROM albums WHERE id = s.target_id) \
           WHEN 'playlist' THEN (SELECT name FROM playlists WHERE id = s.target_id) \
           WHEN 'artist' THEN (SELECT name FROM artists WHERE id = s.target_id) END, \
         s.created_at, s.expires_at, s.views FROM share_links s JOIN users u ON u.id = s.user_id \
         ORDER BY s.created_at DESC",
    )
    .fetch_all(&st.db)
    .await
    .or_fail()?;
    let now = crate::db::now();
    let rows = rows
        .into_iter()
        .map(
            |(token, owner, kind, target, created, expires, views)| ShareRow {
                short: token.chars().take(8).collect::<String>() + "…",
                token,
                owner,
                kind,
                target: target.unwrap_or_else(|| "(deleted)".into()),
                created: fmt_time(Some(created)),
                expires: expires
                    .map(|e| fmt_time(Some(e)))
                    .unwrap_or_else(|| "never".into()),
                expired: expires.is_some_and(|e| e < now),
                views,
            },
        )
        .collect();
    Ok(render(&SharesPage {
        c: Ctx::new(&st, &a, "shares", &f),
        rows,
    }))
}

pub(crate) async fn revoke_share(
    State(st): State<AppState>,
    a: Admin,
    Path(token): Path<String>,
) -> PageResult {
    let r = sqlx::query("DELETE FROM share_links WHERE token = ?")
        .bind(&token)
        .execute(&st.db)
        .await
        .or_fail()?;
    if r.rows_affected() == 0 {
        return Err(StatusCode::NOT_FOUND.into_response());
    }
    tracing::info!("share link revoked by {}", a.0.username);
    Ok(flash(&st, "/admin/shares", "Share link revoked."))
}
