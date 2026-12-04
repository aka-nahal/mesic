//! Connect WebSocket: registers this device (Hello), keeps a clock offset (NTP-style probes,
//! `mesic_core::sync::offset_from_samples` = median of the 5 lowest-RTT, a burst every 30 s),
//! forwards server messages to the frontend and sends its `ClientMsg`s. Reconnects on its own;
//! a guest pass (group play without an account) connects the same way with its own token.
use std::{
    collections::VecDeque,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    time::Duration,
};

use futures_util::{SinkExt, StreamExt};
use mesic_api_client::Client;
use mesic_core::sync::{offset_from_samples, ClockSample, PROBES_USED, RESYNC_INTERVAL_MS};
use mesic_core::{ClientMsg, ServerMsg, WS_PROTOCOL_VERSION};
use serde::Serialize;
use tauri::{async_runtime::JoinHandle, AppHandle, Emitter};
use tokio::sync::mpsc;
use tokio_tungstenite::tungstenite::Message;

use crate::rest::GuestPass;

/// Samples kept across bursts for the offset estimate.
const SAMPLES_KEPT: usize = 15;

#[derive(Clone)]
enum Source {
    Account(Client),
    Guest(GuestPass),
}

#[derive(Default)]
pub struct Ws {
    task: Mutex<Option<JoinHandle<()>>>,
    tx: Mutex<Option<mpsc::UnboundedSender<ClientMsg>>>,
    connected: Arc<AtomicBool>,
    guest: Mutex<Option<GuestPass>>,
}

#[derive(Clone, Serialize)]
struct Clock {
    offset_ms: i64,
    rtt_ms: i64,
}

impl Ws {
    pub fn start(&self, app: AppHandle, client: Client) {
        *self.guest.lock().unwrap() = None;
        self.run(app, Source::Account(client));
    }
    pub fn start_guest(&self, app: AppHandle, pass: GuestPass) {
        *self.guest.lock().unwrap() = Some(pass.clone());
        self.run(app, Source::Guest(pass));
    }
    pub fn guest(&self) -> Option<GuestPass> {
        self.guest.lock().unwrap().clone()
    }
    pub fn stop_guest(&self) {
        if self.guest.lock().unwrap().take().is_some() {
            self.stop();
        }
    }
    fn run(&self, app: AppHandle, src: Source) {
        self.stop();
        let (tx, mut rx) = mpsc::unbounded_channel();
        *self.tx.lock().unwrap() = Some(tx);
        let connected = self.connected.clone();
        let task = tauri::async_runtime::spawn(async move {
            let mut samples = VecDeque::new();
            loop {
                if let Err(err) = session(&app, &src, &mut rx, &mut samples, &connected).await {
                    eprintln!("ws: {err}");
                }
                connected.store(false, Ordering::Relaxed);
                let _ = app.emit("ws://status", false);
                tokio::time::sleep(Duration::from_secs(3)).await;
            }
        });
        *self.task.lock().unwrap() = Some(task);
    }
    pub fn stop(&self) {
        if let Some(t) = self.task.lock().unwrap().take() {
            t.abort()
        }
        *self.tx.lock().unwrap() = None;
        self.connected.store(false, Ordering::Relaxed);
    }
    pub fn send(&self, msg: ClientMsg) -> Result<(), String> {
        if !self.connected.load(Ordering::Relaxed) {
            return Err("Not connected to the server".into());
        }
        let tx = self.tx.lock().unwrap().clone().ok_or("Not connected to the server")?;
        tx.send(msg).map_err(|_| "Not connected to the server".to_string())
    }
}

fn now_ms() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as i64
}

fn text(m: &ClientMsg) -> Message {
    Message::text(serde_json::to_string(m).unwrap())
}

async fn session(
    app: &AppHandle,
    src: &Source,
    out: &mut mpsc::UnboundedReceiver<ClientMsg>,
    samples: &mut VecDeque<ClockSample>,
    connected: &AtomicBool,
) -> Result<(), String> {
    let url = match src {
        Source::Account(client) => {
            client.me().await.map_err(|e| e.to_string())?; // refreshes the access token if needed
            client.ws_url().map_err(|e| e.to_string())?
        }
        Source::Guest(g) => g.ws_url()?,
    };
    let (stream, _) = tokio_tungstenite::connect_async(url.as_str()).await.map_err(|e| e.to_string())?;
    let (mut tx, mut rx) = stream.split();
    let hello = ClientMsg::Hello {
        version: WS_PROTOCOL_VERSION,
        device_name: format!("Mesic on {}", std::env::consts::OS),
        platform: std::env::consts::OS.into(),
    };
    tx.send(text(&hello)).await.map_err(|e| e.to_string())?;
    // Whatever was queued while offline is stale: the frontend re-sends state after Welcome.
    while out.try_recv().is_ok() {}
    connected.store(true, Ordering::Relaxed);
    let _ = app.emit("ws://status", true);

    let burst_every = (RESYNC_INTERVAL_MS / 1000) as u64;
    let mut tick = tokio::time::interval(Duration::from_secs(1));
    let mut n = 0u64;
    loop {
        tokio::select! {
            _ = tick.tick() => {
                if n % burst_every < PROBES_USED as u64 {
                    tx.send(text(&ClientMsg::TimeSync { t0: now_ms() })).await.map_err(|e| e.to_string())?;
                }
                n += 1;
            }
            msg = out.recv() => {
                let Some(msg) = msg else { return Err("stopped".into()) };
                tx.send(text(&msg)).await.map_err(|e| e.to_string())?;
            }
            msg = rx.next() => {
                let Some(msg) = msg else { return Err("closed".into()) };
                let Message::Text(t) = msg.map_err(|e| e.to_string())? else { continue };
                match serde_json::from_str::<ServerMsg>(&t) {
                    Ok(ServerMsg::TimeSync { t0, t1 }) => {
                        let s = ClockSample { t0, t1, t2: now_ms() };
                        samples.push_back(s);
                        while samples.len() > SAMPLES_KEPT {
                            samples.pop_front();
                        }
                        let all: Vec<ClockSample> = samples.iter().copied().collect();
                        if let Some(offset_ms) = offset_from_samples(&all) {
                            let rtt_ms = all.iter().map(ClockSample::rtt).filter(|r| *r >= 0).min().unwrap_or(0);
                            let _ = app.emit("ws://clock", Clock { offset_ms, rtt_ms });
                        }
                    }
                    Ok(ServerMsg::Devices { devices }) => { let _ = app.emit("ws://devices", devices); }
                    Ok(other) => { let _ = app.emit("ws://message", other); }
                    Err(err) => eprintln!("ws: bad message: {err}"),
                }
            }
        }
    }
}

/// Sends a typed message (Connect or group play) over the open socket.
#[tauri::command]
pub fn ws_send(state: tauri::State<crate::App>, msg: ClientMsg) -> Result<(), String> {
    state.ws.send(msg)
}
