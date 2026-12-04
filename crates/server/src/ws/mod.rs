//! WebSocket `/api/v1/ws`: Connect and group play (filled in by the ws module).
use crate::state::AppState;
use axum::Router;

pub fn router() -> Router<AppState> {
    Router::new()
}
