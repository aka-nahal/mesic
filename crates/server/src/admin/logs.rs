//! In-memory ring buffer of the last log lines (shown on /admin/logs), fed by a tracing layer.
use std::collections::VecDeque;
use std::fmt::Write;
use std::sync::Mutex;
use tracing::field::{Field, Visit};
use tracing::{Event, Level, Subscriber};
use tracing_subscriber::layer::{Context, Layer};

const CAPACITY: usize = 500;

#[derive(Clone)]
pub struct LogLine {
    pub at: i64,
    pub level: Level,
    pub target: String,
    pub message: String,
}

/// Target for events that carry a secret (the generated first-start admin password): they go to
/// the console only and are masked in the ring buffer, so the logs page and download never show
/// them.
pub const CONSOLE_ONLY: &str = "mesic_server::console";

static BUFFER: Mutex<VecDeque<LogLine>> = Mutex::new(VecDeque::new());

/// Layer that copies every event into the ring buffer. Install it in `main` next to the fmt layer.
pub fn log_layer() -> RingLayer {
    RingLayer
}

pub struct RingLayer;

#[derive(Default)]
struct Msg(String);

impl Visit for Msg {
    fn record_str(&mut self, f: &Field, v: &str) {
        if f.name() == "message" {
            self.0.insert_str(0, v);
        } else {
            let _ = write!(self.0, " {}={v}", f.name());
        }
    }
    fn record_debug(&mut self, f: &Field, v: &dyn std::fmt::Debug) {
        if f.name() == "message" {
            self.0.insert_str(0, &format!("{v:?}"));
        } else {
            let _ = write!(self.0, " {}={v:?}", f.name());
        }
    }
}

impl<S: Subscriber> Layer<S> for RingLayer {
    fn on_event(&self, event: &Event<'_>, _ctx: Context<'_, S>) {
        let target = event.metadata().target();
        let message = if target == CONSOLE_ONLY {
            "(contains a secret: shown in the server console output only)".to_string()
        } else {
            let mut m = Msg::default();
            event.record(&mut m);
            m.0.chars().take(2000).collect()
        };
        push(LogLine {
            at: crate::db::now(),
            level: *event.metadata().level(),
            target: target.to_string(),
            message,
        });
    }
}

fn push(l: LogLine) {
    let mut b = BUFFER.lock().unwrap_or_else(|e| e.into_inner());
    if b.len() >= CAPACITY {
        b.pop_front();
    }
    b.push_back(l);
}

/// Newest first, optionally only `min` level and more severe.
pub fn recent(min: Option<Level>) -> Vec<LogLine> {
    let b = BUFFER.lock().unwrap_or_else(|e| e.into_inner());
    b.iter()
        .rev()
        .filter(|l| min.is_none_or(|m| l.level <= m))
        .cloned()
        .collect()
}
