//! Listen-together sync simulation (`scripts/sync-sim`): three clients with skewed, offset clocks,
//! network jitter, audio start-up latency and drifting audio clocks run the client-side policy
//! from `mesic_core::sync` against the real server (clock sped up) for ~70 s of simulated time.
//! Asserts max pairwise position error < 100 ms after convergence, and that a client that drops
//! for 20 s rejoins within ±150 ms of the right position.
use super::tests::{server, Client};
use super::Clock;
use mesic_core::sync::{
    correction, offset_from_samples, ClockSample, SyncAction, CORRECTION_INTERVAL_MS,
    RESYNC_INTERVAL_MS,
};
use mesic_core::*;
use std::sync::{Arc, Mutex};
use std::time::Duration;

/// Simulated ms per real ms.
const SPEED: f64 = 5.0;
const SIM_MS: i64 = 70_000;
const DROP_AT: i64 = 25_000;
const DROP_MS: i64 = 20_000;
/// Measurements start once clients had time to converge (and again after the rejoin).
const WARMUP_MS: i64 = 10_000;
const PROBES: usize = 8;

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    /// Uniform in [0, max).
    fn below(&mut self, max: u64) -> u64 {
        self.next() % max.max(1)
    }
}

/// A client's audio output, as a function of true (server) time.
#[derive(Debug, Clone, Default)]
struct Audio {
    playing: bool,
    anchor_true: i64,
    anchor_pos: f64,
    /// Playback rate asked for by the sync policy.
    rate: f64,
    /// Measured by the monitor (false while dropped or converging after a rejoin).
    measured: bool,
}

impl Audio {
    fn pos(&self, audio_err: f64, t: i64) -> f64 {
        if self.playing {
            self.anchor_pos + (t - self.anchor_true) as f64 * self.rate * (1.0 + audio_err)
        } else {
            self.anchor_pos
        }
    }
}

struct Spec {
    /// Client clock minus server clock.
    offset: i64,
    /// Client clock rate error (ppm).
    skew_ppm: f64,
    /// Audio clock rate error (fraction).
    audio_err: f64,
    seed: u64,
    drops: bool,
}

struct Sim {
    clock: Clock,
    base: i64,
    spec: Spec,
    rng: Rng,
    ws: Option<Client>,
    est_offset: i64,
    state: Option<GroupState>,
    /// (item, state, position − server_time) currently followed.
    timeline: Option<(String, PlayState, i64)>,
    audio: Arc<Mutex<Audio>>,
    /// Error right after rejoining (ms), recorded by the dropping client.
    rejoin_err: Arc<Mutex<Option<f64>>>,
    rejoined: bool,
}

impl Sim {
    fn now(&self) -> i64 {
        self.clock.now_ms()
    }
    fn ws(&mut self) -> &mut Client {
        self.ws.as_mut().expect("connected")
    }
    fn local(&self, t: i64) -> i64 {
        t + self.spec.offset + ((t - self.base) as f64 * self.spec.skew_ppm / 1e6) as i64
    }
    fn est_server(&self, t: i64) -> i64 {
        self.local(t) + self.est_offset
    }
    async fn sleep_sim(&self, ms: i64) {
        tokio::time::sleep(self.clock.real_duration(ms)).await;
    }

    /// One NTP-style probe with asymmetric artificial jitter (0-20 ms simulated each way).
    async fn probe(&mut self) -> ClockSample {
        let t0 = self.local(self.now());
        let up = self.rng.below(4) as i64;
        self.sleep_sim(up * SPEED as i64).await;
        self.ws().send(&ClientMsg::TimeSync { t0 }).await;
        let t1 = loop {
            match self
                .ws()
                .next(Duration::from_secs(2))
                .await
                .expect("time sync reply")
            {
                ServerMsg::TimeSync { t0: e, t1 } if e == t0 => break t1,
                m => self.handle(m),
            }
        };
        let down = self.rng.below(4) as i64;
        self.sleep_sim(down * SPEED as i64).await;
        let t2 = self.local(self.now());
        ClockSample { t0, t1, t2 }
    }

    async fn sync_clock(&mut self) {
        let mut samples = Vec::new();
        for _ in 0..PROBES {
            samples.push(self.probe().await);
        }
        self.est_offset = offset_from_samples(&samples).unwrap();
    }

    /// Follows server state: (re)starts audio when the timeline really changes.
    fn handle(&mut self, m: ServerMsg) {
        let ServerMsg::Group { state } = m else {
            return;
        };
        let tl = state.now_playing.as_ref().map(|i| {
            (
                i.item_id.clone(),
                state.state,
                state.position_ms - state.server_time_ms,
            )
        });
        let changed = match (&self.timeline, &tl) {
            (Some(a), Some(b)) => a.0 != b.0 || a.1 != b.1 || (a.2 - b.2).abs() > 2,
            (None, None) => false,
            _ => true,
        };
        if changed {
            let now = self.now();
            let mut a = self.audio.lock().unwrap();
            if let Some((_, st, c)) = &tl {
                // Load + seek to where the track should be by our estimate of server time,
                // plus 0-100 ms of unaccounted audio start-up latency.
                let latency = self.rng.below(100) as f64;
                a.playing = *st == PlayState::Playing;
                a.anchor_true = now;
                a.anchor_pos = (*c + self.est_server(now)) as f64 - latency;
                a.rate = 1.0;
                if self.rejoined {
                    let truth = (*c + now) as f64;
                    *self.rejoin_err.lock().unwrap() = Some(a.anchor_pos - truth);
                    self.rejoined = false;
                }
            } else {
                a.playing = false;
            }
        }
        self.timeline = tl;
        self.state = Some(state);
    }

    /// Drift correction (every 2 s): compare to the expected position, nudge rate or seek.
    fn correct(&mut self) {
        let Some((_, PlayState::Playing, c)) = self.timeline.clone() else {
            return;
        };
        let now = self.now();
        let expected = c + self.est_server(now);
        let mut a = self.audio.lock().unwrap();
        let local = a.pos(self.spec.audio_err, now);
        let (pos, rate) = match correction(local.round() as i64, expected) {
            SyncAction::None => (local, 1.0),
            SyncAction::Rate(r) => (local, r),
            SyncAction::Seek(p) => (p as f64 + self.rng.below(20) as f64 - 10.0, 1.0),
        };
        a.anchor_true = now;
        a.anchor_pos = pos;
        a.rate = rate;
    }

    async fn join(&mut self, code: &str) -> String {
        self.ws()
            .send(&ClientMsg::GroupJoin { code: code.into() })
            .await;
        loop {
            match self
                .ws()
                .next(Duration::from_secs(2))
                .await
                .expect("join reply")
            {
                ServerMsg::GroupJoined { member_id } => return member_id,
                ServerMsg::Error { code, message } => panic!("{code}: {message}"),
                m => self.handle(m),
            }
        }
    }

    async fn run(mut self, addr: std::net::SocketAddr, token: String, code: String) {
        self.sync_clock().await;
        let member = self.join(&code).await;
        let mut next_sync = self.now() + RESYNC_INTERVAL_MS;
        let mut next_fix = self.now() + CORRECTION_INTERVAL_MS;
        let mut dropped = false;
        let mut measure_from = self.base + WARMUP_MS;
        loop {
            let now = self.now();
            if now - self.base >= SIM_MS {
                break;
            }
            self.audio.lock().unwrap().measured = now >= measure_from;
            if self.spec.drops && !dropped && now - self.base >= DROP_AT {
                // Wi-Fi drop: connection and audio gone for 20 s.
                dropped = true;
                self.audio.lock().unwrap().playing = false;
                self.audio.lock().unwrap().measured = false;
                if let Some(ws) = self.ws.take() {
                    ws.close().await;
                }
                self.sleep_sim(DROP_MS).await;
                self.ws = Some(Client::connect(addr, &token).await);
                self.timeline = None;
                self.rejoined = true;
                self.sync_clock().await;
                assert_eq!(
                    self.join(&code).await,
                    member,
                    "membership kept across the drop"
                );
                measure_from = self.now() + WARMUP_MS / 2;
                next_fix = self.now() + CORRECTION_INTERVAL_MS;
                continue;
            }
            if now >= next_sync {
                self.sync_clock().await;
                next_sync = self.now() + RESYNC_INTERVAL_MS;
            }
            if self.now() >= next_fix {
                self.correct();
                next_fix += CORRECTION_INTERVAL_MS;
            }
            let wait = self
                .clock
                .real_duration(next_fix - self.now())
                .max(Duration::from_millis(1));
            if let Some(m) = self.ws().next(wait).await {
                self.handle(m);
            }
        }
        let st = self.state.as_ref().unwrap();
        assert_eq!(st.members.len(), 3);
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn listen_together_sync_sim() {
    let s = server().await;
    let clock = Clock::scaled(SPEED);
    s.st.hub.set_clock(clock);
    let base = clock.now_ms();
    let specs = [
        Spec {
            offset: 1_234,
            skew_ppm: 150.0,
            audio_err: 0.0008,
            seed: 7,
            drops: false,
        },
        Spec {
            offset: -870,
            skew_ppm: -200.0,
            audio_err: -0.0005,
            seed: 11,
            drops: false,
        },
        Spec {
            offset: 15_000,
            skew_ppm: 60.0,
            audio_err: 0.0002,
            seed: 23,
            drops: true,
        },
    ];
    let mut tokens = vec![];
    for i in 0..3 {
        tokens.push(s.user(&format!("listener{i}")).await.1);
    }
    let code = s
        .create(
            &tokens[0],
            serde_json::json!({ "mode": "listen_together", "track_ids": [9] }),
        )
        .await;

    let mut audios = vec![];
    let mut tasks = vec![];
    let rejoin_err = Arc::new(Mutex::new(None));
    for (spec, token) in specs.into_iter().zip(&tokens) {
        let audio = Arc::new(Mutex::new(Audio::default()));
        audios.push((audio.clone(), spec.audio_err));
        let sim = Sim {
            clock,
            base,
            rng: Rng(spec.seed),
            spec,
            ws: Some(Client::connect(s.addr, token).await),
            est_offset: 0,
            state: None,
            timeline: None,
            audio,
            rejoin_err: rejoin_err.clone(),
            rejoined: false,
        };
        tasks.push(tokio::spawn(sim.run(s.addr, token.clone(), code.clone())));
    }

    // Monitor: sample every client at the same true instant.
    let mut max_err = 0.0f64;
    let mut samples = 0;
    while clock.now_ms() - base < SIM_MS - 1_000 {
        tokio::time::sleep(clock.real_duration(250)).await;
        let t = clock.now_ms();
        let pos: Vec<f64> = audios
            .iter()
            .filter_map(|(a, err)| {
                let a = a.lock().unwrap();
                (a.measured && a.playing).then(|| a.pos(*err, t))
            })
            .collect();
        for i in 0..pos.len() {
            for j in i + 1..pos.len() {
                max_err = max_err.max((pos[i] - pos[j]).abs());
                samples += 1;
            }
        }
    }
    for t in tasks {
        t.await.unwrap();
    }
    let rejoin = rejoin_err.lock().unwrap().expect("client rejoined");
    println!("sync-sim: {samples} pairwise samples, max error {max_err:.1} ms, rejoin error {rejoin:.1} ms");
    assert!(samples > 100, "too few samples: {samples}");
    assert!(max_err < 100.0, "max pairwise error {max_err:.1} ms");
    assert!(rejoin.abs() <= 150.0, "rejoin error {rejoin:.1} ms");
}
