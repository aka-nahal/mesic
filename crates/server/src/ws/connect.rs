//! Connect: per-user registry of connected devices, playback state (memory + throttled
//! writes to `playback_state`), remote commands and playback transfer.
use super::{GroupError, Hub};
use axum::extract::ws::Message;
use mesic_core::*;
use std::collections::HashMap;
use std::time::{Duration, Instant};
use tokio::sync::mpsc;

/// Playback state is written to SQLite at most this often per user.
const PERSIST_EVERY: Duration = Duration::from_secs(5);
/// Client timestamps further than this from server time are replaced by server time.
const MAX_CLOCK_SKEW_MS: i64 = 5_000;

pub(crate) struct Device {
    name: String,
    platform: String,
    conn_id: u64,
    tx: mpsc::Sender<Message>,
}

#[derive(Default)]
pub(crate) struct UserDevices {
    devices: HashMap<String, Device>,
    playback: Option<PlaybackState>,
    last_write: Option<Instant>,
    flush_pending: bool,
}

impl UserDevices {
    fn infos(&self) -> Vec<DeviceInfo> {
        let active = self.playback.as_ref().and_then(|p| p.device_id.as_deref());
        let mut v: Vec<DeviceInfo> = self
            .devices
            .iter()
            .map(|(id, d)| DeviceInfo {
                id: id.clone(),
                name: d.name.clone(),
                platform: d.platform.clone(),
                active: active == Some(id.as_str()),
            })
            .collect();
        v.sort_by(|a, b| a.name.cmp(&b.name).then(a.id.cmp(&b.id)));
        v
    }

    fn send(&self, device: &str, msg: &ServerMsg) -> bool {
        match self.devices.get(device) {
            Some(d) => {
                let _ = d.tx.try_send(text(msg));
                true
            }
            None => false,
        }
    }

    fn send_all(&self, msg: &ServerMsg) {
        let m = text(msg);
        for d in self.devices.values() {
            let _ = d.tx.try_send(m.clone());
        }
    }

    fn send_devices(&self) {
        self.send_all(&ServerMsg::Devices {
            devices: self.infos(),
        });
    }
}

pub(crate) fn text(msg: &ServerMsg) -> Message {
    Message::Text(
        serde_json::to_string(msg)
            .expect("server message serializes")
            .into(),
    )
}

fn validate_command(c: &RemoteCommand) -> Result<(), GroupError> {
    let ok = match c {
        RemoteCommand::Play { position_ms, .. } => position_ms.is_none_or(|p| p >= 0),
        RemoteCommand::Seek { position_ms } => *position_ms >= 0,
        RemoteCommand::Volume { volume } => (0.0..=1.0).contains(volume),
        _ => true,
    };
    if ok {
        Ok(())
    } else {
        Err(GroupError::bad("Invalid command"))
    }
}

impl Hub {
    /// Registers a device connection; returns the stored playback state to resume from.
    pub(crate) async fn device_hello(
        &self,
        user_id: Id,
        device_id: &str,
        name: &str,
        platform: &str,
        conn_id: u64,
        tx: mpsc::Sender<Message>,
    ) -> Option<PlaybackState> {
        let loaded = self.0.users.lock().unwrap().contains_key(&user_id);
        let stored = if loaded {
            None
        } else {
            sqlx::query_scalar::<_, String>(
                "SELECT state_json FROM playback_state WHERE user_id = ?",
            )
            .bind(user_id)
            .fetch_optional(self.db())
            .await
            .ok()
            .flatten()
            .and_then(|s| serde_json::from_str::<PlaybackState>(&s).ok())
        };
        let _ = sqlx::query(
            "UPDATE devices SET last_seen = ?, platform = ? WHERE id = ? AND user_id = ?",
        )
        .bind(crate::db::now())
        .bind(platform)
        .bind(device_id)
        .bind(user_id)
        .execute(self.db())
        .await;
        let mut users = self.0.users.lock().unwrap();
        let u = users.entry(user_id).or_default();
        if u.playback.is_none() {
            u.playback = stored;
        }
        u.devices.insert(
            device_id.to_string(),
            Device {
                name: name.to_string(),
                platform: platform.to_string(),
                conn_id,
                tx,
            },
        );
        u.send_devices();
        u.playback.clone()
    }

    /// Unregisters a device connection (only if it is still the current one for that id).
    /// When the device that was playing goes away (bye or dropped link), the playback stops
    /// there: it is kept paused at the position it had reached, so the user no longer counts
    /// as listening and another device can resume from that point.
    pub(crate) fn device_bye(&self, user_id: Id, device_id: &str, conn_id: u64) {
        let now = self.now_ms();
        let mut stopped = false;
        {
            let mut users = self.0.users.lock().unwrap();
            let Some(u) = users.get_mut(&user_id) else {
                return;
            };
            if u.devices
                .get(device_id)
                .is_some_and(|d| d.conn_id == conn_id)
            {
                u.devices.remove(device_id);
                if let Some(p) = u.playback.as_mut().filter(|p| {
                    p.state == PlayState::Playing && p.device_id.as_deref() == Some(device_id)
                }) {
                    p.position_ms = p.position_at(now);
                    p.server_time_ms = now;
                    p.state = PlayState::Paused;
                    let st = p.clone();
                    u.send_all(&ServerMsg::Playback { state: st });
                    stopped = true;
                }
                u.send_devices();
            }
            if u.devices.is_empty() && !u.flush_pending {
                // Keep nothing in memory for offline users; the state is in SQLite.
                let playback = users.remove(&user_id).and_then(|u| u.playback);
                if let Some(p) = playback {
                    let db = self.db().clone();
                    tokio::spawn(async move { write_playback(&db, user_id, &p).await });
                }
                return;
            }
        }
        if stopped {
            self.schedule_playback_write(user_id);
        }
    }

    /// Sends `msg` to every connected device of a user (nothing when offline).
    pub fn send_to_user(&self, user_id: Id, msg: &ServerMsg) {
        if let Some(u) = self.0.users.lock().unwrap().get(&user_id) {
            u.send_all(msg);
        }
    }

    /// Connected devices of a user.
    pub fn devices(&self, user_id: Id) -> Vec<DeviceInfo> {
        self.0
            .users
            .lock()
            .unwrap()
            .get(&user_id)
            .map(UserDevices::infos)
            .unwrap_or_default()
    }

    /// Stores the playback reported by `from` (one of the user's devices) and shares it.
    pub(crate) fn update_playback(
        &self,
        user_id: Id,
        from: &str,
        mut st: PlaybackState,
    ) -> Result<(), GroupError> {
        if st.position_ms < 0 || !(0.0..=1.0).contains(&st.volume) || st.queue.len() > 10_000 {
            return Err(GroupError::bad("Invalid playback state"));
        }
        let now = self.now_ms();
        if (st.server_time_ms - now).abs() > MAX_CLOCK_SKEW_MS {
            st.server_time_ms = now;
        }
        st.device_id = Some(from.to_string());
        {
            let mut users = self.0.users.lock().unwrap();
            let u = users.entry(user_id).or_default();
            let active_changed =
                u.playback.as_ref().and_then(|p| p.device_id.as_deref()) != Some(from);
            u.playback = Some(st.clone());
            let msg = text(&ServerMsg::Playback { state: st });
            for (id, d) in &u.devices {
                if id != from {
                    let _ = d.tx.try_send(msg.clone());
                }
            }
            if active_changed {
                u.send_devices();
            }
        }
        self.schedule_playback_write(user_id);
        Ok(())
    }

    /// Forwards a remote command to another connected device of the same user.
    pub(crate) fn command(
        &self,
        user_id: Id,
        from: &str,
        target: &str,
        command: RemoteCommand,
    ) -> Result<(), GroupError> {
        validate_command(&command)?;
        let users = self.0.users.lock().unwrap();
        let sent = users.get(&user_id).is_some_and(|u| {
            u.send(
                target,
                &ServerMsg::Command {
                    from_device: from.to_string(),
                    command,
                },
            )
        });
        if sent {
            Ok(())
        } else {
            Err(GroupError::new(
                "device_not_found",
                "Device not found or offline",
            ))
        }
    }

    /// Moves playback to `target`: pauses the old device and sends the state with the
    /// position advanced to now to every device (the target plays it).
    pub(crate) fn transfer(&self, user_id: Id, from: &str, target: &str) -> Result<(), GroupError> {
        let now = self.now_ms();
        {
            let mut users = self.0.users.lock().unwrap();
            let u = users
                .get_mut(&user_id)
                .filter(|u| u.devices.contains_key(target))
                .ok_or_else(|| {
                    GroupError::new("device_not_found", "Device not found or offline")
                })?;
            let mut st = u.playback.clone().unwrap_or(PlaybackState {
                track_id: None,
                state: PlayState::Stopped,
                position_ms: 0,
                server_time_ms: now,
                queue: vec![],
                device_id: None,
                volume: 1.0,
            });
            let old = st.device_id.take();
            st.position_ms = st.position_at(now);
            st.server_time_ms = now;
            st.device_id = Some(target.to_string());
            u.playback = Some(st.clone());
            if let Some(old) = old.filter(|o| o != target) {
                u.send(
                    &old,
                    &ServerMsg::Command {
                        from_device: from.to_string(),
                        command: RemoteCommand::Pause,
                    },
                );
            }
            u.send_all(&ServerMsg::Playback { state: st });
            u.send_devices();
        }
        self.schedule_playback_write(user_id);
        Ok(())
    }

    /// Writes the user's playback now, or once `PERSIST_EVERY` has passed since the last write.
    fn schedule_playback_write(&self, user_id: Id) {
        let delay = {
            let mut users = self.0.users.lock().unwrap();
            let Some(u) = users.get_mut(&user_id) else {
                return;
            };
            if u.flush_pending {
                return;
            }
            u.flush_pending = true;
            u.last_write
                .map(|t| PERSIST_EVERY.saturating_sub(t.elapsed()))
                .unwrap_or_default()
        };
        let hub = self.clone();
        tokio::spawn(async move {
            tokio::time::sleep(delay).await;
            let st = {
                let mut users = hub.0.users.lock().unwrap();
                let Some(u) = users.get_mut(&user_id) else {
                    return;
                };
                u.flush_pending = false;
                u.last_write = Some(Instant::now());
                u.playback.clone()
            };
            if let Some(st) = st {
                write_playback(hub.db(), user_id, &st).await;
            }
        });
    }

    /// Stored playback of a user (memory first, then SQLite).
    pub async fn playback(&self, user_id: Id) -> Option<PlaybackState> {
        if let Some(p) = self
            .0
            .users
            .lock()
            .unwrap()
            .get(&user_id)
            .and_then(|u| u.playback.clone())
        {
            return Some(p);
        }
        let s: String =
            sqlx::query_scalar("SELECT state_json FROM playback_state WHERE user_id = ?")
                .bind(user_id)
                .fetch_optional(self.db())
                .await
                .ok()
                .flatten()?;
        serde_json::from_str(&s).ok()
    }
}

async fn write_playback(db: &sqlx::SqlitePool, user_id: Id, st: &PlaybackState) {
    let Ok(json) = serde_json::to_string(st) else {
        return;
    };
    let r = sqlx::query(
        "INSERT INTO playback_state(user_id, state_json, updated_at) VALUES (?, ?, ?) \
         ON CONFLICT(user_id) DO UPDATE SET state_json = excluded.state_json, updated_at = excluded.updated_at",
    )
    .bind(user_id)
    .bind(json)
    .bind(crate::db::now())
    .execute(db)
    .await;
    if let Err(e) = r {
        tracing::warn!("saving playback state: {e}");
    }
}
