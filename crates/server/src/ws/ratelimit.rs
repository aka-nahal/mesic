//! Token bucket for per-connection and per-member message limits.
use std::time::Instant;

#[derive(Debug, Clone)]
pub(crate) struct Bucket {
    capacity: f64,
    per_sec: f64,
    tokens: f64,
    last: Instant,
}

impl Bucket {
    pub fn new(capacity: f64, per_sec: f64) -> Self {
        Bucket {
            capacity,
            per_sec,
            tokens: capacity,
            last: Instant::now(),
        }
    }

    /// Takes one token; false when empty.
    pub fn take(&mut self) -> bool {
        let now = Instant::now();
        let dt = now.duration_since(self.last).as_secs_f64();
        self.last = now;
        self.tokens = (self.tokens + dt * self.per_sec).min(self.capacity);
        if self.tokens >= 1.0 {
            self.tokens -= 1.0;
            true
        } else {
            false
        }
    }
}

/// Limits per group member: actions (incl. votes) 5/s, reactions 2/s, chat 1/s, small bursts.
#[derive(Debug, Clone)]
pub(crate) struct MemberBuckets {
    pub actions: Bucket,
    pub reactions: Bucket,
    pub chat: Bucket,
}

impl Default for MemberBuckets {
    fn default() -> Self {
        MemberBuckets {
            actions: Bucket::new(10.0, 5.0),
            reactions: Bucket::new(4.0, 2.0),
            chat: Bucket::new(3.0, 1.0),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn bucket_limits_bursts() {
        let mut b = Bucket::new(3.0, 1.0);
        assert!(b.take() && b.take() && b.take());
        assert!(!b.take());
        b.last -= std::time::Duration::from_millis(1100);
        assert!(b.take());
        assert!(!b.take());
    }
}
