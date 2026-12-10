//! End-to-end tests: real WebSocket clients against the server bound on 127.0.0.1:0.
use super::*;
use crate::config::Config;
use futures_util::{SinkExt, StreamExt};
use mesic_core::*;
use std::net::SocketAddr;
use std::time::Duration;
use tokio::net::TcpStream;
use tokio_tungstenite::tungstenite::Message as WsMessage;
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream};

pub(super) struct TestServer {
    _dir: tempfile::TempDir,
    pub st: AppState,
    pub addr: SocketAddr,
    pub http: reqwest::Client,
}

/// Server with 10 tracks: ids 1-8 are 180 s, 9 is 600 s, 10 has unknown duration.
pub(super) async fn server() -> TestServer {
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config::for_test(dir.path());
    std::fs::create_dir_all(&cfg.data_dir).unwrap();
    let db = crate::db::open(&cfg.data_dir.join("t.db")).await.unwrap();
    sqlx::query("INSERT INTO artists(id, name, created_at) VALUES (1, 'Artist', 0)")
        .execute(&db)
        .await
        .unwrap();
    sqlx::query("INSERT INTO albums(id, artist_id, title, added_at) VALUES (1, 1, 'Album', 0)")
        .execute(&db)
        .await
        .unwrap();
    for id in 1..=10i64 {
        let dur = match id {
            9 => 600_000,
            10 => 0,
            _ => 180_000,
        };
        sqlx::query("INSERT INTO tracks(id, path, mtime, size, title, artist_id, album_id, duration_ms, added_at, updated_at) \
                     VALUES (?, ?, 0, 0, ?, 1, 1, ?, 0, 0)")
            .bind(id)
            .bind(format!("/m/{id}.mp3"))
            .bind(format!("Song {id}"))
            .bind(dur)
            .execute(&db)
            .await
            .unwrap();
    }
    let st = AppState::new(db, cfg);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let app = crate::app(st.clone()).into_make_service_with_connect_info::<SocketAddr>();
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    TestServer {
        _dir: dir,
        st,
        addr,
        http: reqwest::Client::new(),
    }
}

impl TestServer {
    /// Creates a user with one device; returns (user id, access token).
    pub async fn user(&self, name: &str) -> (Id, String) {
        let id = sqlx::query("INSERT INTO users(username, password_hash, role, created_at) VALUES (?, 'x', 'user', 0)")
            .bind(name)
            .execute(&self.st.db)
            .await
            .unwrap()
            .last_insert_rowid();
        let (_, token) = self.device(id, name, "phone").await;
        (id, token)
    }

    /// Adds a device to user `id`; returns (device id, access token for it).
    pub async fn device(&self, id: Id, username: &str, device: &str) -> (String, String) {
        let did = format!("{username}-{device}");
        sqlx::query("INSERT INTO devices(id, user_id, name, download_key, created_at) VALUES (?, ?, ?, 'k', 0)")
            .bind(&did)
            .bind(id)
            .bind(device)
            .execute(&self.st.db)
            .await
            .unwrap();
        let user = User {
            id,
            username: username.into(),
            role: Role::User,
        };
        let token = crate::auth::issue_access_token(&self.st, &user, Some(&did), 0).unwrap();
        (did, token)
    }

    pub fn url(&self, path: &str) -> String {
        format!("http://{}{path}", self.addr)
    }

    pub async fn post(
        &self,
        path: &str,
        token: &str,
        body: serde_json::Value,
    ) -> (u16, serde_json::Value) {
        let r = self
            .http
            .post(self.url(path))
            .bearer_auth(token)
            .json(&body)
            .send()
            .await
            .unwrap();
        let s = r.status().as_u16();
        (s, r.json().await.unwrap_or(serde_json::Value::Null))
    }

    /// Creates a session hosted by `token`'s user; returns the code.
    pub async fn create(&self, token: &str, body: serde_json::Value) -> String {
        let (s, v) = self.post("/api/v1/group", token, body).await;
        assert_eq!(s, 200, "{v}");
        v["code"].as_str().unwrap().to_string()
    }

    pub async fn client(&self, token: &str) -> Client {
        Client::connect(self.addr, token).await
    }
}

pub(super) struct Client {
    ws: WebSocketStream<MaybeTlsStream<TcpStream>>,
    pub device_id: String,
}

impl Client {
    pub async fn connect(addr: SocketAddr, token: &str) -> Client {
        let (ws, _) =
            tokio_tungstenite::connect_async(format!("ws://{addr}/api/v1/ws?token={token}"))
                .await
                .unwrap();
        let mut c = Client {
            ws,
            device_id: String::new(),
        };
        c.send(&ClientMsg::Hello {
            version: WS_PROTOCOL_VERSION,
            device_name: "test".into(),
            platform: "linux".into(),
        })
        .await;
        c.device_id = c
            .wait(|m| match m {
                ServerMsg::Welcome { device_id, .. } => Some(device_id.clone()),
                _ => None,
            })
            .await;
        c
    }

    pub async fn send(&mut self, m: &ClientMsg) {
        self.ws
            .send(WsMessage::text(serde_json::to_string(m).unwrap()))
            .await
            .unwrap();
    }

    /// Next server message, or None after `t`.
    pub async fn next(&mut self, t: Duration) -> Option<ServerMsg> {
        loop {
            match tokio::time::timeout(t, self.ws.next()).await {
                Ok(Some(Ok(WsMessage::Text(s)))) => {
                    return Some(serde_json::from_str(s.as_str()).unwrap())
                }
                Ok(Some(Ok(_))) => continue,
                _ => return None,
            }
        }
    }

    /// Waits (≤ 2 s) for a message `f` accepts, skipping others.
    pub async fn wait<T>(&mut self, f: impl FnMut(&ServerMsg) -> Option<T>) -> T {
        self.wait_for(Duration::from_secs(2), f)
            .await
            .expect("expected message did not arrive")
    }

    pub async fn wait_for<T>(
        &mut self,
        t: Duration,
        mut f: impl FnMut(&ServerMsg) -> Option<T>,
    ) -> Option<T> {
        let deadline = tokio::time::Instant::now() + t;
        loop {
            let left = deadline.saturating_duration_since(tokio::time::Instant::now());
            let m = self.next(left).await?;
            if let Some(v) = f(&m) {
                return Some(v);
            }
        }
    }

    pub async fn error(&mut self) -> (String, String) {
        self.wait(|m| match m {
            ServerMsg::Error { code, message } => Some((code.clone(), message.clone())),
            _ => None,
        })
        .await
    }

    pub async fn state(&mut self, mut f: impl FnMut(&GroupState) -> bool) -> GroupState {
        self.wait(|m| match m {
            ServerMsg::Group { state } if f(state) => Some(state.clone()),
            _ => None,
        })
        .await
    }

    /// Joins over the socket; returns (member id, state).
    pub async fn join(&mut self, code: &str) -> (String, GroupState) {
        self.send(&ClientMsg::GroupJoin { code: code.into() }).await;
        let mid = self
            .wait(|m| match m {
                ServerMsg::GroupJoined { member_id } => Some(member_id.clone()),
                ServerMsg::Error { code, message } => panic!("join failed: {code} {message}"),
                _ => None,
            })
            .await;
        let st = self.state(|_| true).await;
        (mid, st)
    }

    pub async fn close(mut self) {
        let _ = self.ws.close(None).await;
    }
}

fn playing_item(s: &GroupState) -> Option<String> {
    s.now_playing.as_ref().map(|i| i.item_id.clone())
}

// (1) Five members join, the sixth gets "session is full" (REST and WebSocket), also under concurrency.
#[tokio::test(flavor = "multi_thread")]
async fn sixth_member_gets_session_full() {
    let s = server().await;
    let (_, host) = s.user("host").await;
    let code = s.create(&host, serde_json::json!({ "mode": "jam" })).await;
    let mut tokens = vec![];
    for i in 0..5 {
        tokens.push(s.user(&format!("u{i}")).await.1);
    }
    for t in &tokens[..4] {
        let (st, v) = s
            .post(
                &format!("/api/v1/group/{code}/join"),
                t,
                serde_json::json!({}),
            )
            .await;
        assert_eq!(st, 200, "{v}");
    }
    // Joining again is idempotent and doesn't take a slot.
    assert_eq!(
        s.post(
            &format!("/api/v1/group/{code}/join"),
            &tokens[0],
            serde_json::json!({})
        )
        .await
        .0,
        200
    );
    let (st, v) = s
        .post(
            &format!("/api/v1/group/{code}/join"),
            &tokens[4],
            serde_json::json!({}),
        )
        .await;
    assert_eq!(st, 409);
    assert_eq!(v["code"], "session_full");
    assert_eq!(v["error"], "Session is full");
    let mut c = s.client(&tokens[4]).await;
    c.send(&ClientMsg::GroupJoin {
        code: code.to_lowercase(),
    })
    .await;
    assert_eq!(
        c.error().await,
        ("session_full".into(), "Session is full".into())
    );

    // Concurrent joins race inside the actor: exactly 4 of 8 get in.
    let code2 = s
        .create(&host, serde_json::json!({ "mode": "listen_together" }))
        .await;
    let mut many = vec![];
    for i in 0..8 {
        many.push(s.user(&format!("c{i}")).await.1);
    }
    let path = format!("/api/v1/group/{code2}/join");
    let joins = many.iter().map(|t| s.post(&path, t, serde_json::json!({})));
    let results = futures_util::future::join_all(joins).await;
    assert_eq!(results.iter().filter(|r| r.0 == 200).count(), 4);
    assert!(results
        .iter()
        .filter(|r| r.0 != 200)
        .all(|r| r.1["code"] == "session_full"));
    let h = s.st.hub.session(&code2).unwrap();
    assert_eq!(h.state.borrow().members.len(), GROUP_MAX_MEMBERS);
}

// (2) Jam: one adds a track, the others see it with "added by" within 1 s.
#[tokio::test(flavor = "multi_thread")]
async fn jam_add_reaches_everyone_quickly() {
    let s = server().await;
    let (_, a) = s.user("alice").await;
    let (_, b) = s.user("bob").await;
    let (_, c) = s.user("carol").await;
    let code = s
        .create(&a, serde_json::json!({ "mode": "jam", "track_ids": [1] }))
        .await;
    let (mut ca, mut cb, mut cc) = (s.client(&a).await, s.client(&b).await, s.client(&c).await);
    ca.join(&code).await;
    cb.join(&code).await;
    let (_, st) = cc.join(&code).await;
    assert_eq!(st.now_playing.as_ref().unwrap().track_id, 1);
    assert_eq!(st.members.len(), 3);
    let t0 = std::time::Instant::now();
    cb.send(&ClientMsg::GroupAdd { track_id: 3 }).await;
    for cl in [&mut ca, &mut cc] {
        let st = cl
            .wait_for(Duration::from_secs(1), |m| match m {
                ServerMsg::Group { state } if state.queue.iter().any(|i| i.track_id == 3) => {
                    Some(state.clone())
                }
                _ => None,
            })
            .await
            .expect("add not seen within 1 s");
        let item = st.queue.iter().find(|i| i.track_id == 3).unwrap();
        assert_eq!(item.added_by_name, "bob");
        assert_eq!(item.duration_ms, 180_000);
    }
    assert!(t0.elapsed() < Duration::from_secs(1));
    // Unknown tracks are refused.
    cb.send(&ClientMsg::GroupAdd { track_id: 999 }).await;
    assert_eq!(cb.error().await.0, "not_found");
}

// (3) A guest without skip rights is refused by the server; guest join needs the admin setting.
#[tokio::test(flavor = "multi_thread")]
async fn guest_without_rights_is_forbidden() {
    let s = server().await;
    let (_, host) = s.user("host").await;
    let code = s
        .create(
            &host,
            serde_json::json!({ "mode": "jam", "track_ids": [1, 2], "preset": "democratic" }),
        )
        .await;
    let guest_path = format!("/api/v1/group/{code}/guest");
    let r = s
        .http
        .post(s.url(&guest_path))
        .json(&serde_json::json!({ "name": "Gus" }))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status().as_u16(), 403);
    assert_eq!(
        r.json::<serde_json::Value>().await.unwrap()["code"],
        "guest_join_disabled"
    );

    crate::db::set_setting(&s.st.db, "guest_join_enabled", "true")
        .await
        .unwrap();
    let r = s
        .http
        .post(s.url(&guest_path))
        .json(&serde_json::json!({ "name": "Gus" }))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status().as_u16(), 200);
    let v: serde_json::Value = r.json().await.unwrap();
    let token = v["token"].as_str().unwrap().to_string();
    // A guest token is not an access token.
    let r = s
        .http
        .get(s.url("/api/v1/me"))
        .bearer_auth(&token)
        .send()
        .await
        .unwrap();
    assert_eq!(r.status().as_u16(), 401);

    let mut hc = s.client(&host).await;
    let (_, st0) = hc.join(&code).await;
    let mut g = s.client(&token).await;
    let (gid, st) = g.join(&code).await;
    assert!(st
        .members
        .iter()
        .any(|m| m.id == gid && m.is_guest && !m.is_host));
    let item = playing_item(&st);

    for msg in [
        ClientMsg::GroupNext,
        ClientMsg::GroupPause,
        ClientMsg::GroupSeek { position_ms: 1000 },
        ClientMsg::GroupKick {
            member_id: st0.members[0].id.clone(),
        },
        ClientMsg::GroupEnd,
        ClientMsg::GroupLock { locked: true },
        ClientMsg::GroupSetPermissions {
            permissions: GroupPermissions::preset(PermissionPreset::Party),
        },
    ] {
        g.send(&msg).await;
        assert_eq!(g.error().await.0, "forbidden", "{msg:?}");
    }
    // Guests can't use Connect either.
    g.send(&ClientMsg::Transfer {
        target_device: "x".into(),
    })
    .await;
    assert_eq!(g.error().await.0, "forbidden");
    // They may add and chat.
    g.send(&ClientMsg::GroupAdd { track_id: 4 }).await;
    let st = g.state(|s| s.queue.iter().any(|i| i.track_id == 4)).await;
    assert_eq!(playing_item(&st), item, "nothing was skipped");
    assert!(st
        .queue
        .iter()
        .any(|i| i.added_by == gid && i.added_by_name == "Gus (guest)"));
    // A guest token for one session can't join another.
    let other = s.create(&host, serde_json::json!({ "mode": "jam" })).await;
    g.send(&ClientMsg::GroupJoin { code: other }).await;
    assert_eq!(g.error().await.0, "forbidden");
}

// (4) Vote to skip: skips exactly when votes > half of the members.
#[tokio::test(flavor = "multi_thread")]
async fn vote_skip_at_majority() {
    let s = server().await;
    let mut clients = vec![];
    let mut code = String::new();
    for i in 0..4 {
        let (_, t) = s.user(&format!("m{i}")).await;
        if i == 0 {
            code = s
                .create(
                    &t,
                    serde_json::json!({ "mode": "jam", "track_ids": [1, 2, 3] }),
                )
                .await;
        }
        let mut c = s.client(&t).await;
        c.join(&code).await;
        clients.push(c);
    }
    let first = playing_item(&s.st.hub.session(&code).unwrap().state.borrow()).unwrap();
    for (n, c) in clients.iter_mut().enumerate().skip(1) {
        c.send(&ClientMsg::GroupVoteSkip).await;
        let st = c
            .state(|s| {
                s.skip_votes == n as u32 || playing_item(s).as_deref() != Some(first.as_str())
            })
            .await;
        if n < 3 {
            // 1 or 2 of 4 is not a majority.
            assert_eq!(
                playing_item(&st).unwrap(),
                first,
                "skipped early at {n} votes"
            );
        } else {
            assert_ne!(playing_item(&st).unwrap(), first, "no skip at 3 of 4");
            assert_eq!(st.now_playing.as_ref().unwrap().track_id, 2);
            assert_eq!(st.skip_votes, 0);
        }
    }
    // Repeated votes from one member count once.
    clients[1].send(&ClientMsg::GroupVoteSkip).await;
    clients[1].send(&ClientMsg::GroupVoteSkip).await;
    let st = clients[1].state(|s| s.skip_votes == 1).await;
    assert_eq!(st.now_playing.as_ref().unwrap().track_id, 2);
}

// (5) Host leaves -> the oldest remaining member becomes host; recap + save as playlist at the end.
#[tokio::test(flavor = "multi_thread")]
async fn host_leaves_oldest_member_takes_over() {
    let s = server().await;
    let (_, a) = s.user("alice").await;
    let (_, b) = s.user("bob").await;
    let (_, c) = s.user("carol").await;
    let code = s
        .create(
            &a,
            serde_json::json!({ "mode": "listen_together", "track_ids": [1] }),
        )
        .await;
    let mut ca = s.client(&a).await;
    let mut cb = s.client(&b).await;
    let mut cc = s.client(&c).await;
    ca.join(&code).await;
    let (bid, _) = cb.join(&code).await;
    let (cid, _) = cc.join(&code).await;
    cc.send(&ClientMsg::GroupAdd { track_id: 5 }).await;
    cc.state(|s| s.queue.len() == 1).await;
    ca.send(&ClientMsg::GroupLeave).await;
    let st = cc.state(|s| s.members.len() == 2).await;
    let host: Vec<&str> = st
        .members
        .iter()
        .filter(|m| m.is_host)
        .map(|m| m.id.as_str())
        .collect();
    assert_eq!(host, [bid.as_str()]);
    // The new host can act as host; the old host is gone.
    cb.send(&ClientMsg::GroupLock { locked: true }).await;
    cc.state(|s| s.locked).await;
    cb.send(&ClientMsg::GroupLeave).await;
    let st = cc.state(|s| s.members.len() == 1).await;
    assert!(st.members[0].is_host && st.members[0].id == cid);

    // Admin view, then the host ends it and gets a recap.
    let list = list_sessions(&s.st.hub);
    assert!(list
        .iter()
        .any(|x| x.code == code && x.member_count == 1 && x.locked));
    let (status, v) = s
        .post(
            &format!("/api/v1/group/{code}/end"),
            &c,
            serde_json::json!({}),
        )
        .await;
    assert_eq!(status, 200, "{v}");
    let recap: GroupRecap = serde_json::from_value(v).unwrap();
    assert_eq!(recap.tracks_played, vec![1]);
    assert_eq!(recap.contributors[0].name, "alice");
    cc.wait(|m| matches!(m, ServerMsg::GroupEnded { .. }).then_some(()))
        .await;
    assert!(s.st.hub.session(&code).is_none());
    // Any past member can save it as a playlist.
    let (status, v) = s
        .post(
            &format!("/api/v1/group/{code}/save-playlist"),
            &b,
            serde_json::json!({ "name": "Night" }),
        )
        .await;
    assert_eq!(status, 200, "{v}");
    assert_eq!(v["track_count"], 1);
    let (_, stranger) = s.user("zed").await;
    assert_eq!(
        s.post(
            &format!("/api/v1/group/{code}/save-playlist"),
            &stranger,
            serde_json::json!({})
        )
        .await
        .0,
        403
    );
}

// (6) TimeSync echoes t0 and reports server time.
#[tokio::test(flavor = "multi_thread")]
async fn time_sync_replies() {
    let s = server().await;
    let (_, a) = s.user("alice").await;
    let mut c = s.client(&a).await;
    for t0 in [1i64, 123_456_789] {
        let before = s.st.hub.now_ms();
        c.send(&ClientMsg::TimeSync { t0 }).await;
        let (e0, t1) = c
            .wait(|m| match m {
                ServerMsg::TimeSync { t0, t1 } => Some((*t0, *t1)),
                _ => None,
            })
            .await;
        let after = s.st.hub.now_ms();
        assert_eq!(e0, t0);
        assert!(before <= t1 && t1 <= after, "{before} {t1} {after}");
    }
}

// (7) Connect: commands reach the target device, transfer keeps the position, other users can't be targeted.
#[tokio::test(flavor = "multi_thread")]
async fn connect_command_transfer_and_isolation() {
    let s = server().await;
    let (uid, a_tok) = s.user("una").await;
    let (_, b_tok) = s.device(uid, "una", "desktop").await;
    let (_, x_tok) = s.user("xavier").await;
    let mut a = s.client(&a_tok).await;
    let mut b = s.client(&b_tok).await;
    let mut x = s.client(&x_tok).await;
    // A sees B arrive.
    let bid = b.device_id.clone();
    a.wait(|m| match m {
        ServerMsg::Devices { devices } if devices.iter().any(|d| d.id == bid) => Some(()),
        _ => None,
    })
    .await;
    let r = s
        .http
        .get(s.url("/api/v1/devices"))
        .bearer_auth(&a_tok)
        .send()
        .await
        .unwrap();
    let list: Vec<DeviceInfo> = r.json().await.unwrap();
    assert_eq!(list.len(), 2);

    let t0 = std::time::Instant::now();
    let play = RemoteCommand::Play {
        track_id: Some(1),
        position_ms: Some(0),
    };
    a.send(&ClientMsg::Command {
        target_device: bid.clone(),
        command: play.clone(),
    })
    .await;
    let (from, cmd) = b
        .wait_for(Duration::from_secs(1), |m| match m {
            ServerMsg::Command {
                from_device,
                command,
            } => Some((from_device.clone(), command.clone())),
            _ => None,
        })
        .await
        .expect("command within 1 s");
    assert!(t0.elapsed() < Duration::from_secs(1));
    assert_eq!((from, cmd), (a.device_id.clone(), play));

    // A plays at 10 s; transfer to B after ~400 ms keeps the position.
    let now = s.st.hub.now_ms();
    a.send(&ClientMsg::UpdatePlayback {
        state: PlaybackState {
            track_id: Some(1),
            state: PlayState::Playing,
            position_ms: 10_000,
            server_time_ms: now,
            queue: vec![1, 2],
            device_id: None,
            volume: 0.8,
        },
    })
    .await;
    b.wait(|m| matches!(m, ServerMsg::Playback { state } if state.device_id.as_deref() == Some(a.device_id.as_str())).then_some(()))
        .await;
    tokio::time::sleep(Duration::from_millis(400)).await;
    b.send(&ClientMsg::Transfer {
        target_device: bid.clone(),
    })
    .await;
    let st = b
        .wait(|m| match m {
            ServerMsg::Playback { state } if state.device_id.as_deref() == Some(bid.as_str()) => {
                Some(state.clone())
            }
            _ => None,
        })
        .await;
    let elapsed = st.server_time_ms - now;
    assert_eq!(st.state, PlayState::Playing);
    assert!((st.position_ms - (10_000 + elapsed)).abs() <= 5, "{st:?}");
    assert!((350..1500).contains(&elapsed), "{elapsed}");
    // The old device is told to pause.
    a.wait(|m| {
        matches!(
            m,
            ServerMsg::Command {
                command: RemoteCommand::Pause,
                ..
            }
        )
        .then_some(())
    })
    .await;
    // Stored for resume (other devices of the user see the moved state too).
    let p = s.st.hub.playback(uid).await.unwrap();
    assert_eq!(p.device_id.as_deref(), Some(bid.as_str()));

    // Another user's device can't be targeted.
    x.send(&ClientMsg::Command {
        target_device: bid.clone(),
        command: RemoteCommand::Pause,
    })
    .await;
    assert_eq!(x.error().await.0, "device_not_found");
    x.send(&ClientMsg::Transfer {
        target_device: a.device_id.clone(),
    })
    .await;
    assert_eq!(x.error().await.0, "device_not_found");
    assert!(b
        .wait_for(Duration::from_millis(300), |m| matches!(
            m,
            ServerMsg::Command { .. }
        )
        .then_some(()))
        .await
        .is_none());
    // Invalid values are refused.
    a.send(&ClientMsg::Command {
        target_device: bid.clone(),
        command: RemoteCommand::Volume { volume: 3.0 },
    })
    .await;
    assert_eq!(a.error().await.0, "bad_message");
}

// (7b) Connect: the playing device quits or drops → playback stops there (paused at the
// position it reached), the user's other devices are told, and it no longer counts as live.
#[tokio::test(flavor = "multi_thread")]
async fn connect_playing_device_bye_pauses_playback() {
    let s = server().await;
    let (uid, a_tok) = s.user("vera").await;
    let (_, b_tok) = s.device(uid, "vera", "desktop").await;
    let mut a = s.client(&a_tok).await;
    let mut b = s.client(&b_tok).await;
    let aid = a.device_id.clone();
    let now = s.st.hub.now_ms();
    a.send(&ClientMsg::UpdatePlayback {
        state: PlaybackState {
            track_id: Some(1),
            state: PlayState::Playing,
            position_ms: 10_000,
            server_time_ms: now,
            queue: vec![1],
            device_id: None,
            volume: 1.0,
        },
    })
    .await;
    b.wait(|m| {
        matches!(m, ServerMsg::Playback { state } if state.state == PlayState::Playing)
            .then_some(())
    })
    .await;
    tokio::time::sleep(Duration::from_millis(300)).await;
    a.close().await;
    let st = b
        .wait(|m| match m {
            ServerMsg::Playback { state } if state.state == PlayState::Paused => {
                Some(state.clone())
            }
            _ => None,
        })
        .await;
    assert_eq!(st.device_id.as_deref(), Some(aid.as_str()));
    let elapsed = st.server_time_ms - now;
    assert!((st.position_ms - (10_000 + elapsed)).abs() <= 5, "{st:?}");
    assert!(elapsed >= 300, "{elapsed}");
    let p = s.st.hub.playback(uid).await.unwrap();
    assert_eq!(p.state, PlayState::Paused);
    // Another device's bye doesn't touch the state; a non-playing device's bye neither.
    b.close().await;
    tokio::time::sleep(Duration::from_millis(100)).await;
    assert_eq!(s.st.hub.playback(uid).await.unwrap(), st);
}

// (8) Restart: state persisted to SQLite and rebuilt by a fresh hub is equal.
#[tokio::test(flavor = "multi_thread")]
async fn restart_restores_sessions() {
    let s = server().await;
    let (_, a) = s.user("alice").await;
    let (_, b) = s.user("bob").await;
    let code = s
        .create(
            &a,
            serde_json::json!({ "mode": "jam", "track_ids": [1, 2], "preset": "party" }),
        )
        .await;
    let mut ca = s.client(&a).await;
    let mut cb = s.client(&b).await;
    ca.join(&code).await;
    cb.join(&code).await;
    cb.send(&ClientMsg::GroupAdd { track_id: 7 }).await;
    cb.send(&ClientMsg::GroupUpvote {
        item_id: "i2".into(),
    })
    .await;
    cb.state(|s| s.queue.iter().any(|i| i.votes == 1)).await;
    ca.send(&ClientMsg::GroupPause).await;
    ca.state(|s| s.state == PlayState::Paused).await;
    s.st.hub.flush_all().await;
    let (mut before, xb, _) = s.st.hub.snapshot(&code).await.unwrap();

    let hub2 = Hub::new(s.st.db.clone());
    hub2.ensure_loaded().await;
    let (after, xa, _) = hub2.snapshot(&code).await.unwrap();
    for m in &mut before.members {
        m.connected = false;
    }
    assert_eq!(before, after);
    assert_eq!(xb, xa);
    assert_eq!(after.queue.len(), 2);

    // A playing session restores with the same timeline.
    ca.send(&ClientMsg::GroupPlay).await;
    ca.state(|s| s.state == PlayState::Playing).await;
    s.st.hub.flush_all().await;
    let hub3 = Hub::new(s.st.db.clone());
    hub3.ensure_loaded().await;
    let t = hub3.now_ms() + 1000;
    let (p1, ..) = s.st.hub.snapshot(&code).await.unwrap();
    let (p2, ..) = hub3.snapshot(&code).await.unwrap();
    assert!((p1.position_at(t) - p2.position_at(t)).abs() <= 5);
    assert_eq!(p1.now_playing, p2.now_playing);
}

// (9) A late joiner gets the position advanced by the elapsed time.
#[tokio::test(flavor = "multi_thread")]
async fn late_joiner_gets_current_position() {
    let s = server().await;
    let (_, a) = s.user("alice").await;
    let (_, b) = s.user("bob").await;
    let mut ca = s.client(&a).await;
    let code = s
        .create(&a, serde_json::json!({ "mode": "listen_together" }))
        .await;
    ca.join(&code).await;
    ca.send(&ClientMsg::GroupAdd { track_id: 9 }).await;
    let (track, pos, at) = ca
        .wait(|m| match m {
            ServerMsg::GroupScheduled {
                track_id,
                position_ms,
                at_server_ms,
            } => Some((*track_id, *position_ms, *at_server_ms)),
            _ => None,
        })
        .await;
    assert_eq!((track, pos), (9, 0));
    let lead = at - s.st.hub.now_ms();
    assert!(
        (300..=520).contains(&lead),
        "start scheduled ~500 ms ahead: {lead}"
    );
    tokio::time::sleep(Duration::from_millis(1500)).await;
    let mut cb = s.client(&b).await;
    let (_, st) = cb.join(&code).await;
    let now = s.st.hub.now_ms();
    let expected = now - at;
    assert_eq!(st.state, PlayState::Playing);
    assert!(
        (st.position_at(now) - expected).abs() <= 20,
        "{} vs {expected}",
        st.position_at(now)
    );
    assert!(
        (800..1400).contains(&st.position_ms),
        "position advanced: {}",
        st.position_ms
    );
}

// Kick, lock, chat, reactions, rate limits, admin end.
#[tokio::test(flavor = "multi_thread")]
async fn kick_lock_social_and_rate_limits() {
    let s = server().await;
    let (_, a) = s.user("alice").await;
    let (_, b) = s.user("bob").await;
    let (_, c) = s.user("carol").await;
    let code = s
        .create(&a, serde_json::json!({ "mode": "jam", "track_ids": [10] }))
        .await;
    let mut ca = s.client(&a).await;
    let mut cb = s.client(&b).await;
    ca.join(&code).await;
    let (bid, _) = cb.join(&code).await;

    cb.send(&ClientMsg::GroupChat {
        text: "  hi  ".into(),
    })
    .await;
    let (name, text) = ca
        .wait(|m| match m {
            ServerMsg::GroupChat { name, text, .. } => Some((name.clone(), text.clone())),
            _ => None,
        })
        .await;
    assert_eq!((name.as_str(), text.as_str()), ("bob", "hi"));
    cb.send(&ClientMsg::GroupReact {
        emoji: "🔥".into()
    })
    .await;
    ca.wait(|m| matches!(m, ServerMsg::GroupReaction { emoji, .. } if emoji == "🔥").then_some(()))
        .await;
    // Chat is limited to ~1/s with a small burst.
    for _ in 0..6 {
        cb.send(&ClientMsg::GroupChat {
            text: "spam".into(),
        })
        .await;
    }
    assert_eq!(cb.error().await.0, "rate_limited");
    while cb.next(Duration::from_millis(300)).await.is_some() {}

    // Track with unknown duration: the host's client reports its end.
    let first = playing_item(&s.st.hub.session(&code).unwrap().state.borrow()).unwrap();
    ca.send(&ClientMsg::GroupTrackEnded {
        item_id: first.clone(),
    })
    .await;
    ca.state(|s| playing_item(s) != Some(first.clone())).await;

    // Non-host can't kick; host kicks bob, who can't come back; lock blocks new joins.
    cb.send(&ClientMsg::GroupKick {
        member_id: "u1".into(),
    })
    .await;
    assert_eq!(cb.error().await.0, "forbidden");
    ca.send(&ClientMsg::GroupKick {
        member_id: bid.clone(),
    })
    .await;
    let reason = cb
        .wait(|m| match m {
            ServerMsg::GroupEnded { reason } => Some(reason.clone()),
            _ => None,
        })
        .await;
    assert_eq!(reason, "kicked");
    cb.send(&ClientMsg::GroupJoin { code: code.clone() }).await;
    assert_eq!(cb.error().await.0, "banned");
    ca.send(&ClientMsg::GroupLock { locked: true }).await;
    ca.state(|s| s.locked).await;
    let mut cc = s.client(&c).await;
    cc.send(&ClientMsg::GroupJoin { code: code.clone() }).await;
    assert_eq!(cc.error().await.0, "session_locked");

    // Admin ends the session.
    let recap = end_session(&s.st.hub, &code).await.unwrap();
    assert_eq!(recap.code, code);
    let reason = ca
        .wait(|m| match m {
            ServerMsg::GroupEnded { reason } => Some(reason.clone()),
            _ => None,
        })
        .await;
    assert_eq!(reason, "ended_by_admin");
    assert!(end_session(&s.st.hub, &code).await.is_none());
    assert!(list_sessions(&s.st.hub).is_empty());

    // Protocol hygiene: version mismatch and garbage.
    let (mut ws, _) =
        tokio_tungstenite::connect_async(format!("ws://{}/api/v1/ws?token={a}", s.addr))
            .await
            .unwrap();
    ws.send(WsMessage::text(r#"{"type":"group_add"}"#))
        .await
        .unwrap();
    let m = ws.next().await.unwrap().unwrap();
    assert!(m.to_text().unwrap().contains("bad_message"));
    ws.send(WsMessage::text(
        r#"{"type":"hello","version":99,"device_name":"x","platform":"y"}"#,
    ))
    .await
    .unwrap();
    let m = ws.next().await.unwrap().unwrap();
    assert!(m.to_text().unwrap().contains("unsupported_version"));
    let r = tokio_tungstenite::connect_async(format!("ws://{}/api/v1/ws?token=nope", s.addr)).await;
    assert!(r.is_err());
    ca.close().await;
}

// Guests (no account) get metadata and stream URLs only for tracks playing or queued in their session.
#[tokio::test(flavor = "multi_thread")]
async fn guest_session_media_access() {
    let s = server().await;
    let (_, host) = s.user("host").await;
    let (_, outsider) = s.user("outsider").await;
    crate::db::set_setting(&s.st.db, "guest_join_enabled", "true")
        .await
        .unwrap();
    let code = s
        .create(
            &host,
            serde_json::json!({ "mode": "listen_together", "track_ids": [1, 2] }),
        )
        .await;
    let (st, v) = s
        .post(
            &format!("/api/v1/group/{code}/guest"),
            "",
            serde_json::json!({ "name": "Gus" }),
        )
        .await;
    assert_eq!(st, 200, "{v}");
    let guest = v["token"].as_str().unwrap().to_string();
    // The pass alone reserves nothing: the guest is a member once its socket joins.
    let mut gc = s.client(&guest).await;
    gc.join(&code).await;
    let get = |path: String, token: String| {
        let http = s.http.clone();
        let url = s.url(&path);
        async move {
            let r = http.get(url).bearer_auth(token).send().await.unwrap();
            let st = r.status().as_u16();
            (st, r.json::<serde_json::Value>().await.unwrap_or_default())
        }
    };
    let lower = code.to_ascii_lowercase();
    // Now playing (1) and queued (2): allowed for the guest and for account members.
    for (track, tok) in [(1, &guest), (2, &guest), (1, &host)] {
        let (st, v) = get(format!("/api/v1/group/{lower}/tracks/{track}"), tok.clone()).await;
        assert_eq!(st, 200, "{v}");
        assert_eq!(v["id"], track);
        assert_eq!(v["title"], format!("Song {track}"));
        let (st, v) = get(
            format!("/api/v1/group/{code}/stream-url/{track}?tier=low"),
            tok.clone(),
        )
        .await;
        assert_eq!(st, 200, "{v}");
        let url = v["url"].as_str().unwrap();
        assert!(
            url.contains(&format!("/api/v1/stream/{track}?tier=low&")),
            "{url}"
        );
    }
    // The URL carries a valid signature (the stream endpoint needs no token).
    let (_, v) = get(format!("/api/v1/group/{code}/stream-url/1"), guest.clone()).await;
    let url = v["url"].as_str().unwrap();
    let q: std::collections::HashMap<String, String> =
        form_urlencoded::parse(url.split_once('?').unwrap().1.as_bytes())
            .into_owned()
            .collect();
    assert!(crate::stream::verify(
        &s.st.config.stream_key,
        1,
        Tier::Normal,
        q["exp"].parse().unwrap(),
        &q["sig"],
        crate::db::now()
    ));
    // A track that is neither playing nor queued: refused.
    for p in [
        format!("/api/v1/group/{code}/tracks/5"),
        format!("/api/v1/group/{code}/stream-url/5"),
    ] {
        let (st, v) = get(p.clone(), guest.clone()).await;
        assert_eq!((st, v["code"].as_str()), (403, Some("forbidden")), "{p}");
    }
    // Original tier is refused unless the admin allows it.
    let (st, _) = get(
        format!("/api/v1/group/{code}/stream-url/1?tier=original"),
        guest.clone(),
    )
    .await;
    assert_eq!(st, 403);
    // Not a member, no token, or a guest token for another session: refused.
    let (st, _) = get(format!("/api/v1/group/{code}/tracks/1"), outsider.clone()).await;
    assert_eq!(st, 403);
    let r = s
        .http
        .get(s.url(&format!("/api/v1/group/{code}/tracks/1")))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status().as_u16(), 401);
    let other = s
        .create(
            &host,
            serde_json::json!({ "mode": "jam", "track_ids": [5] }),
        )
        .await;
    let (st, _) = get(format!("/api/v1/group/{other}/tracks/5"), guest.clone()).await;
    assert_eq!(st, 403);
    // Unknown session.
    let (st, _) = get("/api/v1/group/ZZZZZZ/tracks/1".into(), host.clone()).await;
    assert_eq!(st, 404);
    // After leaving, the guest loses access.
    let (st, _) = s
        .post(
            &format!("/api/v1/group/{code}/leave"),
            &guest,
            serde_json::json!({}),
        )
        .await;
    assert_eq!(st, 200);
    let (st, _) = get(format!("/api/v1/group/{code}/tracks/1"), guest.clone()).await;
    assert_eq!(st, 403);
}

#[tokio::test(flavor = "multi_thread")]
async fn join_page_shows_session_or_404() {
    let s = server().await;
    let (_, host) = s.user("hosty").await;
    let code = s
        .create(
            &host,
            serde_json::json!({ "mode": "jam", "track_ids": [3] }),
        )
        .await;
    let r = s
        .http
        .get(s.url(&format!("/join/{}", code.to_ascii_lowercase())))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status().as_u16(), 200);
    let csp = r.headers()["content-security-policy"]
        .to_str()
        .unwrap()
        .to_string();
    assert!(csp.contains("default-src 'none'"), "{csp}");
    let html = r.text().await.unwrap();
    assert!(html.contains("hosty&#39;s session"), "{html}");
    assert!(html.contains("1 of 5 people"), "{html}");
    assert!(html.contains("Song 3") && html.contains("Artist"), "{html}");
    assert!(html.contains(&format!("mesic://join/{code}")), "{html}");
    assert!(html.contains("Open in app"));
    for path in ["/join/ZZZZZZ", "/join/<b>", "/join/abc"] {
        let r = s.http.get(s.url(path)).send().await.unwrap();
        assert_eq!(r.status().as_u16(), 404, "{path}");
        assert!(r.text().await.unwrap().contains("Session not found"));
    }
    // Ended sessions are gone.
    assert!(crate::ws::end_session(&s.st.hub, &code).await.is_some());
    let r = s
        .http
        .get(s.url(&format!("/join/{code}")))
        .send()
        .await
        .unwrap();
    assert_eq!(r.status().as_u16(), 404);
}

// Group autoplay uses the recommender (seeded by members' top tracks) and never repeats `exclude`.
#[tokio::test(flavor = "multi_thread")]
async fn autoplay_candidates_use_radio() {
    let s = server().await;
    let (alice, _) = s.user("alice").await;
    assert!(crate::state::AppState::for_pool(&s.st.db).is_some());
    for (t, n) in [(1, 5), (2, 3)] {
        for _ in 0..n {
            sqlx::query("INSERT INTO plays(user_id, track_id, played_at, listened_ms, skipped) VALUES (?, ?, 1, 180000, 0)")
                .bind(alice)
                .bind(t)
                .execute(&s.st.db)
                .await
                .unwrap();
        }
    }
    let radio = crate::recommend::group_radio_ids(&s.st, &[alice], &[1, 2], 5)
        .await
        .unwrap();
    assert!(!radio.is_empty());
    assert!(radio.iter().all(|id| *id != 1 && *id != 2), "{radio:?}");
    let picks = autoplay_candidates(&s.st.db, &[alice], &[1, 2], 3).await;
    assert_eq!(picks.len(), 3);
    assert!(picks.iter().all(|id| *id != 1 && *id != 2), "{picks:?}");
    // No history: the radio has no seeds, the old fallback still picks from the library.
    let (bob, _) = s.user("bob").await;
    assert!(crate::recommend::group_radio_ids(&s.st, &[bob], &[], 3)
        .await
        .unwrap()
        .is_empty());
    let picks = autoplay_candidates(&s.st.db, &[bob], &[1], 2).await;
    assert_eq!(picks.len(), 2);
    assert!(!picks.contains(&1));
}

fn perms(
    add: Permission,
    skip: Permission,
    play_pause: Permission,
    max_queued: u32,
) -> GroupPermissions {
    GroupPermissions {
        add,
        skip,
        reorder: Permission::HostOnly,
        play_pause,
        max_queued_per_member: max_queued,
        fair_queue: false,
        guests_can_control: false,
    }
}

// A socket opened before a device revoke stops working ("unauthorized", then closed).
#[tokio::test(flavor = "multi_thread")]
async fn socket_closes_after_device_revoke() {
    let s = server().await;
    let (_, a) = s.user("alice").await;
    let code = s.create(&a, serde_json::json!({ "mode": "jam" })).await;
    let mut c = s.client(&a).await;
    sqlx::query("UPDATE devices SET revoked = 1 WHERE id = 'alice-phone'")
        .execute(&s.st.db)
        .await
        .unwrap();
    s.st.auth_changed();
    c.send(&ClientMsg::GroupJoin { code }).await;
    assert_eq!(c.error().await.0, "unauthorized");
    assert!(
        c.next(Duration::from_secs(2)).await.is_none(),
        "connection closed"
    );
}

// Seeking past the end (play/pause for everyone, skip host-only) can't skip the track.
#[tokio::test(flavor = "multi_thread")]
async fn seek_past_end_is_clamped() {
    let s = server().await;
    let (_, a) = s.user("alice").await;
    let (_, b) = s.user("bob").await;
    let p = perms(
        Permission::Everyone,
        Permission::HostOnly,
        Permission::Everyone,
        0,
    );
    let code = s
        .create(
            &a,
            serde_json::json!({ "mode": "jam", "track_ids": [1, 2], "permissions": p }),
        )
        .await;
    let mut ca = s.client(&a).await;
    ca.join(&code).await;
    let mut cb = s.client(&b).await;
    let (_, st) = cb.join(&code).await;
    let first = playing_item(&st).unwrap();
    cb.send(&ClientMsg::GroupSeek {
        position_ms: 10_000_000,
    })
    .await;
    let st = cb.state(|s| s.position_ms > 100_000).await;
    assert_eq!(st.position_ms, 179_000);
    assert_eq!(playing_item(&st).unwrap(), first);
    cb.send(&ClientMsg::GroupNext).await;
    assert_eq!(cb.error().await.0, "forbidden");
}

// GroupTrackEnded only counts from the audio authority (the host); others are ignored.
#[tokio::test(flavor = "multi_thread")]
async fn track_ended_only_from_host() {
    let s = server().await;
    let (_, a) = s.user("alice").await;
    let (_, b) = s.user("bob").await;
    let code = s
        .create(
            &a,
            serde_json::json!({ "mode": "listen_together", "track_ids": [10, 2], "preset": "party" }),
        )
        .await;
    let mut ca = s.client(&a).await;
    ca.join(&code).await;
    let mut cb = s.client(&b).await;
    let (_, st) = cb.join(&code).await;
    let first = playing_item(&st).unwrap();
    cb.send(&ClientMsg::GroupTrackEnded {
        item_id: first.clone(),
    })
    .await;
    let moved = cb
        .wait_for(Duration::from_millis(700), |m| match m {
            ServerMsg::Group { state } if playing_item(state) != Some(first.clone()) => Some(()),
            _ => None,
        })
        .await;
    assert!(moved.is_none(), "a non-host can't end the track");
    ca.send(&ClientMsg::GroupTrackEnded {
        item_id: first.clone(),
    })
    .await;
    ca.state(|s| playing_item(s) != Some(first.clone())).await;
}

// Guest passes reserve no slot, and a kicked guest can't come back with a fresh pass.
#[tokio::test(flavor = "multi_thread")]
async fn guest_passes_reserve_nothing_and_kick_bans_origin() {
    let s = server().await;
    let (_, host) = s.user("host").await;
    crate::db::set_setting(&s.st.db, "guest_join_enabled", "true")
        .await
        .unwrap();
    let code = s
        .create(
            &host,
            serde_json::json!({ "mode": "jam", "track_ids": [1] }),
        )
        .await;
    let guest_path = format!("/api/v1/group/{code}/guest");
    let pass = |name: &str| {
        let r = s
            .http
            .post(s.url(&guest_path))
            .json(&serde_json::json!({ "name": name }));
        async move {
            let r = r.send().await.unwrap();
            let st = r.status().as_u16();
            (st, r.json::<serde_json::Value>().await.unwrap())
        }
    };
    let mut passes = vec![];
    for i in 0..4 {
        let (st, v) = pass(&format!("g{i}")).await;
        assert_eq!(st, 200, "{v}");
        passes.push(v["token"].as_str().unwrap().to_string());
    }
    // Four unused passes: accounts can still join.
    for i in 0..4 {
        let (_, t) = s.user(&format!("u{i}")).await;
        let (st, v) = s
            .post(
                &format!("/api/v1/group/{code}/join"),
                &t,
                serde_json::json!({}),
            )
            .await;
        assert_eq!(st, 200, "{v}");
    }
    // Now full: a pass's socket join is refused.
    let mut g = s.client(&passes[0]).await;
    g.send(&ClientMsg::GroupJoin { code: code.clone() }).await;
    assert_eq!(g.error().await.0, "session_full");
    let (st, v) = pass("late").await;
    assert_eq!((st, v["code"].as_str()), (409, Some("session_full")));

    // Free a slot; a guest joins and is kicked; a new pass from the same client is refused.
    let mut hc = s.client(&host).await;
    hc.join(&code).await;
    hc.send(&ClientMsg::GroupKick {
        member_id: "u3".into(),
    })
    .await;
    hc.state(|s| s.members.len() == 4).await;
    let (gid, _) = g.join(&code).await;
    hc.send(&ClientMsg::GroupKick { member_id: gid }).await;
    hc.state(|s| s.members.len() == 4).await;
    let (st, v) = pass("again").await;
    assert_eq!((st, v["code"].as_str()), (403, Some("banned")), "{v}");
    let mut g2 = s.client(&passes[1]).await;
    g2.send(&ClientMsg::GroupJoin { code: code.clone() }).await;
    assert_eq!(g2.error().await.0, "banned");
}

// max_queued_per_member also holds when pending add votes execute; votes are bounded per slot.
#[tokio::test(flavor = "multi_thread")]
async fn queue_limit_applies_when_vote_executes() {
    let s = server().await;
    let (_, a) = s.user("alice").await;
    let (_, b) = s.user("bob").await;
    let (_, c) = s.user("carol").await;
    let p = perms(Permission::Vote, Permission::Vote, Permission::Vote, 1);
    let code = s
        .create(
            &a,
            serde_json::json!({ "mode": "jam", "track_ids": [1], "permissions": p }),
        )
        .await;
    let mut ca = s.client(&a).await;
    ca.join(&code).await;
    let mut cb = s.client(&b).await;
    let (bid, _) = cb.join(&code).await;
    let mut cc = s.client(&c).await;
    cc.join(&code).await;
    for t in [2, 3] {
        cb.send(&ClientMsg::GroupAdd { track_id: t }).await;
        cb.wait(|m| matches!(m, ServerMsg::GroupVote { .. }).then_some(()))
            .await;
    }
    for t in [2, 3] {
        cc.send(&ClientMsg::GroupAdd { track_id: t }).await;
        cc.wait(|m| matches!(m, ServerMsg::GroupVote { .. }).then_some(()))
            .await;
    }
    while cc.next(Duration::from_millis(300)).await.is_some() {}
    let st = s.st.hub.session(&code).unwrap().state.borrow().clone();
    let mine = st.queue.iter().filter(|i| i.added_by == bid).count();
    assert_eq!(mine, 1, "{:?}", st.queue);
}

// Majorities count connected members only, and a departed member's upvotes stop counting.
#[tokio::test(flavor = "multi_thread")]
async fn votes_count_connected_members_and_upvotes_leave_with_member() {
    let s = server().await;
    let mut tokens = vec![];
    for n in ["a", "b", "c", "d", "e"] {
        tokens.push(s.user(n).await.1);
    }
    let code = s
        .create(
            &tokens[0],
            serde_json::json!({ "mode": "jam", "track_ids": [1, 2, 3], "preset": "democratic" }),
        )
        .await;
    let mut cs = vec![];
    for t in &tokens {
        let mut c = s.client(t).await;
        c.join(&code).await;
        cs.push(c);
    }
    // e upvotes item 3, then leaves: the upvote disappears.
    let st = cs[4].state(|_| true).await;
    let item3 = st
        .queue
        .iter()
        .find(|i| i.track_id == 3)
        .unwrap()
        .item_id
        .clone();
    cs[4]
        .send(&ClientMsg::GroupUpvote {
            item_id: item3.clone(),
        })
        .await;
    cs[0]
        .state(|s| s.queue.iter().any(|i| i.item_id == item3 && i.votes == 1))
        .await;
    cs[4].send(&ClientMsg::GroupLeave).await;
    cs[0]
        .state(|s| {
            s.members.len() == 4 && s.queue.iter().any(|i| i.item_id == item3 && i.votes == 0)
        })
        .await;
    // d drops off (reconnect grace): 4 members, 3 connected, so 2 votes are a majority.
    let d = cs.remove(3);
    d.close().await;
    cs[0]
        .state(|s| s.members.iter().filter(|m| m.connected).count() == 3)
        .await;
    let first = playing_item(&s.st.hub.session(&code).unwrap().state.borrow()).unwrap();
    cs[1].send(&ClientMsg::GroupVoteSkip).await;
    let st = cs[0].state(|s| s.skip_votes == 1).await;
    assert_eq!(playing_item(&st).unwrap(), first);
    cs[2].send(&ClientMsg::GroupVoteSkip).await;
    cs[0]
        .state(|s| playing_item(s).is_some_and(|i| i != first))
        .await;
}
