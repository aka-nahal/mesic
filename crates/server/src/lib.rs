//! Mesic server library: scans a music library, streams audio and serves the APIs, the admin
//! panel and the browser web player.
pub mod admin;
pub mod api;
pub mod auth;
pub mod config;
pub mod db;
pub mod error;
pub mod integrations;
pub mod lyrics;
pub mod metadata;
pub mod recommend;
pub mod scanner;
pub mod social;
pub mod spectrum;
#[cfg(test)]
mod spectrum_tests;
pub mod state;
pub mod stream;
pub mod subsonic;
#[cfg(test)]
mod tests;
pub mod transcode;
pub mod update;
pub mod web;
#[cfg(test)]
mod web_tests;
pub mod ws;

use axum::Router;
use state::AppState;

/// The full HTTP app (all module routers merged).
pub fn app(state: AppState) -> Router {
    Router::new()
        .merge(api::router())
        .merge(stream::router())
        .merge(subsonic::router())
        .merge(admin::router())
        .merge(ws::router())
        .merge(social::router())
        // Last: the web player and its fallback for unmatched paths.
        .merge(web::router())
        .with_state(state)
}
