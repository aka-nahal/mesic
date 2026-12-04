//! OpenSubsonic-compatible `/rest` API (filled in by the subsonic module).
use crate::state::AppState;
use axum::Router;

pub fn router() -> Router<AppState> {
    Router::new()
}
