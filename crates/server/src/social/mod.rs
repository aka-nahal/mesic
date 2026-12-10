//! Library extras and social features: playlist folders, ratings, smart playlists, playlist covers,
//! share links (public web player), lyrics search, listening history, scrobbling, Wrapped,
//! friends (a request by username, then an acceptance) and opt-in friend activity.
//!
//! JSON endpoints are documented ones merged into the `/api/v1` OpenAPI router via [`api_routes`];
//! [`router`] holds the public share pages and the playlist cover routes.
pub mod cover;
pub mod friends;
pub mod library;
pub mod scrobble;
pub mod share;
pub mod smart;
pub mod stats;
#[cfg(test)]
mod tests;

pub use scrobble::{on_play, Runtime};
pub use share::{list_all_shares, revoke_share};

use crate::state::AppState;
use axum::extract::DefaultBodyLimit;
use axum::routing::get;
use axum::Router;
use utoipa_axum::{router::OpenApiRouter, routes};

/// Documented JSON endpoints (merged into the `/api/v1` OpenAPI router by `api::router`).
pub fn api_routes() -> OpenApiRouter<AppState> {
    OpenApiRouter::new()
        .routes(routes!(library::list_folders, library::create_folder))
        .routes(routes!(library::update_folder, library::delete_folder))
        .routes(routes!(library::set_playlist_folder))
        .routes(routes!(library::get_rating, library::set_rating))
        .routes(routes!(library::search_lyrics))
        .routes(routes!(share::create_share, share::my_shares))
        .routes(routes!(share::delete_share))
        .routes(routes!(stats::history))
        .routes(routes!(stats::wrapped))
        .routes(routes!(stats::get_privacy, stats::put_privacy))
        .routes(routes!(stats::friend_activity))
        .routes(routes!(friends::overview))
        .routes(routes!(friends::send_request))
        .routes(routes!(friends::accept))
        .routes(routes!(friends::decline))
        .routes(routes!(friends::cancel))
        .routes(routes!(friends::unfriend))
        .routes(routes!(scrobble::get_scrobble, scrobble::put_scrobble))
        .routes(routes!(scrobble::lastfm_auth_url))
        .routes(routes!(scrobble::lastfm_callback))
}

/// Public share pages (`/s/...`, no auth) and playlist cover image routes.
pub fn router() -> Router<AppState> {
    Router::new()
        .route("/s/{token}", get(share::share_page))
        .route("/s/{token}/cover", get(share::share_cover))
        .route("/s/{token}/stream/{track_id}", get(share::share_stream))
        .route(
            "/api/v1/playlists/{id}/cover",
            get(cover::get_cover)
                .post(cover::upload_cover)
                .delete(cover::delete_cover)
                .layer(DefaultBodyLimit::max(cover::MAX_UPLOAD + 64 * 1024)),
        )
}

/// Starts background work (the scrobble queue worker).
pub fn spawn(state: &AppState) {
    scrobble::spawn(state);
}
