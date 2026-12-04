//! `GET /join/{code}`: the public invite page behind a group session's share link. Shows the
//! session and opens the app through the `mesic://join/{code}` deep link.
use super::normalize_code;
use crate::auth::{self, ClientIp};
use crate::db::setting_bool;
use crate::social::share::{esc, message, page};
use crate::state::AppState;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::response::Response;
use mesic_core::GroupMode;

fn not_found() -> Response {
    message(
        StatusCode::NOT_FOUND,
        "Session not found",
        "This group session does not exist or has ended.",
    )
}

/// Percent-encodes a URL for use as a query value.
fn enc(s: &str) -> String {
    form_urlencoded::byte_serialize(s.as_bytes()).collect()
}

pub(super) async fn join_page(
    State(st): State<AppState>,
    ClientIp(ip): ClientIp,
    Path(code): Path<String>,
) -> Response {
    if !auth::rate_ok(&st, &format!("group-lookup:{ip}"), 60) {
        return message(
            StatusCode::TOO_MANY_REQUESTS,
            "Too many requests",
            "Please wait a minute and try again.",
        );
    }
    let code = normalize_code(&code);
    if code.len() != 6 || !code.bytes().all(|b| b.is_ascii_alphanumeric()) {
        return not_found();
    }
    st.hub.ensure_loaded().await;
    let Some(h) = st.hub.session(&code) else {
        return not_found();
    };
    let s = h.state.borrow().clone();
    let max = super::max_members(&st.db).await;
    let host = s
        .members
        .iter()
        .find(|m| m.is_host)
        .map(|m| m.name.clone())
        .unwrap_or_else(|| "Someone".into());
    let playing: Option<(String, String, Option<String>)> = match &s.now_playing {
        Some(item) => sqlx::query_as(
            "SELECT t.title, ar.name, COALESCE(t.cover_id, al.cover_id) FROM tracks t \
             JOIN artists ar ON ar.id = t.artist_id JOIN albums al ON al.id = t.album_id WHERE t.id = ?",
        )
        .bind(item.track_id)
        .fetch_optional(&st.db)
        .await
        .ok()
        .flatten(),
        None => None,
    };
    let guests = setting_bool(&st.db, "guest_join_enabled", false).await;
    let mut link = format!("mesic://join/{code}");
    if !st.config.public_url.is_empty() {
        link.push_str(&format!("?server={}", enc(&st.config.public_url)));
    }
    let (cover, now) = match &playing {
        Some((title, artist, cover)) => (
            cover
                .as_deref()
                .map(|c| {
                    format!(
                        r#"<img id="c" src="/api/v1/covers/{}?size=512" alt="">"#,
                        esc(c)
                    )
                })
                .unwrap_or_default(),
            format!(
                r#"<div class="sub">Now playing</div><div class="tt">{}</div><div class="ar">{}</div>"#,
                esc(title),
                esc(artist)
            ),
        ),
        None => (
            String::new(),
            r#"<div class="sub">Nothing playing right now</div>"#.to_string(),
        ),
    };
    let status = if s.locked {
        "The host has locked this session.".to_string()
    } else if s.members.len() >= max {
        "This session is full.".to_string()
    } else if guests {
        "Join with your account, or as a guest without one.".to_string()
    } else {
        "Join with your account on this server.".to_string()
    };
    let body = format!(
        r#"<main><header>{cover}<div><div class="sub">{mode} · code <b>{code}</b></div><h1>{host}'s session</h1>
<div class="sub">{members} of {max} people</div><a class="btn" href="{link}">Open in app</a></div></header>
<section class="now">{now}</section><p class="sub">{status}</p>
<p class="sub">Don't have the app? Get Mesic for Windows, macOS, Linux, Android or iOS, sign in to this server, then open this link again or enter the code <b>{code}</b>.</p>
<div class="brand">Shared from Mesic</div></main>"#,
        mode = match s.mode {
            GroupMode::Jam => "Jam",
            GroupMode::ListenTogether => "Listen together",
        },
        host = esc(&host),
        members = s.members.len(),
        link = esc(&link),
        status = esc(&status),
    );
    page(StatusCode::OK, &format!("Join {host}'s session"), &body)
}
