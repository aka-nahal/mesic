//! Users (create, password, role, downloads, delete), devices, per-user stats, playlists, share links.
use super::{flash, fmt_time, render, Admin, Ctx, FlashQ, OrFail, PageResult};
use crate::auth;
use crate::state::AppState;
use askama::Template;
use axum::extract::{Path, Query, State};
use axum::http::{HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::Form;
use mesic_core::{Id, Role};
use serde::Deserialize;

type UserTuple = (
    Id,
    String,
    String,
    bool,
    bool,
    i64,
    i64,
    bool,
    i64,
    i64,
    i64,
);
type DeviceTuple = (String, String, String, i64, Option<i64>, Option<i64>, bool);
type PlaylistTuple = (
    Id,
    String,
    Option<String>,
    Id,
    String,
    i64,
    i64,
    bool,
    bool,
    bool,
    i64,
);

/// Relative time in the past: "just now", "5 min ago", "3 h ago", "2 days ago"; the date
/// after ~2 months; "never" for None.
pub(crate) fn ago(t: Option<i64>, now: i64) -> String {
    let Some(t) = t.filter(|t| *t > 0) else {
        return "never".into();
    };
    let s = now - t;
    if s < 0 {
        return until(Some(t), now);
    }
    match s {
        0..60 => "just now".into(),
        60..3600 => format!("{} min ago", s / 60),
        3600..86400 => format!("{} h ago", s / 3600),
        86400..172800 => "yesterday".into(),
        172800..1209600 => format!("{} days ago", s / 86400),
        1209600..5184000 => format!("{} weeks ago", s / 604800),
        _ => fmt_time(Some(t))[..10].to_string(),
    }
}

/// Relative time in the future: "in 5 min", "in 3 h", "in 2 days"; past times use [`ago`].
pub(crate) fn until(t: Option<i64>, now: i64) -> String {
    let Some(t) = t else {
        return "never".into();
    };
    let s = t - now;
    if s < 0 {
        return ago(Some(t), now);
    }
    match s {
        0..60 => "in under a minute".into(),
        60..3600 => format!("in {} min", s / 60),
        3600..86400 => format!("in {} h", s / 3600),
        86400..172800 => "in 1 day".into(),
        172800..5184000 => format!("in {} days", s / 86400),
        _ => fmt_time(Some(t))[..10].to_string(),
    }
}

/// Upper-case first letter of a name, for avatars.
pub(crate) fn initial(name: &str) -> String {
    name.chars()
        .next()
        .map_or_else(|| "?".into(), |c| c.to_uppercase().collect())
}

/// Stable avatar colour (0-5) for a name.
pub(crate) fn hue(name: &str) -> u32 {
    name.to_lowercase()
        .bytes()
        .fold(7u32, |a, b| a.wrapping_mul(31).wrapping_add(u32::from(b)))
        % 6
}

/// 125 min -> "2 h 5 min"; 40 -> "40 min".
fn fmt_minutes(m: i64) -> String {
    if m >= 60 {
        format!("{} h {} min", m / 60, m % 60)
    } else {
        format!("{m} min")
    }
}

/// "YYYY-MM-DD" of a unix time.
fn day_of(t: i64) -> String {
    fmt_time(Some(t))[..10].to_string()
}

/// `?tab=` on the user page (which section opens first).
#[derive(Deserialize, Default)]
pub(crate) struct TabQ {
    #[serde(default)]
    tab: String,
}

/// `?q=` prefill for the client-side search on list pages.
#[derive(Deserialize, Default)]
pub(crate) struct SearchQ {
    #[serde(default)]
    q: String,
}

/// After a refused "New user": the typed username, role and the field at fault, so the dialog
/// reopens with the error (the password is never sent back).
#[derive(Deserialize, Default)]
pub(crate) struct NewUserQ {
    new: Option<String>,
    #[serde(default)]
    role: String,
    #[serde(default)]
    field: String,
}

/// The "New user" dialog, reopened after an error.
pub(crate) struct NewUserErr {
    pub msg: String,
    pub username: String,
    pub admin: bool,
    /// "username" or "password": the input marked invalid.
    pub field: String,
}

pub(crate) struct UserRow {
    pub id: Id,
    pub username: String,
    pub initial: String,
    pub hue: u32,
    pub admin: bool,
    pub downloads: bool,
    pub disabled: bool,
    pub devices: i64,
    pub created: String,
    pub created_day: String,
    pub me: bool,
    pub subsonic: bool,
    pub plays: i64,
    pub playlists: i64,
    pub last_active: String,
    pub last_active_full: String,
    pub last_active_ts: i64,
    pub recent: bool,
}

impl UserRow {
    /// Space-separated filter tokens for the list page.
    pub fn kinds(&self) -> String {
        let mut k = vec![if self.admin { "admin" } else { "user" }];
        if self.disabled {
            k.push("suspended");
        }
        if self.recent {
            k.push("recent");
        }
        k.join(" ")
    }
}

#[derive(Template)]
#[template(path = "admin/users.html")]
struct UsersPage {
    c: Ctx,
    users: Vec<UserRow>,
    admins: usize,
    recent: usize,
    suspended: usize,
    devices: i64,
    subsonic: usize,
    q: String,
    new_err: Option<NewUserErr>,
}

pub(crate) async fn list(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
    Query(s): Query<SearchQ>,
    Query(n): Query<NewUserQ>,
) -> PageResult {
    let rows: Vec<UserTuple> = sqlx::query_as(
        "SELECT u.id, u.username, u.role, u.downloads_enabled, u.disabled, \
         (SELECT COUNT(*) FROM devices d WHERE d.user_id = u.id AND d.revoked = 0), u.created_at, \
         u.subsonic_password IS NOT NULL, \
         (SELECT COUNT(*) FROM plays p WHERE p.user_id = u.id), \
         (SELECT COUNT(*) FROM playlists pl WHERE pl.owner_id = u.id), \
         MAX(COALESCE((SELECT MAX(last_seen) FROM devices d WHERE d.user_id = u.id), 0), \
             COALESCE((SELECT MAX(played_at) FROM plays p WHERE p.user_id = u.id), 0), \
             COALESCE((SELECT MAX(created_at) FROM sessions s WHERE s.user_id = u.id), 0)) \
         FROM users u ORDER BY u.username",
    )
    .fetch_all(&st.db)
    .await
    .or_fail()?;
    let now = crate::db::now();
    let users: Vec<UserRow> = rows
        .into_iter()
        .map(
            |(
                id,
                username,
                role,
                downloads,
                disabled,
                devices,
                created,
                subsonic,
                plays,
                playlists,
                last,
            )| {
                let last = (last > 0).then_some(last);
                UserRow {
                    me: id == a.0.id,
                    subsonic,
                    id,
                    initial: initial(&username),
                    hue: hue(&username),
                    username,
                    admin: role == "admin",
                    downloads,
                    disabled,
                    devices,
                    created: fmt_time(Some(created)),
                    created_day: day_of(created),
                    plays,
                    playlists,
                    last_active: ago(last, now),
                    last_active_full: fmt_time(last),
                    last_active_ts: last.unwrap_or(0),
                    recent: last.is_some_and(|t| now - t < 7 * 86400),
                }
            },
        )
        .collect();
    // A refused create shows its error inside the reopened dialog instead of the page flash.
    let (msg, err) = f.verify(&st);
    let (c, new_err) = match (msg, n.new) {
        (Some(m), Some(username)) if err => (
            Ctx::with_msg(&st, &a, "users", None, false),
            Some(NewUserErr {
                msg: m,
                username,
                admin: n.role == "admin",
                field: n.field,
            }),
        ),
        (msg, _) => (Ctx::with_msg(&st, &a, "users", msg, err), None),
    };
    Ok(render(&UsersPage {
        c,
        new_err,
        admins: users.iter().filter(|u| u.admin).count(),
        recent: users.iter().filter(|u| u.recent).count(),
        suspended: users.iter().filter(|u| u.disabled).count(),
        devices: users.iter().map(|u| u.devices).sum(),
        subsonic: users.iter().filter(|u| u.subsonic).count(),
        users,
        q: s.q,
    }))
}

/// Where a user action returns to: the user page (`back=user`, optional `tab`) or the list.
#[derive(Deserialize, Default)]
pub(crate) struct Back {
    #[serde(default)]
    back: String,
    #[serde(default)]
    tab: String,
}

impl Back {
    fn path(&self, id: Id) -> String {
        if self.back == "user" {
            let tab = if self.tab.is_empty() {
                "access"
            } else {
                &self.tab
            };
            format!("/admin/users/{id}?tab={}", super::enc(tab))
        } else {
            "/admin/users".into()
        }
    }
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
    let name = f.username.trim();
    // Same rules as auth::create_user, checked here to say which one failed.
    let (msg, field) = if name.is_empty() {
        ("Enter a username.".to_string(), "username")
    } else if name.len() > 64 {
        (
            "The username is too long (64 characters at most).".to_string(),
            "username",
        )
    } else if f.password.len() < 4 {
        (
            "The password is too short: use at least 4 characters.".to_string(),
            "password",
        )
    } else {
        match auth::create_user(&st, name, &f.password, role).await {
            Ok(_) => {
                tracing::info!("user '{name}' created by {}", a.0.username);
                return flash(&st, "/admin/users", &format!("Created user {name}."));
            }
            Err(crate::error::AppError::BadRequest(m)) if m == "username taken" => (
                format!("The username {name} is already taken. Choose another one."),
                "username",
            ),
            Err(crate::error::AppError::BadRequest(m)) => {
                (format!("Could not create the user: {m}."), "username")
            }
            Err(e) => return super::fail(format!("{e:?}")),
        }
    };
    let back = format!(
        "/admin/users?new={}&role={}&field={field}",
        super::enc(name),
        if role == Role::Admin { "admin" } else { "user" }
    );
    flash(&st, &back, &format!("!{msg}"))
}

pub(crate) async fn username(st: &AppState, id: Id) -> Result<String, Response> {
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
    let back = format!("/admin/users/{id}?tab=access");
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
    #[serde(flatten)]
    back: Back,
}

pub(crate) async fn role(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    Form(f): Form<RoleForm>,
) -> PageResult {
    let name = username(&st, id).await?;
    let back = f.back.path(id);
    if id == a.0.id {
        return Ok(flash(&st, &back, "!You can't change your own role."));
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
    // Access tokens carry the role: end them (and open sockets re-check) either way.
    auth::revoke_access_tokens(&st, id)
        .await
        .map_err(|e| super::fail(format!("{e:?}")))?;
    tracing::info!("role of '{name}' set to {role} by {}", a.0.username);
    Ok(flash(&st, &back, &format!("{name} is now {role}.")))
}

#[derive(Deserialize)]
pub(crate) struct ToggleForm {
    enabled: String,
    #[serde(flatten)]
    back: Back,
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
    Ok(flash(&st, &f.back.path(id), &msg))
}

/// Ends every admin/player session, app login and access token of user `id`.
async fn end_all_logins(st: &AppState, id: Id) -> Result<(), Response> {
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
    auth::revoke_access_tokens(st, id)
        .await
        .map_err(|e| super::fail(format!("{e:?}")))
}

/// Suspends (`enabled=0`) or restores (`enabled=1`) an account. A suspended user can't sign in
/// anywhere and is signed out at once; their data stays.
pub(crate) async fn status(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
    Form(f): Form<ToggleForm>,
) -> PageResult {
    let name = username(&st, id).await?;
    let back = f.back.path(id);
    if id == a.0.id {
        return Ok(flash(&st, &back, "!You can't suspend your own account."));
    }
    let on = f.enabled == "1";
    sqlx::query("UPDATE users SET disabled = ? WHERE id = ?")
        .bind(!on)
        .bind(id)
        .execute(&st.db)
        .await
        .or_fail()?;
    if !on {
        end_all_logins(&st, id).await?;
    }
    tracing::info!("account '{name}' enabled={on} by {}", a.0.username);
    let msg = if on {
        format!("{name} can sign in again.")
    } else {
        format!("Suspended {name}; they were signed out everywhere.")
    };
    Ok(flash(&st, &back, &msg))
}

/// Signs a user out of the admin panel, the web player and every app (devices stay registered).
pub(crate) async fn signout(
    State(st): State<AppState>,
    a: Admin,
    Path(id): Path<Id>,
) -> PageResult {
    let name = username(&st, id).await?;
    end_all_logins(&st, id).await?;
    tracing::info!("all logins of '{name}' ended by {}", a.0.username);
    if id == a.0.id {
        return Ok(axum::response::Redirect::to("/admin/login").into_response());
    }
    Ok(flash(
        &st,
        &format!("/admin/users/{id}?tab=access"),
        &format!("Signed {name} out of all apps and browsers."),
    ))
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
    st.auth_changed();
    tracing::info!("user '{name}' deleted by {}", a.0.username);
    Ok(flash(&st, "/admin/users", &format!("Deleted {name}.")))
}

// ---------- user detail: devices + stats ----------

pub(crate) struct DeviceRow {
    pub id: String,
    pub name: String,
    pub platform: String,
    pub created: String,
    pub created_day: String,
    pub last_seen: String,
    pub seen_ago: String,
    pub last_checkin: String,
    pub checkin_ago: String,
    pub revoked: bool,
    pub expired: bool,
}

impl DeviceRow {
    /// Icon name for the platform.
    pub fn icon(&self) -> &'static str {
        let p = self.platform.to_lowercase();
        if p.contains("web") || p.contains("browser") {
            "globe"
        } else if p.contains("desktop")
            || p.contains("windows")
            || p.contains("mac")
            || p.contains("linux")
        {
            "monitor"
        } else {
            "device"
        }
    }
}

pub(crate) struct Count {
    pub name: String,
    pub plays: i64,
    /// Share of the top entry (0-100), for the bar.
    pub pct: i64,
}

/// One day of the 30-day activity chart (SVG coordinates precomputed: no inline styles).
pub(crate) struct DayBar {
    pub day: String,
    pub plays: i64,
    pub x: i64,
    pub y: i64,
    pub h: i64,
}

/// Plays per day for the last 30 days (oldest first) and the busiest day's count.
async fn activity(st: &AppState, id: Id) -> sqlx::Result<(Vec<DayBar>, i64)> {
    let today = crate::db::now().div_euclid(86400);
    let first = today - 29;
    let rows: Vec<(i64, i64)> = sqlx::query_as(
        "SELECT played_at / 86400 AS d, COUNT(*) FROM plays WHERE user_id = ? AND played_at >= ? \
         GROUP BY d",
    )
    .bind(id)
    .bind(first * 86400)
    .fetch_all(&st.db)
    .await?;
    let max = rows.iter().map(|r| r.1).max().unwrap_or(0);
    // viewBox 0 0 300 100: 30 bars 8 wide with a 2 gap; empty days keep a 2px stub.
    let bars = (0..30)
        .map(|i| {
            let d = first + i;
            let plays = rows.iter().find(|r| r.0 == d).map_or(0, |r| r.1);
            let h = if max > 0 && plays > 0 {
                (plays * 96 / max).max(4)
            } else {
                2
            };
            DayBar {
                day: day_of(d * 86400),
                plays,
                x: i * 10 + 1,
                y: 100 - h,
                h,
            }
        })
        .collect();
    Ok((bars, max))
}

pub(crate) struct UserPlaylist {
    pub name: String,
    pub tracks: i64,
    pub kind: &'static str,
}

/// Admin/player cookie sessions and app logins that are currently valid.
pub(crate) struct Logins {
    pub admin: i64,
    pub player: i64,
    pub apps: i64,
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
        let max = v.first().map_or(1, |t| t.1.max(1));
        v.into_iter()
            .map(|(name, plays)| Count {
                name,
                plays,
                pct: plays * 100 / max,
            })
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
    initial: String,
    hue: u32,
    admin: bool,
    downloads: bool,
    disabled: bool,
    me: bool,
    created: String,
    last_active: String,
    last_active_full: String,
    devices: Vec<DeviceRow>,
    active_devices: usize,
    stats: UserStats,
    listened: String,
    skip_rate: i64,
    days: Vec<DayBar>,
    busiest: i64,
    playlists: Vec<UserPlaylist>,
    playlist_count: i64,
    logins: Logins,
    checkin_days: i64,
    has_subsonic: bool,
    new_subsonic: Option<String>,
    tab: &'static str,
}

pub(crate) async fn detail(
    State(st): State<AppState>,
    a: Admin,
    headers: HeaderMap,
    Path(id): Path<Id>,
    Query(f): Query<FlashQ>,
    Query(t): Query<TabQ>,
) -> PageResult {
    let tab = match t.tab.as_str() {
        "devices" => "devices",
        "access" => "access",
        _ => "overview",
    };
    let fresh = take_secret(&headers, id);
    let tab = if fresh.is_some() { "access" } else { tab };
    detail_page(&st, &a, id, Ctx::new(&st, &a, "users", &f), fresh, tab).await
}

/// Freshly generated Subsonic app passwords waiting to be shown once, keyed by the admin
/// session (token hash) and the user: (password, when). Server-side only, so the secret never
/// lands in a URL, and taken on the first page load after the redirect, so reloading neither
/// shows it again nor generates a new one.
static SECRETS: std::sync::Mutex<Vec<(String, Id, String, std::time::Instant)>> =
    std::sync::Mutex::new(Vec::new());
/// How long a generated password waits for the redirected page load.
const SECRET_TTL: std::time::Duration = std::time::Duration::from_secs(120);

fn secret_key(headers: &HeaderMap) -> Option<String> {
    auth::session_token(headers).map(|t| auth::sha256_hex(&t))
}

pub(crate) fn stash_secret(headers: &HeaderMap, id: Id, pw: String) {
    let Some(key) = secret_key(headers) else {
        return;
    };
    let mut v = SECRETS.lock().unwrap_or_else(|e| e.into_inner());
    v.retain(|e| e.3.elapsed() < SECRET_TTL && !(e.0 == key && e.1 == id));
    v.push((key, id, pw, std::time::Instant::now()));
}

pub(crate) fn take_secret(headers: &HeaderMap, id: Id) -> Option<String> {
    let key = secret_key(headers)?;
    let mut v = SECRETS.lock().unwrap_or_else(|e| e.into_inner());
    v.retain(|e| e.3.elapsed() < SECRET_TTL);
    let i = v.iter().position(|e| e.0 == key && e.1 == id)?;
    Some(v.swap_remove(i).2)
}

/// User page; `new_subsonic` is a freshly generated app password, shown once (never in a URL).
async fn detail_page(
    st: &AppState,
    a: &Admin,
    id: Id,
    c: Ctx,
    new_subsonic: Option<String>,
    tab: &'static str,
) -> PageResult {
    let st = st.clone();
    let now = crate::db::now();
    let (username, role, downloads, has_subsonic, disabled, created): (
        String,
        String,
        bool,
        bool,
        bool,
        i64,
    ) = sqlx::query_as(
        "SELECT username, role, downloads_enabled, subsonic_password IS NOT NULL, disabled, created_at \
         FROM users WHERE id = ?",
    )
    .bind(id)
    .fetch_optional(&st.db)
    .await
    .or_fail()?
    .ok_or_else(|| StatusCode::NOT_FOUND.into_response())?;
    let (admin_s, player_s, apps, last): (i64, i64, i64, i64) = sqlx::query_as(
        "SELECT \
         (SELECT COUNT(*) FROM sessions WHERE user_id = ?1 AND kind = 'admin' AND expires_at > ?2), \
         (SELECT COUNT(*) FROM sessions WHERE user_id = ?1 AND kind = 'player' AND expires_at > ?2), \
         (SELECT COUNT(*) FROM refresh_tokens WHERE user_id = ?1 AND expires_at > ?2), \
         MAX(COALESCE((SELECT MAX(last_seen) FROM devices WHERE user_id = ?1), 0), \
             COALESCE((SELECT MAX(played_at) FROM plays WHERE user_id = ?1), 0), \
             COALESCE((SELECT MAX(created_at) FROM sessions WHERE user_id = ?1), 0))",
    )
    .bind(id)
    .bind(now)
    .fetch_one(&st.db)
    .await
    .or_fail()?;
    let last = (last > 0).then_some(last);
    let pl: Vec<(String, i64, bool, bool, bool)> = sqlx::query_as(
        "SELECT p.name, (SELECT COUNT(*) FROM playlist_tracks pt WHERE pt.playlist_id = p.id), \
         p.smart_rules IS NOT NULL, p.collaborative, p.public FROM playlists p WHERE p.owner_id = ? \
         ORDER BY p.updated_at DESC",
    )
    .bind(id)
    .fetch_all(&st.db)
    .await
    .or_fail()?;
    let playlist_count = pl.len() as i64;
    let playlists = pl
        .into_iter()
        .take(6)
        .map(|(name, tracks, smart, collab, public)| UserPlaylist {
            name,
            tracks,
            kind: playlist_kind(smart, collab, public),
        })
        .collect();
    let (days, busiest) = activity(&st, id).await.or_fail()?;
    let checkin: i64 = crate::db::setting(&st.db, "download_checkin_days")
        .await
        .and_then(|v| v.parse().ok())
        .unwrap_or(30);
    let cutoff = now - checkin * 86400;
    let rows: Vec<DeviceTuple> = sqlx::query_as(
        "SELECT id, name, platform, created_at, last_seen, last_checkin, revoked FROM devices \
         WHERE user_id = ? ORDER BY revoked, COALESCE(last_seen, created_at) DESC",
    )
    .bind(id)
    .fetch_all(&st.db)
    .await
    .or_fail()?;
    let devices: Vec<DeviceRow> = rows
        .into_iter()
        .map(
            |(did, name, platform, created, seen, checkin, revoked)| DeviceRow {
                id: did,
                name,
                platform,
                created: fmt_time(Some(created)),
                created_day: day_of(created),
                last_seen: fmt_time(seen),
                seen_ago: ago(seen, now),
                last_checkin: fmt_time(checkin),
                checkin_ago: ago(checkin, now),
                revoked,
                expired: checkin.is_none_or(|c| c < cutoff),
            },
        )
        .collect();
    let stats = user_stats(&st, id, 8).await.or_fail()?;
    Ok(render(&UserPage {
        c,
        has_subsonic,
        new_subsonic,
        me: id == a.0.id,
        id,
        initial: initial(&username),
        hue: hue(&username),
        username,
        admin: role == "admin",
        downloads,
        disabled,
        created: day_of(created),
        last_active: ago(last, now),
        last_active_full: fmt_time(last),
        active_devices: devices.iter().filter(|d| !d.revoked).count(),
        devices,
        listened: fmt_minutes(stats.minutes),
        skip_rate: if stats.plays > 0 {
            stats.skips * 100 / stats.plays
        } else {
            0
        },
        stats,
        days,
        busiest,
        playlists,
        playlist_count,
        logins: Logins {
            admin: admin_s,
            player: player_s,
            apps,
        },
        checkin_days: checkin,
        tab,
    }))
}

fn playlist_kind(smart: bool, collab: bool, public: bool) -> &'static str {
    if smart {
        "smart"
    } else if collab {
        "collaborative"
    } else if public {
        "public"
    } else {
        "private"
    }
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
    headers: HeaderMap,
    Path(id): Path<Id>,
    Form(f): Form<SubsonicForm>,
) -> PageResult {
    let name = username(&st, id).await?;
    let (pw, msg) = subsonic_apply(&st, &a.0.username, id, &name, &f.action, &f.password).await?;
    if let Some(pw) = pw {
        // Shown once by the page the redirect lands on (never in a URL); a reload of that page
        // neither shows it again nor generates another one.
        stash_secret(&headers, id, pw);
    }
    Ok(flash(&st, &format!("/admin/users/{id}?tab=access"), msg))
}

/// Applies a Subsonic app password `action` ("generate" / "set" / "clear") for user `id`.
/// Returns the generated password (to show once) and a flash message (`!` prefix = error);
/// Err for an unknown action.
pub(crate) async fn subsonic_apply(
    st: &AppState,
    by: &str,
    id: Id,
    name: &str,
    action: &str,
    password: &str,
) -> Result<(Option<String>, &'static str), Response> {
    let (pw, msg) = match action {
        "generate" => (
            Some(auth::random_token(18)),
            "New Subsonic app password generated.",
        ),
        "set" => {
            let p = password.trim().to_string();
            if p.len() < 8 || p.len() > 128 {
                return Ok((None, "!Subsonic app password must be 8-128 characters."));
            }
            (Some(p), "Subsonic app password set.")
        }
        "clear" => (
            None,
            "Subsonic app password cleared; token logins are disabled for this user.",
        ),
        _ => return Err(StatusCode::BAD_REQUEST.into_response()),
    };
    let saved = crate::subsonic::auth::set_subsonic_password(st, id, pw.as_deref()).await;
    if saved.is_err() {
        return Ok((
            None,
            "!Could not save the Subsonic app password (it may be in use by another account).",
        ));
    }
    tracing::info!("subsonic app password of '{name}' {action} by {by}");
    Ok((pw.filter(|_| action == "generate"), msg))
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
    st.auth_changed();
    tracing::info!("device '{name}' of user {uid} revoked by {}", a.0.username);
    Ok(flash(
        &st,
        &format!("/admin/users/{uid}?tab=devices"),
        &format!("Revoked {name}; its downloads lock at the next check-in."),
    ))
}

// (The listening stats page is in `overview.rs`.)

// ---------- playlists ----------

pub(crate) struct PlaylistRow {
    pub id: Id,
    pub name: String,
    pub description: String,
    pub owner_id: Id,
    pub owner: String,
    pub owner_initial: String,
    pub owner_hue: u32,
    pub tracks: i64,
    pub duration: String,
    pub duration_ms: i64,
    pub kind: &'static str,
    pub updated: String,
    pub updated_ago: String,
    pub updated_ts: i64,
}

#[derive(Template)]
#[template(path = "admin/playlists.html")]
struct PlaylistsPage {
    c: Ctx,
    rows: Vec<PlaylistRow>,
    total_tracks: i64,
    total_time: String,
    smart: usize,
    shared: usize,
    owners: usize,
    q: String,
}

pub(crate) async fn playlists(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
    Query(s): Query<SearchQ>,
) -> PageResult {
    let rows: Vec<PlaylistTuple> = sqlx::query_as(
        "SELECT p.id, p.name, p.description, u.id, u.username, \
         (SELECT COUNT(*) FROM playlist_tracks pt WHERE pt.playlist_id = p.id), \
         (SELECT COALESCE(SUM(t.duration_ms), 0) FROM playlist_tracks pt JOIN tracks t ON t.id = pt.track_id \
          WHERE pt.playlist_id = p.id), \
         p.smart_rules IS NOT NULL, p.collaborative, p.public, p.updated_at \
         FROM playlists p JOIN users u ON u.id = p.owner_id ORDER BY p.updated_at DESC, p.name",
    )
    .fetch_all(&st.db)
    .await
    .or_fail()?;
    let now = crate::db::now();
    let rows: Vec<PlaylistRow> = rows
        .into_iter()
        .map(
            |(
                id,
                name,
                description,
                owner_id,
                owner,
                tracks,
                ms,
                smart,
                collab,
                public,
                updated,
            )| {
                PlaylistRow {
                    id,
                    name,
                    description: description.unwrap_or_default(),
                    owner_id,
                    owner_initial: initial(&owner),
                    owner_hue: hue(&owner),
                    owner,
                    tracks,
                    duration: fmt_minutes(ms / 60_000),
                    duration_ms: ms,
                    kind: playlist_kind(smart, collab, public),
                    updated: fmt_time(Some(updated)),
                    updated_ago: ago(Some(updated), now),
                    updated_ts: updated,
                }
            },
        )
        .collect();
    let mut owners: Vec<Id> = rows.iter().map(|r| r.owner_id).collect();
    owners.sort_unstable();
    owners.dedup();
    Ok(render(&PlaylistsPage {
        c: Ctx::new(&st, &a, "playlists", &f),
        total_tracks: rows.iter().map(|r| r.tracks).sum(),
        total_time: fmt_minutes(rows.iter().map(|r| r.duration_ms).sum::<i64>() / 60_000),
        smart: rows.iter().filter(|r| r.kind == "smart").count(),
        shared: rows
            .iter()
            .filter(|r| r.kind == "public" || r.kind == "collaborative")
            .count(),
        owners: owners.len(),
        rows,
        q: s.q,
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
    pub url: String,
    pub owner_id: Id,
    pub owner: String,
    pub owner_initial: String,
    pub owner_hue: u32,
    pub kind: String,
    pub target: String,
    /// Admin page of the shared item, when there is one.
    pub target_href: String,
    pub created: String,
    pub created_ago: String,
    pub created_ts: i64,
    pub expires: String,
    pub expires_rel: String,
    pub expires_ts: i64,
    pub expired: bool,
    pub never: bool,
    /// Expires within three days.
    pub soon: bool,
    pub views: i64,
}

impl ShareRow {
    pub fn state(&self) -> &'static str {
        if self.expired {
            "expired"
        } else {
            "active"
        }
    }
    pub fn icon(&self) -> &'static str {
        match self.kind.as_str() {
            "track" => "note",
            "album" => "album",
            _ => "playlists",
        }
    }
}

#[derive(Template)]
#[template(path = "admin/shares.html")]
struct SharesPage {
    c: Ctx,
    rows: Vec<ShareRow>,
    active: usize,
    expired: usize,
    views: i64,
    q: String,
}

pub(crate) async fn shares(
    State(st): State<AppState>,
    a: Admin,
    Query(f): Query<FlashQ>,
    Query(s): Query<SearchQ>,
) -> PageResult {
    let links = crate::social::list_all_shares(&st)
        .await
        .map_err(|e| super::fail(format!("{e:?}")))?;
    let now = crate::db::now();
    let rows: Vec<ShareRow> = links
        .into_iter()
        .map(|l| {
            let kind = l.kind.as_str().to_string();
            let gone = l.title.is_empty();
            ShareRow {
                short: l.token.chars().take(8).collect::<String>() + "…",
                url: l.url,
                token: l.token,
                owner_id: l.owner_id,
                owner_initial: initial(&l.owner),
                owner_hue: hue(&l.owner),
                owner: l.owner,
                target_href: match kind.as_str() {
                    "track" if !gone => format!("/admin/library/track/{}", l.target_id),
                    "album" if !gone => format!("/admin/library/album/{}", l.target_id),
                    _ => String::new(),
                },
                kind,
                target: if gone { "(deleted)".into() } else { l.title },
                created: fmt_time(Some(l.created_at)),
                created_ago: ago(Some(l.created_at), now),
                created_ts: l.created_at,
                expires: l
                    .expires_at
                    .map(|e| fmt_time(Some(e)))
                    .unwrap_or_else(|| "never".into()),
                expires_rel: l
                    .expires_at
                    .map(|e| {
                        if e < now {
                            format!("expired {}", ago(Some(e), now))
                        } else {
                            format!("expires {}", until(Some(e), now))
                        }
                    })
                    .unwrap_or_else(|| "never expires".into()),
                expires_ts: l.expires_at.unwrap_or(i64::MAX),
                expired: l.expires_at.is_some_and(|e| e < now),
                never: l.expires_at.is_none(),
                soon: l
                    .expires_at
                    .is_some_and(|e| e >= now && e - now < 3 * 86400),
                views: l.views,
            }
        })
        .collect();
    Ok(render(&SharesPage {
        c: Ctx::new(&st, &a, "shares", &f),
        active: rows.iter().filter(|r| !r.expired).count(),
        expired: rows.iter().filter(|r| r.expired).count(),
        views: rows.iter().map(|r| r.views).sum(),
        rows,
        q: s.q,
    }))
}

pub(crate) async fn revoke_share(
    State(st): State<AppState>,
    a: Admin,
    Path(token): Path<String>,
) -> PageResult {
    let found = crate::social::revoke_share(&st, &token)
        .await
        .map_err(|e| super::fail(format!("{e:?}")))?;
    if !found {
        return Err(StatusCode::NOT_FOUND.into_response());
    }
    tracing::info!("share link revoked by {}", a.0.username);
    Ok(flash(&st, "/admin/shares", "Share link revoked."))
}

/// Deletes every share link that has expired (they no longer open anyway).
pub(crate) async fn revoke_expired_shares(State(st): State<AppState>, a: Admin) -> PageResult {
    let n = sqlx::query("DELETE FROM share_links WHERE expires_at IS NOT NULL AND expires_at < ?")
        .bind(crate::db::now())
        .execute(&st.db)
        .await
        .or_fail()?
        .rows_affected();
    tracing::info!("{n} expired share links removed by {}", a.0.username);
    let msg = match n {
        0 => "No expired share links to remove.".to_string(),
        1 => "Removed 1 expired share link.".to_string(),
        n => format!("Removed {n} expired share links."),
    };
    Ok(flash(&st, "/admin/shares", &msg))
}
