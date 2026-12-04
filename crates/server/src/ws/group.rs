//! Group play session actor: owns one session's state, applies member commands after
//! permission and rate checks, schedules starts, advances tracks and persists to SQLite.
use super::ratelimit::MemberBuckets;
use super::{Clock, Event, GroupError, Hub, HubInner, MemberIdent, SessionHandle};
use mesic_core::sync::SCHEDULE_LEAD_MS;
use mesic_core::*;
use rand_core::{OsRng, RngCore};
use serde::{Deserialize, Serialize};
use sqlx::SqlitePool;
use std::collections::HashMap;
use std::sync::{Arc, Weak};
use tokio::sync::{broadcast, mpsc, oneshot, watch};

/// A disconnected member keeps their place this long (reconnects resume membership).
pub const MEMBER_GRACE_MS: i64 = 60_000;
/// State changes are written to SQLite at most this often.
const PERSIST_DEBOUNCE_MS: i64 = 300;
/// `GroupTrackEnded` is accepted this close to the end of a track with known duration.
const TRACK_END_SLACK_MS: i64 = 5_000;
const MAX_QUEUE: usize = 500;
/// Pending votes kept at once (each action kind has at most one entry per target).
const MAX_PENDING_VOTES: usize = 32;
/// Seeks stop this far before the end, so seeking can't skip a track without skip rights.
const SEEK_END_GUARD_MS: i64 = 1_000;
const AUTOPLAY_ID: &str = "autoplay";
const CODE_ALPHABET: &[u8] = b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";

type Reply<T> = oneshot::Sender<Result<T, GroupError>>;

pub(crate) enum Cmd {
    Join {
        who: MemberIdent,
        max: usize,
        reply: Reply<GroupState>,
    },
    /// A connection of `member_id` subscribed.
    Attach {
        member_id: String,
        reply: Reply<GroupState>,
    },
    /// A connection of `member_id` went away.
    Detach {
        member_id: String,
    },
    Leave {
        member_id: String,
        reply: Reply<()>,
    },
    Action {
        member_id: String,
        msg: ClientMsg,
        reply: Reply<()>,
    },
    /// `by`: the member asking (must be host); `None` = admin.
    End {
        reason: String,
        by: Option<String>,
        reply: Reply<GroupRecap>,
    },
    Snapshot {
        reply: oneshot::Sender<(GroupState, Extra)>,
    },
    Flush {
        reply: oneshot::Sender<()>,
    },
}

/// Server-only session data, persisted in `group_sessions.extra_json`.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub(crate) struct Extra {
    pub created_at_ms: i64,
    pub ends_at_ms: i64,
    pub next_item: u64,
    /// item_id -> members who upvoted it.
    pub upvoters: HashMap<String, Vec<String>>,
    pub skip_voters: Vec<String>,
    /// Items in the order they started playing.
    pub history: Vec<QueueItem>,
    pub contributors: Vec<GroupContributor>,
    /// Kicked member ids (can't rejoin).
    pub banned: Vec<String>,
    /// Guest pass origins (client hashes) of kicked guests: new passes from them are refused.
    pub banned_origins: Vec<String>,
    /// member id -> guest pass origin.
    pub origins: HashMap<String, String>,
    /// Everyone who was ever a member (recap / save-as-playlist access).
    pub ever_members: Vec<String>,
}

#[derive(Debug, Clone, PartialEq)]
enum VoteAction {
    Add { track_id: Id, by: String },
    Remove { item_id: String },
    Move { item_id: String, to_index: usize },
    Play,
    Pause,
    Seek { position_ms: i64 },
}

impl VoteAction {
    fn key(&self) -> String {
        match self {
            VoteAction::Add { track_id, .. } => format!("add:{track_id}"),
            VoteAction::Remove { item_id } => format!("remove:{item_id}"),
            VoteAction::Move { item_id, to_index } => format!("move:{item_id}:{to_index}"),
            VoteAction::Play => "play".into(),
            VoteAction::Pause => "pause".into(),
            VoteAction::Seek { position_ms } => format!("seek:{position_ms}"),
        }
    }

    /// Votes with the same slot compete: a new target replaces the pending one.
    fn slot(&self) -> String {
        match self {
            VoteAction::Move { item_id, .. } => format!("move:{item_id}"),
            VoteAction::Seek { .. } => "seek".into(),
            other => other.key(),
        }
    }
}

enum Allow {
    Direct,
    Vote,
}

fn new_code() -> String {
    let mut b = [0u8; 6];
    OsRng.fill_bytes(&mut b);
    b.iter()
        .map(|x| CODE_ALPHABET[*x as usize % CODE_ALPHABET.len()] as char)
        .collect()
}

fn json(msg: &ServerMsg) -> Arc<str> {
    serde_json::to_string(msg)
        .expect("server message serializes")
        .into()
}

async fn track_duration(db: &SqlitePool, track_id: Id) -> sqlx::Result<Option<i64>> {
    sqlx::query_scalar("SELECT duration_ms FROM tracks WHERE id = ?")
        .bind(track_id)
        .fetch_optional(db)
        .await
}

/// Track ids to play when a session's queue runs dry, never from `exclude`: a radio seeded by
/// the members' top tracks (`recommend::group_radio_ids`); if that gives nothing, random picks
/// from the members' most played and liked tracks, else from the whole library.
pub async fn autoplay_candidates(
    db: &SqlitePool,
    member_user_ids: &[Id],
    exclude: &[Id],
    limit: usize,
) -> Vec<Id> {
    if let Some(st) = crate::state::AppState::for_pool(db) {
        match crate::recommend::group_radio_ids(&st, member_user_ids, exclude, limit).await {
            Ok(ids) if !ids.is_empty() => return ids,
            Ok(_) => {}
            Err(e) => tracing::warn!("group autoplay radio: {e:?}"),
        }
    }
    random_candidates(db, member_user_ids, exclude, limit).await
}

/// Fallback for [`autoplay_candidates`].
async fn random_candidates(
    db: &SqlitePool,
    member_user_ids: &[Id],
    exclude: &[Id],
    limit: usize,
) -> Vec<Id> {
    let members = serde_json::to_string(member_user_ids).unwrap_or_else(|_| "[]".into());
    let exclude = serde_json::to_string(exclude).unwrap_or_else(|_| "[]".into());
    let taste: Vec<Id> = sqlx::query_scalar(
        "SELECT track_id FROM ( \
           SELECT track_id FROM (SELECT track_id, COUNT(*) AS c FROM plays \
             WHERE user_id IN (SELECT value FROM json_each(?1)) AND skipped = 0 \
             GROUP BY track_id ORDER BY c DESC LIMIT 100) \
           UNION SELECT track_id FROM likes WHERE user_id IN (SELECT value FROM json_each(?1))) \
         WHERE track_id NOT IN (SELECT value FROM json_each(?2)) ORDER BY RANDOM() LIMIT ?3",
    )
    .bind(&members)
    .bind(&exclude)
    .bind(limit as i64)
    .fetch_all(db)
    .await
    .unwrap_or_default();
    if !taste.is_empty() {
        return taste;
    }
    sqlx::query_scalar(
        "SELECT id FROM tracks WHERE id NOT IN (SELECT value FROM json_each(?1)) ORDER BY RANDOM() LIMIT ?2",
    )
    .bind(&exclude)
    .bind(limit as i64)
    .fetch_all(db)
    .await
    .unwrap_or_default()
}

/// Recap of a session (live or ended).
pub(crate) fn recap(st: &GroupState, x: &Extra, ended_at: i64) -> GroupRecap {
    let mut contributors: Vec<GroupContributor> = x
        .contributors
        .iter()
        .filter(|c| c.member_id != AUTOPLAY_ID)
        .cloned()
        .collect();
    contributors.sort_by_key(|c| std::cmp::Reverse(c.tracks_added));
    GroupRecap {
        code: st.code.clone(),
        tracks_played: x.history.iter().map(|i| i.track_id).collect(),
        contributors,
        started_at: x.created_at_ms / 1000,
        ended_at,
    }
}

impl Hub {
    /// Creates a session hosted by `host`, queues `track_ids` (the first starts playing).
    pub(crate) async fn create_session(
        &self,
        host: MemberIdent,
        mode: GroupMode,
        permissions: GroupPermissions,
        track_ids: &[Id],
    ) -> Result<GroupState, GroupError> {
        self.ensure_loaded().await;
        let db = self.db().clone();
        let now = self.now_ms();
        let minutes: i64 = crate::db::setting(&db, "group_max_session_minutes")
            .await
            .and_then(|v| v.parse().ok())
            .filter(|m: &i64| *m > 0)
            .unwrap_or(480);
        let mut x = Extra {
            created_at_ms: now,
            ends_at_ms: now + minutes * 60_000,
            ..Default::default()
        };
        let mut queue = Vec::new();
        for &id in track_ids.iter().take(MAX_QUEUE) {
            let dur = track_duration(&db, id)
                .await?
                .ok_or_else(|| GroupError::new("not_found", format!("Track {id} not found")))?;
            x.next_item += 1;
            queue.push(QueueItem {
                item_id: format!("i{}", x.next_item),
                track_id: id,
                added_by: host.member_id.clone(),
                added_by_name: host.name.clone(),
                votes: 0,
                duration_ms: dur,
            });
        }
        if !queue.is_empty() {
            x.contributors.push(GroupContributor {
                member_id: host.member_id.clone(),
                name: host.name.clone(),
                tracks_added: queue.len() as u32,
            });
        }
        x.ever_members.push(host.member_id.clone());
        // Unique code (in memory and in the table).
        let mut code = new_code();
        loop {
            let used: bool =
                sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM group_sessions WHERE code = ?)")
                    .bind(&code)
                    .fetch_one(&db)
                    .await?;
            if !used && self.session(&code).is_none() {
                break;
            }
            code = new_code();
        }
        let st = GroupState {
            code: code.clone(),
            mode,
            locked: false,
            members: vec![GroupMember {
                id: host.member_id.clone(),
                name: host.name.clone(),
                user_id: host.user_id,
                is_host: true,
                is_guest: false,
                joined_at: crate::db::now(),
                connected: false,
            }],
            permissions,
            now_playing: None,
            state: PlayState::Stopped,
            position_ms: 0,
            server_time_ms: now,
            queue,
            skip_votes: 0,
        };
        let mode_s = match mode {
            GroupMode::Jam => "jam",
            GroupMode::ListenTogether => "listen_together",
        };
        sqlx::query(
            "INSERT INTO group_sessions(code, host_user_id, mode, state_json, extra_json, created_at, updated_at) \
             VALUES (?, ?, ?, ?, ?, ?, ?)",
        )
        .bind(&code)
        .bind(host.user_id)
        .bind(mode_s)
        .bind(serde_json::to_string(&st).map_err(|_| GroupError::internal())?)
        .bind(serde_json::to_string(&x).map_err(|_| GroupError::internal())?)
        .bind(crate::db::now())
        .bind(crate::db::now())
        .execute(&db)
        .await?;
        let h = self.spawn_session(st, x);
        // The actor may have started the first track; return its view.
        let (st, _) = self
            .call(&code, |reply| Cmd::Snapshot { reply })
            .await
            .unwrap_or_else(|_| (h.state.borrow().clone(), Extra::default()));
        Ok(st)
    }

    pub(crate) fn spawn_session(&self, st: GroupState, x: Extra) -> SessionHandle {
        let (tx, rx) = mpsc::channel(256);
        let (events, _) = broadcast::channel(256);
        let (wtx, wrx) = watch::channel(st.clone());
        let now = self.now_ms();
        let away_since = st.members.iter().map(|m| (m.id.clone(), now)).collect();
        let handle = SessionHandle {
            tx,
            events: events.clone(),
            state: wrx,
            created_at_ms: x.created_at_ms,
            ends_at_ms: x.ends_at_ms,
        };
        self.0
            .sessions
            .lock()
            .unwrap()
            .insert(st.code.clone(), handle.clone());
        let actor = Session {
            st,
            x,
            db: self.db().clone(),
            clock: self.clock(),
            hub: Arc::downgrade(&self.0),
            events,
            watch: wtx,
            conns: HashMap::new(),
            away_since,
            buckets: HashMap::new(),
            votes: Vec::new(),
            scheduled: None,
            persist_at: None,
            ended: false,
        };
        tokio::spawn(actor.run(rx));
        handle
    }

    /// Joins (idempotent for existing members).
    pub(crate) async fn join(
        &self,
        code: &str,
        who: MemberIdent,
    ) -> Result<GroupState, GroupError> {
        let max = super::max_members(self.db()).await;
        self.call(code, |reply| Cmd::Join { who, max, reply })
            .await?
    }

    pub(crate) async fn leave(&self, code: &str, member_id: &str) -> Result<(), GroupError> {
        let member_id = member_id.to_string();
        self.call(code, |reply| Cmd::Leave { member_id, reply })
            .await?
    }

    /// (state, server-only data) of a live session, else of a stored (possibly ended) one.
    pub(crate) async fn snapshot(
        &self,
        code: &str,
    ) -> Result<(GroupState, Extra, Option<i64>), GroupError> {
        if let Ok((st, x)) = self.call(code, |reply| Cmd::Snapshot { reply }).await {
            return Ok((st, x, None));
        }
        let row: Option<(String, String, Option<i64>)> = sqlx::query_as(
            "SELECT state_json, extra_json, ended_at FROM group_sessions WHERE code = ?",
        )
        .bind(code)
        .fetch_optional(self.db())
        .await?;
        let (s, x, ended) = row.ok_or_else(GroupError::not_found)?;
        let st = serde_json::from_str(&s).map_err(|_| GroupError::internal())?;
        let x = serde_json::from_str(&x).unwrap_or_default();
        Ok((st, x, ended))
    }
}

/// Rebuilds actors for every open session stored in SQLite (members start disconnected).
pub(crate) async fn restore(hub: &Hub) -> anyhow::Result<()> {
    let rows: Vec<(String, String, String)> = sqlx::query_as(
        "SELECT code, state_json, extra_json FROM group_sessions WHERE ended_at IS NULL",
    )
    .fetch_all(hub.db())
    .await?;
    let now = hub.now_ms();
    for (code, s, x) in rows {
        let parsed: Option<(GroupState, Extra)> = serde_json::from_str(&s)
            .ok()
            .map(|st| (st, serde_json::from_str(&x).unwrap_or_default()));
        match parsed {
            Some((mut st, x)) if x.ends_at_ms > now && !st.members.is_empty() => {
                for m in &mut st.members {
                    m.connected = false;
                }
                hub.spawn_session(st, x);
            }
            _ => {
                sqlx::query("UPDATE group_sessions SET ended_at = ? WHERE code = ?")
                    .bind(crate::db::now())
                    .bind(&code)
                    .execute(hub.db())
                    .await?;
            }
        }
    }
    Ok(())
}

struct Session {
    st: GroupState,
    x: Extra,
    db: SqlitePool,
    clock: Clock,
    hub: Weak<HubInner>,
    events: broadcast::Sender<Event>,
    watch: watch::Sender<GroupState>,
    /// Live connections per member.
    conns: HashMap<String, u32>,
    /// Server ms when a member's last connection dropped (or they joined without one).
    away_since: HashMap<String, i64>,
    buckets: HashMap<String, MemberBuckets>,
    votes: Vec<(VoteAction, Vec<String>)>,
    scheduled: Option<ServerMsg>,
    persist_at: Option<i64>,
    ended: bool,
}

impl Session {
    async fn run(mut self, mut rx: mpsc::Receiver<Cmd>) {
        // A session created with tracks (or restored while stopped with a queue) starts playing.
        if self.st.now_playing.is_none() && !self.st.queue.is_empty() {
            self.advance().await;
        }
        self.watch.send_replace(self.st.clone());
        while !self.ended {
            let wake = self.next_deadline();
            tokio::select! {
                cmd = rx.recv() => match cmd {
                    Some(cmd) => self.handle(cmd).await,
                    None => break,
                },
                _ = tokio::time::sleep_until(self.clock.instant_at(wake.unwrap_or(i64::MAX / 4))), if wake.is_some() => {
                    self.tick().await;
                }
            }
        }
        if !self.ended && self.persist_at.is_some() {
            self.persist(false).await;
        }
    }

    fn now(&self) -> i64 {
        self.clock.now_ms()
    }

    fn next_deadline(&self) -> Option<i64> {
        let mut d = vec![self.x.ends_at_ms];
        d.extend(self.persist_at);
        d.extend(self.track_end_at());
        d.extend(self.away_since.values().map(|t| t + MEMBER_GRACE_MS));
        d.into_iter().min()
    }

    fn track_end_at(&self) -> Option<i64> {
        let item = self.st.now_playing.as_ref()?;
        (self.st.state == PlayState::Playing && item.duration_ms > 0)
            .then(|| self.st.server_time_ms + (item.duration_ms - self.st.position_ms).max(0))
    }

    async fn tick(&mut self) {
        let now = self.now();
        if now >= self.x.ends_at_ms {
            self.end("max_length").await;
            return;
        }
        let expired: Vec<String> = self
            .away_since
            .iter()
            .filter(|(_, t)| now >= *t + MEMBER_GRACE_MS)
            .map(|(m, _)| m.clone())
            .collect();
        for m in expired {
            self.remove_member(&m, "timeout").await;
            if self.ended {
                return;
            }
        }
        if self.track_end_at().is_some_and(|t| now >= t) {
            self.advance().await;
        }
        if self.persist_at.is_some_and(|t| now >= t) {
            self.persist(false).await;
        }
    }

    async fn handle(&mut self, cmd: Cmd) {
        match cmd {
            Cmd::Join { who, max, reply } => {
                let r = self.join(who, max);
                let _ = reply.send(r);
            }
            Cmd::Attach { member_id, reply } => {
                if self.member(&member_id).is_none() {
                    let _ = reply.send(Err(GroupError::new(
                        "not_member",
                        "Not a member of this session",
                    )));
                    return;
                }
                *self.conns.entry(member_id.clone()).or_default() += 1;
                self.away_since.remove(&member_id);
                self.set_connected(&member_id, true);
                self.publish();
                let _ = reply.send(Ok(self.st.clone()));
            }
            Cmd::Detach { member_id } => {
                if self.member(&member_id).is_none() {
                    self.conns.remove(&member_id);
                    return;
                }
                let n = self.conns.entry(member_id.clone()).or_default();
                *n = n.saturating_sub(1);
                if *n == 0 {
                    self.conns.remove(&member_id);
                    self.away_since.insert(member_id.clone(), self.now());
                    self.set_connected(&member_id, false);
                    self.publish();
                }
            }
            Cmd::Leave { member_id, reply } => {
                if self.member(&member_id).is_none() {
                    let _ = reply.send(Err(GroupError::new(
                        "not_member",
                        "Not a member of this session",
                    )));
                    return;
                }
                self.remove_member(&member_id, "left").await;
                let _ = reply.send(Ok(()));
            }
            Cmd::Action {
                member_id,
                msg,
                reply,
            } => {
                let r = self.action(&member_id, msg).await;
                let _ = reply.send(r);
            }
            Cmd::End { reason, by, reply } => {
                if let Some(by) = by {
                    if !self.member(&by).is_some_and(|m| m.is_host) {
                        let _ = reply.send(Err(GroupError::forbidden(
                            "Only the host can end the session",
                        )));
                        return;
                    }
                }
                let r = self.end(&reason).await;
                let _ = reply.send(Ok(r));
            }
            Cmd::Snapshot { reply } => {
                self.reanchor();
                let _ = reply.send((self.st.clone(), self.x.clone()));
            }
            Cmd::Flush { reply } => {
                self.reanchor();
                self.persist(false).await;
                let _ = reply.send(());
            }
        }
    }

    fn member(&self, id: &str) -> Option<&GroupMember> {
        self.st.members.iter().find(|m| m.id == id)
    }

    fn set_connected(&mut self, id: &str, connected: bool) {
        if let Some(m) = self.st.members.iter_mut().find(|m| m.id == id) {
            m.connected = connected;
        }
    }

    fn join(&mut self, who: MemberIdent, max: usize) -> Result<GroupState, GroupError> {
        if self.x.banned.contains(&who.member_id)
            || who
                .origin
                .as_ref()
                .is_some_and(|o| self.x.banned_origins.contains(o))
        {
            return Err(GroupError::new(
                "banned",
                "You were removed from this session",
            ));
        }
        if let Some(m) = self.st.members.iter_mut().find(|m| m.id == who.member_id) {
            m.name = who.name;
            return Ok(self.st.clone());
        }
        if self.st.locked {
            return Err(GroupError::new("session_locked", "Session is locked"));
        }
        // The hard limit is enforced here, inside the actor, so concurrent joins can't race past it.
        if self.st.members.len() >= max.min(GROUP_MAX_MEMBERS) {
            return Err(GroupError::full());
        }
        let has_host = self.st.members.iter().any(|m| m.is_host);
        self.st.members.push(GroupMember {
            id: who.member_id.clone(),
            name: who.name,
            user_id: who.user_id,
            is_host: !has_host && !who.guest,
            is_guest: who.guest,
            joined_at: crate::db::now(),
            connected: false,
        });
        self.away_since.insert(who.member_id.clone(), self.now());
        if let Some(o) = who.origin {
            self.x.origins.insert(who.member_id.clone(), o);
        }
        if !self.x.ever_members.contains(&who.member_id) {
            self.x.ever_members.push(who.member_id);
        }
        self.publish();
        Ok(self.st.clone())
    }

    /// Removes a member (leave, kick, grace timeout); hands host to the oldest account member.
    async fn remove_member(&mut self, id: &str, reason: &str) {
        let Some(pos) = self.st.members.iter().position(|m| m.id == id) else {
            return;
        };
        let m = self.st.members.remove(pos);
        self.conns.remove(id);
        self.away_since.remove(id);
        self.buckets.remove(id);
        self.x.skip_voters.retain(|v| v != id);
        for (_, voters) in &mut self.votes {
            voters.retain(|v| v != id);
        }
        // A departed member's upvotes stop counting.
        let mut upvotes_changed = false;
        for voters in self.x.upvoters.values_mut() {
            let before = voters.len();
            voters.retain(|v| v != id);
            upvotes_changed |= voters.len() != before;
        }
        if upvotes_changed {
            for i in &mut self.st.queue {
                i.votes = self
                    .x
                    .upvoters
                    .get(&i.item_id)
                    .map_or(0, |v| v.len() as u32);
            }
            self.st.queue.sort_by_key(|i| std::cmp::Reverse(i.votes));
        }
        self.send(
            Some(id),
            &ServerMsg::GroupEnded {
                reason: reason.into(),
            },
            true,
        );
        if m.is_host {
            // Members are kept in join order: the first account member is the oldest.
            if let Some(next) = self.st.members.iter_mut().find(|m| !m.is_guest) {
                next.is_host = true;
            }
        }
        if self.st.members.is_empty() {
            self.end("empty").await;
            return;
        }
        if !self.st.members.iter().any(|m| m.is_host) {
            self.end("host_left").await;
            return;
        }
        self.check_votes().await;
        self.publish();
    }

    async fn end(&mut self, reason: &str) -> GroupRecap {
        let recap = recap(&self.st, &self.x, crate::db::now());
        self.reanchor();
        self.send(
            None,
            &ServerMsg::GroupRecap {
                recap: recap.clone(),
            },
            false,
        );
        self.send(
            None,
            &ServerMsg::GroupEnded {
                reason: reason.into(),
            },
            true,
        );
        self.ended = true;
        self.persist(true).await;
        if let Some(hub) = self.hub.upgrade() {
            hub.sessions.lock().unwrap().remove(&self.st.code);
        }
        recap
    }

    fn rate(&mut self, member_id: &str, msg: &ClientMsg) -> Result<(), GroupError> {
        let b = self.buckets.entry(member_id.to_string()).or_default();
        let ok = match msg {
            ClientMsg::GroupReact { .. } => b.reactions.take(),
            ClientMsg::GroupChat { .. } => b.chat.take(),
            _ => b.actions.take(),
        };
        if ok {
            Ok(())
        } else {
            Err(GroupError::new("rate_limited", "Slow down"))
        }
    }

    /// Whether `m` may act under permission `p`. `guest_ok`: allowed for guests without control rights.
    fn allow(&self, m: &GroupMember, p: Permission, guest_ok: bool) -> Result<Allow, GroupError> {
        if m.is_host {
            return Ok(Allow::Direct);
        }
        if m.is_guest && !guest_ok && !self.st.permissions.guests_can_control {
            return Err(GroupError::forbidden(
                "Guests can't do that in this session",
            ));
        }
        match p {
            Permission::HostOnly => Err(GroupError::forbidden("Only the host can do that")),
            Permission::Everyone => Ok(Allow::Direct),
            Permission::Vote => Ok(Allow::Vote),
        }
    }

    fn host_only(m: &GroupMember) -> Result<(), GroupError> {
        if m.is_host {
            Ok(())
        } else {
            Err(GroupError::forbidden("Only the host can do that"))
        }
    }

    /// Votes needed for a majority (strictly more than half of the connected members:
    /// members in their reconnect grace period can't vote, so they don't count).
    fn needed(&self) -> u32 {
        let connected = self.st.members.iter().filter(|m| m.connected).count();
        (connected / 2 + 1) as u32
    }

    async fn action(&mut self, member_id: &str, msg: ClientMsg) -> Result<(), GroupError> {
        let m = self
            .member(member_id)
            .cloned()
            .ok_or_else(|| GroupError::new("not_member", "Not a member of this session"))?;
        self.rate(member_id, &msg)?;
        let perms = self.st.permissions.clone();
        match msg {
            ClientMsg::GroupAdd { track_id } => {
                let allow = self.allow(&m, perms.add, true)?;
                self.check_can_add(&m, track_id).await?;
                match allow {
                    Allow::Direct => self.add(&m.id, track_id).await,
                    Allow::Vote => {
                        self.vote(
                            &m.id,
                            VoteAction::Add {
                                track_id,
                                by: m.id.clone(),
                            },
                        )
                        .await
                    }
                }
            }
            ClientMsg::GroupRemove { item_id } => {
                let item = self
                    .st
                    .queue
                    .iter()
                    .find(|i| i.item_id == item_id)
                    .ok_or_else(|| GroupError::new("not_found", "No such queue item"))?;
                let own = item.added_by == m.id;
                match if own {
                    Allow::Direct
                } else {
                    self.allow(&m, perms.reorder, false)?
                } {
                    Allow::Direct => {
                        self.exec(VoteAction::Remove { item_id }).await;
                        Ok(())
                    }
                    Allow::Vote => self.vote(&m.id, VoteAction::Remove { item_id }).await,
                }
            }
            ClientMsg::GroupMove { item_id, to_index } => {
                if !self.st.queue.iter().any(|i| i.item_id == item_id) {
                    return Err(GroupError::new("not_found", "No such queue item"));
                }
                let a = VoteAction::Move { item_id, to_index };
                match self.allow(&m, perms.reorder, false)? {
                    Allow::Direct => {
                        self.exec(a).await;
                        Ok(())
                    }
                    Allow::Vote => self.vote(&m.id, a).await,
                }
            }
            ClientMsg::GroupUpvote { item_id } => {
                if !self.st.queue.iter().any(|i| i.item_id == item_id) {
                    return Err(GroupError::new("not_found", "No such queue item"));
                }
                let voters = self.x.upvoters.entry(item_id.clone()).or_default();
                if let Some(p) = voters.iter().position(|v| *v == m.id) {
                    voters.remove(p);
                } else {
                    voters.push(m.id.clone());
                }
                let n = voters.len() as u32;
                if let Some(i) = self.st.queue.iter_mut().find(|i| i.item_id == item_id) {
                    i.votes = n;
                }
                self.st.queue.sort_by_key(|i| std::cmp::Reverse(i.votes));
                self.publish();
                Ok(())
            }
            ClientMsg::GroupVoteSkip => {
                if self.st.now_playing.is_none() {
                    return Err(GroupError::bad("Nothing is playing"));
                }
                if perms.skip == Permission::HostOnly && !m.is_host {
                    return Err(GroupError::forbidden("Only the host can skip"));
                }
                if m.is_host {
                    self.advance().await;
                    return Ok(());
                }
                if !self.x.skip_voters.contains(&m.id) {
                    self.x.skip_voters.push(m.id.clone());
                }
                self.check_votes().await;
                self.publish();
                Ok(())
            }
            ClientMsg::GroupNext => {
                if self.st.now_playing.is_none() && self.st.queue.is_empty() {
                    return Err(GroupError::bad("Nothing to skip"));
                }
                match self.allow(&m, perms.skip, false)? {
                    Allow::Direct => {
                        self.advance().await;
                        Ok(())
                    }
                    Allow::Vote => {
                        if !self.x.skip_voters.contains(&m.id) {
                            self.x.skip_voters.push(m.id.clone());
                        }
                        self.check_votes().await;
                        self.publish();
                        Ok(())
                    }
                }
            }
            ClientMsg::GroupPlay => self.gated(&m, perms.play_pause, VoteAction::Play).await,
            ClientMsg::GroupPause => self.gated(&m, perms.play_pause, VoteAction::Pause).await,
            ClientMsg::GroupSeek { position_ms } => {
                if position_ms < 0 {
                    return Err(GroupError::bad("Invalid position"));
                }
                self.gated(&m, perms.play_pause, VoteAction::Seek { position_ms })
                    .await
            }
            ClientMsg::GroupTrackEnded { item_id } => {
                // Track ends come from the server's own timer. A client report is only taken
                // from the session's audio authority: the host in a Jam (its device plays out
                // loud), or the host for a track of unknown length (no timer to run).
                let now = self.now();
                let ends = match &self.st.now_playing {
                    Some(i) if i.item_id == item_id && m.is_host => {
                        if i.duration_ms == 0 {
                            true
                        } else {
                            self.st.mode == GroupMode::Jam
                                && self.st.position_at(now) >= i.duration_ms - TRACK_END_SLACK_MS
                        }
                    }
                    _ => false,
                };
                if ends {
                    self.advance().await;
                }
                Ok(())
            }
            ClientMsg::GroupReact { emoji } => {
                let emoji = emoji.trim();
                if emoji.is_empty()
                    || emoji.chars().count() > 8
                    || emoji.chars().any(char::is_control)
                {
                    return Err(GroupError::bad("Invalid reaction"));
                }
                self.send(
                    None,
                    &ServerMsg::GroupReaction {
                        member_id: m.id.clone(),
                        emoji: emoji.to_string(),
                    },
                    false,
                );
                Ok(())
            }
            ClientMsg::GroupChat { text } => {
                let text = text.trim();
                if text.is_empty() || text.chars().count() > 500 {
                    return Err(GroupError::bad("Message must be 1-500 characters"));
                }
                let text: String = text
                    .chars()
                    .filter(|c| !c.is_control() || *c == '\n')
                    .collect();
                self.send(
                    None,
                    &ServerMsg::GroupChat {
                        member_id: m.id.clone(),
                        name: m.name.clone(),
                        text,
                        at: self.now(),
                    },
                    false,
                );
                Ok(())
            }
            ClientMsg::GroupKick { member_id: target } => {
                Self::host_only(&m)?;
                if target == m.id {
                    return Err(GroupError::bad("You can't kick yourself"));
                }
                if self.member(&target).is_none() {
                    return Err(GroupError::new("not_found", "No such member"));
                }
                self.x.banned.push(target.clone());
                if let Some(o) = self.x.origins.get(&target).cloned() {
                    if !self.x.banned_origins.contains(&o) {
                        self.x.banned_origins.push(o);
                    }
                }
                self.remove_member(&target, "kicked").await;
                Ok(())
            }
            ClientMsg::GroupLock { locked } => {
                Self::host_only(&m)?;
                self.st.locked = locked;
                self.publish();
                Ok(())
            }
            ClientMsg::GroupSetPermissions { permissions } => {
                Self::host_only(&m)?;
                if permissions.max_queued_per_member > 100 {
                    return Err(GroupError::bad("max_queued_per_member must be at most 100"));
                }
                self.st.permissions = permissions;
                self.publish();
                Ok(())
            }
            ClientMsg::GroupPassHost { member_id: target } => {
                Self::host_only(&m)?;
                match self.member(&target) {
                    None => return Err(GroupError::new("not_found", "No such member")),
                    Some(t) if t.is_guest => {
                        return Err(GroupError::forbidden("Guests can't be host"))
                    }
                    _ => {}
                }
                for x in &mut self.st.members {
                    x.is_host = x.id == target;
                }
                self.publish();
                Ok(())
            }
            ClientMsg::GroupEnd => {
                Self::host_only(&m)?;
                self.end("ended_by_host").await;
                Ok(())
            }
            _ => Err(GroupError::bad("Not a group action")),
        }
    }

    async fn gated(
        &mut self,
        m: &GroupMember,
        p: Permission,
        a: VoteAction,
    ) -> Result<(), GroupError> {
        match self.allow(m, p, false)? {
            Allow::Direct => {
                self.exec(a).await;
                Ok(())
            }
            Allow::Vote => self.vote(&m.id, a).await,
        }
    }

    /// Queue size and per-member limits for an add by `m` (checked again when a vote executes).
    fn check_queue_limits(&self, m: &GroupMember) -> Result<(), GroupError> {
        if self.st.queue.len() >= MAX_QUEUE {
            return Err(GroupError::new("queue_full", "The queue is full"));
        }
        let max = self.st.permissions.max_queued_per_member;
        if max > 0 && !m.is_host {
            let mine = self.st.queue.iter().filter(|i| i.added_by == m.id).count() as u32;
            if mine >= max {
                return Err(GroupError::new(
                    "queue_limit",
                    format!("You can have at most {max} tracks queued"),
                ));
            }
        }
        Ok(())
    }

    async fn check_can_add(&self, m: &GroupMember, track_id: Id) -> Result<(), GroupError> {
        self.check_queue_limits(m)?;
        if track_duration(&self.db, track_id).await?.is_none() {
            return Err(GroupError::new("not_found", "Track not found"));
        }
        Ok(())
    }

    async fn vote(&mut self, member_id: &str, a: VoteAction) -> Result<(), GroupError> {
        let key = a.key();
        let slot = a.slot();
        let idx = match self.votes.iter().position(|(v, _)| v.slot() == slot) {
            Some(i) => {
                if self.votes[i].0.key() != key {
                    // Another target for the same slot (e.g. a new seek position) replaces it.
                    self.votes[i] = (a, Vec::new());
                }
                i
            }
            None => {
                if self.votes.len() >= MAX_PENDING_VOTES {
                    return Err(GroupError::new(
                        "too_many_votes",
                        "Too many votes are pending; wait for some to pass",
                    ));
                }
                self.votes.push((a, Vec::new()));
                self.votes.len() - 1
            }
        };
        let voters = &mut self.votes[idx].1;
        if !voters.iter().any(|v| v == member_id) {
            voters.push(member_id.to_string());
        }
        let n = voters.len() as u32;
        self.send(
            None,
            &ServerMsg::GroupVote {
                action: key,
                votes: n,
                needed: self.needed(),
            },
            false,
        );
        self.check_votes().await;
        Ok(())
    }

    /// Executes votes that reached a majority (also after members leave).
    async fn check_votes(&mut self) {
        let needed = self.needed();
        self.st.skip_votes = self.x.skip_voters.len() as u32;
        if self.st.now_playing.is_some() && self.st.skip_votes >= needed {
            self.advance().await;
        }
        while let Some(i) = self
            .votes
            .iter()
            .position(|(_, v)| v.len() as u32 >= needed)
        {
            let (a, _) = self.votes.remove(i);
            self.exec(a).await;
        }
    }

    async fn exec(&mut self, a: VoteAction) {
        let now = self.now();
        match a {
            VoteAction::Add { track_id, by } => {
                // Limits may have been reached while the vote was pending.
                let allowed = self
                    .member(&by)
                    .is_some_and(|m| self.check_queue_limits(m).is_ok());
                if allowed {
                    let _ = self.add(&by, track_id).await;
                }
                return;
            }
            VoteAction::Remove { item_id } => {
                self.st.queue.retain(|i| i.item_id != item_id);
                self.x.upvoters.remove(&item_id);
            }
            VoteAction::Move { item_id, to_index } => {
                if let Some(p) = self.st.queue.iter().position(|i| i.item_id == item_id) {
                    let it = self.st.queue.remove(p);
                    let to = to_index.min(self.st.queue.len());
                    self.st.queue.insert(to, it);
                }
            }
            VoteAction::Play => {
                if self.st.now_playing.is_none() {
                    self.advance().await;
                    return;
                }
                if self.st.state != PlayState::Playing {
                    let pos = self.st.position_ms;
                    self.schedule_play(pos);
                }
            }
            VoteAction::Pause => {
                if self.st.state == PlayState::Playing {
                    self.st.position_ms = self.st.position_at(now);
                    self.st.server_time_ms = now;
                    self.st.state = PlayState::Paused;
                }
            }
            VoteAction::Seek { position_ms } => {
                let Some(item) = &self.st.now_playing else {
                    return;
                };
                // Never at (or past) the end: that would skip the track.
                let pos = if item.duration_ms > 0 {
                    position_ms.min((item.duration_ms - SEEK_END_GUARD_MS).max(0))
                } else {
                    position_ms
                };
                if self.st.state == PlayState::Playing {
                    self.schedule_play(pos);
                } else {
                    self.st.position_ms = pos;
                    self.st.server_time_ms = now;
                }
            }
        }
        self.publish();
    }

    /// Adds a track for member `by` (rights and limits already checked).
    async fn add(&mut self, by: &str, track_id: Id) -> Result<(), GroupError> {
        let dur = track_duration(&self.db, track_id)
            .await?
            .ok_or_else(|| GroupError::new("not_found", "Track not found"))?;
        let name = self
            .member(by)
            .map(|m| m.name.clone())
            .ok_or_else(|| GroupError::new("not_member", "Not a member of this session"))?;
        self.x.next_item += 1;
        let item = QueueItem {
            item_id: format!("i{}", self.x.next_item),
            track_id,
            added_by: by.to_string(),
            added_by_name: name.clone(),
            votes: 0,
            duration_ms: dur,
        };
        match self.x.contributors.iter_mut().find(|c| c.member_id == by) {
            Some(c) => {
                c.tracks_added += 1;
                c.name = name;
            }
            None => self.x.contributors.push(GroupContributor {
                member_id: by.to_string(),
                name,
                tracks_added: 1,
            }),
        }
        let at = if self.st.permissions.fair_queue {
            fair_index(&self.st.queue, by)
        } else {
            self.st.queue.len()
        };
        self.st.queue.insert(at, item);
        self.st.queue.sort_by_key(|i| std::cmp::Reverse(i.votes));
        if self.st.now_playing.is_none() && self.st.state == PlayState::Stopped {
            self.advance().await;
        } else {
            self.publish();
        }
        Ok(())
    }

    /// Starts the next queued item (or an autoplay pick) ~500 ms from now.
    async fn advance(&mut self) {
        self.x.skip_voters.clear();
        self.st.skip_votes = 0;
        self.votes.clear();
        let next = if self.st.queue.is_empty() {
            self.autoplay_item().await
        } else {
            Some(self.st.queue.remove(0))
        };
        match next {
            Some(item) => {
                self.x.upvoters.remove(&item.item_id);
                self.x.history.push(item.clone());
                self.st.now_playing = Some(item);
                self.schedule_play(0);
            }
            None => {
                self.st.now_playing = None;
                self.st.state = PlayState::Stopped;
                self.st.position_ms = 0;
                self.st.server_time_ms = self.now();
            }
        }
        self.publish();
    }

    async fn autoplay_item(&mut self) -> Option<QueueItem> {
        let users: Vec<Id> = self.st.members.iter().filter_map(|m| m.user_id).collect();
        let exclude: Vec<Id> = self
            .x
            .history
            .iter()
            .rev()
            .take(50)
            .map(|i| i.track_id)
            .collect();
        let id = *autoplay_candidates(&self.db, &users, &exclude, 1)
            .await
            .first()?;
        let dur = track_duration(&self.db, id).await.ok().flatten()?;
        self.x.next_item += 1;
        Some(QueueItem {
            item_id: format!("i{}", self.x.next_item),
            track_id: id,
            added_by: AUTOPLAY_ID.into(),
            added_by_name: "Autoplay".into(),
            votes: 0,
            duration_ms: dur,
        })
    }

    /// Plays the current item from `pos` at server time now + 500 ms.
    fn schedule_play(&mut self, pos: i64) {
        let at = self.now() + SCHEDULE_LEAD_MS;
        self.st.state = PlayState::Playing;
        self.st.position_ms = pos;
        self.st.server_time_ms = at;
        if let Some(item) = &self.st.now_playing {
            self.scheduled = Some(ServerMsg::GroupScheduled {
                track_id: item.track_id,
                position_ms: pos,
                at_server_ms: at,
            });
        }
    }

    /// Moves the playing anchor to now (so `position_ms` is current); keeps future schedules.
    fn reanchor(&mut self) {
        let now = self.now();
        if self.st.state == PlayState::Playing && now > self.st.server_time_ms {
            self.st.position_ms = self.st.position_at(now);
            self.st.server_time_ms = now;
        }
    }

    fn send(&self, to: Option<&str>, msg: &ServerMsg, closes: bool) {
        let _ = self.events.send(Event {
            to: to.map(String::from),
            json: json(msg),
            closes,
        });
    }

    /// Broadcasts the state (and a pending scheduled start) and marks it for persistence.
    fn publish(&mut self) {
        self.reanchor();
        self.watch.send_replace(self.st.clone());
        self.send(
            None,
            &ServerMsg::Group {
                state: self.st.clone(),
            },
            false,
        );
        if let Some(s) = self.scheduled.take() {
            self.send(None, &s, false);
        }
        if self.persist_at.is_none() {
            self.persist_at = Some(self.now() + PERSIST_DEBOUNCE_MS);
        }
    }

    async fn persist(&mut self, ended: bool) {
        self.persist_at = None;
        let host = self
            .st
            .members
            .iter()
            .find(|m| m.is_host)
            .and_then(|m| m.user_id);
        let (Ok(st), Ok(x)) = (
            serde_json::to_string(&self.st),
            serde_json::to_string(&self.x),
        ) else {
            return;
        };
        let now = crate::db::now();
        let r = sqlx::query(
            "UPDATE group_sessions SET state_json = ?, extra_json = ?, \
             host_user_id = COALESCE((SELECT id FROM users WHERE id = ?), host_user_id), updated_at = ?, \
             ended_at = CASE WHEN ? THEN ? ELSE ended_at END WHERE code = ?",
        )
        .bind(st)
        .bind(x)
        .bind(host)
        .bind(now)
        .bind(ended)
        .bind(now)
        .bind(&self.st.code)
        .execute(&self.db)
        .await;
        if let Err(e) = r {
            tracing::warn!("persisting group session {}: {e}", self.st.code);
        }
    }
}

/// Round-robin position for a new item by `adder`: after the last item whose per-adder round
/// is not later than the new item's round.
fn fair_index(queue: &[QueueItem], adder: &str) -> usize {
    let round = queue.iter().filter(|i| i.added_by == adder).count();
    let mut seen: HashMap<&str, usize> = HashMap::new();
    let mut pos = 0;
    for (idx, it) in queue.iter().enumerate() {
        let c = seen.entry(it.added_by.as_str()).or_insert(0);
        if *c <= round {
            pos = idx + 1;
        }
        *c += 1;
    }
    pos
}

#[cfg(test)]
mod tests {
    use super::*;

    fn item(by: &str, n: u32) -> QueueItem {
        QueueItem {
            item_id: format!("{by}{n}"),
            track_id: 1,
            added_by: by.into(),
            added_by_name: by.into(),
            votes: 0,
            duration_ms: 0,
        }
    }

    #[test]
    fn fair_queue_round_robin() {
        let mut q = vec![];
        for (by, n) in [("a", 0), ("a", 1), ("a", 2), ("b", 0), ("c", 0), ("b", 1)] {
            let at = fair_index(&q, by);
            q.insert(at, item(by, n));
        }
        let ids: Vec<&str> = q.iter().map(|i| i.item_id.as_str()).collect();
        assert_eq!(ids, ["a0", "b0", "c0", "a1", "b1", "a2"]);
    }

    #[test]
    fn codes_are_six_unambiguous_chars() {
        let c = new_code();
        assert_eq!(c.len(), 6);
        assert!(c.bytes().all(|b| CODE_ALPHABET.contains(&b)));
    }
}
