//! Friends: requests by username, accept / decline / cancel, unfriend. Two users are friends
//! (and see each other's activity) only after one asked and the other accepted. Changes are
//! pushed to both users' connected devices as `ServerMsg::FriendUpdate`.
use crate::auth::{self, AuthUser};
use crate::db::now;
use crate::error::{AppError, AppResult};
use crate::state::AppState;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::Json;
use mesic_core::*;
use serde::{Deserialize, Serialize};
use utoipa::ToSchema;

/// Most requests one user may have waiting for an answer.
pub const MAX_PENDING_OUT: i64 = 50;
/// New requests per user per minute.
const REQUESTS_PER_MINUTE: u32 = 10;
/// After a decline, the same request can be sent again only after this long (seconds).
pub const DECLINE_COOLDOWN: i64 = 7 * 24 * 3600;

/// Another user as seen in the friends lists.
#[derive(Debug, Serialize, Deserialize, ToSchema, PartialEq)]
pub struct FriendEntry {
    pub user_id: Id,
    pub username: String,
    /// Unix seconds: when the request was sent (requests) or accepted (friends).
    pub since: i64,
}

/// `GET /api/v1/friends`: friends and the requests waiting on either side.
#[derive(Debug, Serialize, Deserialize, ToSchema)]
pub struct FriendsOverview {
    pub friends: Vec<FriendEntry>,
    /// Requests to the caller, newest first.
    pub incoming: Vec<FriendEntry>,
    /// Requests from the caller, newest first.
    pub outgoing: Vec<FriendEntry>,
}

#[derive(Deserialize, ToSchema)]
pub struct FriendRequestBody {
    pub username: String,
}

/// Result of sending a request: `pending`, or `accepted` when they had already asked you.
#[derive(Debug, Serialize, Deserialize, ToSchema)]
pub struct FriendRequestResult {
    pub status: String,
    pub user: FriendEntry,
}

fn push(st: &AppState, to: Id, event: &str, about: Id, username: &str) {
    st.hub.send_to_user(
        to,
        &ServerMsg::FriendUpdate {
            event: event.into(),
            user_id: about,
            username: username.into(),
        },
    );
}

async fn username_of(st: &AppState, id: Id) -> AppResult<String> {
    sqlx::query_scalar("SELECT username FROM users WHERE id = ?")
        .bind(id)
        .fetch_optional(&st.db)
        .await?
        .ok_or(AppError::NotFound)
}

async fn list(st: &AppState, sql: &str, uid: Id) -> AppResult<Vec<FriendEntry>> {
    let rows: Vec<(Id, String, i64)> = sqlx::query_as(sql).bind(uid).fetch_all(&st.db).await?;
    Ok(rows
        .into_iter()
        .map(|(user_id, username, since)| FriendEntry {
            user_id,
            username,
            since,
        })
        .collect())
}

#[utoipa::path(get, path = "/api/v1/friends", tag = "social", responses((status = 200, body = FriendsOverview)))]
pub async fn overview(State(st): State<AppState>, u: AuthUser) -> AppResult<Json<FriendsOverview>> {
    let friends = list(
        &st,
        "SELECT u.id, u.username, f.updated_at FROM friendships f JOIN users u \
         ON u.id = CASE WHEN f.requester_id = ?1 THEN f.addressee_id ELSE f.requester_id END \
         WHERE f.status = 'accepted' AND (f.requester_id = ?1 OR f.addressee_id = ?1) \
         ORDER BY u.username COLLATE NOCASE",
        u.id,
    )
    .await?;
    let incoming = list(
        &st,
        "SELECT u.id, u.username, f.created_at FROM friendships f JOIN users u ON u.id = f.requester_id \
         WHERE f.addressee_id = ?1 AND f.status = 'pending' ORDER BY f.created_at DESC, u.id DESC",
        u.id,
    )
    .await?;
    let outgoing = list(
        &st,
        "SELECT u.id, u.username, f.created_at FROM friendships f JOIN users u ON u.id = f.addressee_id \
         WHERE f.requester_id = ?1 AND f.status = 'pending' ORDER BY f.created_at DESC, u.id DESC",
        u.id,
    )
    .await?;
    Ok(Json(FriendsOverview {
        friends,
        incoming,
        outgoing,
    }))
}

/// Asks `username` to be friends. An unknown name gets the same answer as adding an unknown
/// playlist collaborator (400 "unknown user"), so nothing new is revealed about who exists.
/// When they had already asked the caller, this accepts their request instead.
#[utoipa::path(post, path = "/api/v1/friends/requests", tag = "social", request_body = FriendRequestBody,
    responses((status = 200, body = FriendRequestResult), (status = 400), (status = 429)))]
pub async fn send_request(
    State(st): State<AppState>,
    u: AuthUser,
    Json(req): Json<FriendRequestBody>,
) -> AppResult<Json<FriendRequestResult>> {
    let name = req.username.trim();
    if name.is_empty() {
        return Err(AppError::BadRequest("username is required".into()));
    }
    if !auth::rate_ok(
        &st,
        &format!("friend-request:{}", u.id),
        REQUESTS_PER_MINUTE,
    ) {
        return Err(AppError::TooManyRequests);
    }
    let (to, username): (Id, String) =
        sqlx::query_as("SELECT id, username FROM users WHERE username = ?")
            .bind(name)
            .fetch_optional(&st.db)
            .await?
            .ok_or_else(|| AppError::BadRequest("unknown user".into()))?;
    if to == u.id {
        return Err(AppError::BadRequest("You can't add yourself".into()));
    }
    let t = now();
    let existing: Option<(Id, String, i64)> = sqlx::query_as(
        "SELECT requester_id, status, updated_at FROM friendships \
         WHERE (requester_id = ?1 AND addressee_id = ?2) OR (requester_id = ?2 AND addressee_id = ?1)",
    )
    .bind(u.id)
    .bind(to)
    .fetch_optional(&st.db)
    .await?;
    let entry = |since| FriendEntry {
        user_id: to,
        username: username.clone(),
        since,
    };
    match existing {
        Some((_, status, at)) if status == "accepted" => {
            return Ok(Json(FriendRequestResult {
                status: "accepted".into(),
                user: entry(at),
            }))
        }
        // Asked again while waiting: nothing changes.
        Some((from, status, at)) if status == "pending" && from == u.id => {
            return Ok(Json(FriendRequestResult {
                status: "pending".into(),
                user: entry(at),
            }))
        }
        // They asked first: asking back accepts.
        Some((from, status, _)) if status == "pending" => {
            accept_row(&st, from, u.id, t).await?;
            push(&st, to, "accepted", u.id, &u.username);
            push(&st, u.id, "changed", to, &username);
            return Ok(Json(FriendRequestResult {
                status: "accepted".into(),
                user: entry(t),
            }));
        }
        Some((from, _, at)) if from == u.id && t - at < DECLINE_COOLDOWN => {
            return Err(AppError::BadRequest(
                "You can't send this person another request yet".into(),
            ));
        }
        _ => {}
    }
    let waiting: i64 = sqlx::query_scalar(
        "SELECT COUNT(*) FROM friendships WHERE requester_id = ? AND status = 'pending'",
    )
    .bind(u.id)
    .fetch_one(&st.db)
    .await?;
    if waiting >= MAX_PENDING_OUT {
        return Err(AppError::BadRequest(format!(
            "You have {MAX_PENDING_OUT} requests waiting. Cancel some before sending more"
        )));
    }
    // A declined row in either direction is replaced by the new request.
    let mut tx = st.db.begin().await?;
    sqlx::query(
        "DELETE FROM friendships WHERE (requester_id = ?1 AND addressee_id = ?2) OR (requester_id = ?2 AND addressee_id = ?1)",
    )
    .bind(u.id)
    .bind(to)
    .execute(&mut *tx)
    .await?;
    sqlx::query(
        "INSERT INTO friendships(requester_id, addressee_id, status, created_at, updated_at) VALUES (?, ?, 'pending', ?, ?)",
    )
    .bind(u.id)
    .bind(to)
    .bind(t)
    .bind(t)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    push(&st, to, "request", u.id, &u.username);
    push(&st, u.id, "changed", to, &username);
    Ok(Json(FriendRequestResult {
        status: "pending".into(),
        user: entry(t),
    }))
}

async fn accept_row(st: &AppState, from: Id, to: Id, t: i64) -> AppResult<bool> {
    let r = sqlx::query(
        "UPDATE friendships SET status = 'accepted', updated_at = ? \
         WHERE requester_id = ? AND addressee_id = ? AND status = 'pending'",
    )
    .bind(t)
    .bind(from)
    .bind(to)
    .execute(&st.db)
    .await?;
    Ok(r.rows_affected() > 0)
}

/// Accepts the request `user_id` sent the caller.
#[utoipa::path(post, path = "/api/v1/friends/requests/{user_id}/accept", tag = "social",
    params(("user_id" = i64, Path)), responses((status = 204), (status = 404)))]
pub async fn accept(
    State(st): State<AppState>,
    u: AuthUser,
    Path(from): Path<Id>,
) -> AppResult<StatusCode> {
    if !accept_row(&st, from, u.id, now()).await? {
        return Err(AppError::NotFound);
    }
    let name = username_of(&st, from).await?;
    push(&st, from, "accepted", u.id, &u.username);
    push(&st, u.id, "changed", from, &name);
    Ok(StatusCode::NO_CONTENT)
}

/// Declines the request `user_id` sent the caller. The sender's request just goes away (no
/// notice); they can't send it again for a while.
#[utoipa::path(post, path = "/api/v1/friends/requests/{user_id}/decline", tag = "social",
    params(("user_id" = i64, Path)), responses((status = 204), (status = 404)))]
pub async fn decline(
    State(st): State<AppState>,
    u: AuthUser,
    Path(from): Path<Id>,
) -> AppResult<StatusCode> {
    let r = sqlx::query(
        "UPDATE friendships SET status = 'declined', updated_at = ? \
         WHERE requester_id = ? AND addressee_id = ? AND status = 'pending'",
    )
    .bind(now())
    .bind(from)
    .bind(u.id)
    .execute(&st.db)
    .await?;
    if r.rows_affected() == 0 {
        return Err(AppError::NotFound);
    }
    let name = username_of(&st, from).await?;
    push(&st, from, "changed", u.id, &u.username);
    push(&st, u.id, "changed", from, &name);
    Ok(StatusCode::NO_CONTENT)
}

/// Takes back the caller's request to `user_id`.
#[utoipa::path(delete, path = "/api/v1/friends/requests/{user_id}", tag = "social",
    params(("user_id" = i64, Path)), responses((status = 204), (status = 404)))]
pub async fn cancel(
    State(st): State<AppState>,
    u: AuthUser,
    Path(to): Path<Id>,
) -> AppResult<StatusCode> {
    let r = sqlx::query(
        "DELETE FROM friendships WHERE requester_id = ? AND addressee_id = ? AND status = 'pending'",
    )
    .bind(u.id)
    .bind(to)
    .execute(&st.db)
    .await?;
    if r.rows_affected() == 0 {
        return Err(AppError::NotFound);
    }
    let name = username_of(&st, to).await?;
    push(&st, to, "changed", u.id, &u.username);
    push(&st, u.id, "changed", to, &name);
    Ok(StatusCode::NO_CONTENT)
}

/// Ends the friendship with `user_id` (either side may).
#[utoipa::path(delete, path = "/api/v1/friends/{user_id}", tag = "social",
    params(("user_id" = i64, Path)), responses((status = 204), (status = 404)))]
pub async fn unfriend(
    State(st): State<AppState>,
    u: AuthUser,
    Path(other): Path<Id>,
) -> AppResult<StatusCode> {
    let r = sqlx::query(
        "DELETE FROM friendships WHERE status = 'accepted' AND \
         ((requester_id = ?1 AND addressee_id = ?2) OR (requester_id = ?2 AND addressee_id = ?1))",
    )
    .bind(u.id)
    .bind(other)
    .execute(&st.db)
    .await?;
    if r.rows_affected() == 0 {
        return Err(AppError::NotFound);
    }
    let name = username_of(&st, other).await?;
    push(&st, other, "changed", u.id, &u.username);
    push(&st, u.id, "changed", other, &name);
    Ok(StatusCode::NO_CONTENT)
}
