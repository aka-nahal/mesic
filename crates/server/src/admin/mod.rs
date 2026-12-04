//! Admin panel under /admin (filled in by the admin module). Use `auth::AdminSession` for pages.
use crate::state::AppState;
use axum::Router;

pub fn router() -> Router<AppState> {
    Router::new()
}
