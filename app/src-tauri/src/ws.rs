//! Connect WebSocket: registers this device (Hello), keeps a clock offset (NTP-style,
//! median of 5 probes every 30 s) and exposes the device list to the frontend.
use std::{sync::Mutex, time::Duration};

use futures_util::{SinkExt, StreamExt};
use mesic_api_client::Client;
use mesic_core::{ClientMsg, ServerMsg, WS_PROTOCOL_VERSION};
use tauri::{async_runtime::JoinHandle, AppHandle, Emitter};
use tokio_tungstenite::tungstenite::Message;

#[derive(Default)]
pub struct Ws(Mutex<Option<JoinHandle<()>>>);

impl Ws {
    pub fn start(&self, app: AppHandle, client: Client) {
        self.stop();
        let task = tauri::async_runtime::spawn(async move {
            loop {
                if let Err(err) = session(&app, &client).await {
                    eprintln!("ws: {err}");
                }
                tokio::time::sleep(Duration::from_secs(5)).await;
            }
        });
        *self.0.lock().unwrap() = Some(task);
    }
    pub fn stop(&self) {
        if let Some(t) = self.0.lock().unwrap().take() { t.abort() }
    }
}

fn now_ms() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as i64
}

fn text(m: &ClientMsg) -> Message { Message::text(serde_json::to_string(m).unwrap()) }

async fn session(app: &AppHandle, client: &Client) -> Result<(), String> {
    client.me().await.map_err(|e| e.to_string())?; // refreshes the access token if needed
    let url = client.ws_url().map_err(|e| e.to_string())?;
    let (stream, _) = tokio_tungstenite::connect_async(url.as_str()).await.map_err(|e| e.to_string())?;
    let (mut tx, mut rx) = stream.split();
    let hello = ClientMsg::Hello {
        version: WS_PROTOCOL_VERSION,
        device_name: format!("Mesic on {}", std::env::consts::OS),
        platform: std::env::consts::OS.into(),
    };
    tx.send(text(&hello)).await.map_err(|e| e.to_string())?;

    let mut tick = tokio::time::interval(Duration::from_secs(1));
    let (mut n, mut samples) = (0u64, Vec::new());
    loop {
        tokio::select! {
            _ = tick.tick() => {
                if n % 30 < 5 {
                    tx.send(text(&ClientMsg::TimeSync { t0: now_ms() })).await.map_err(|e| e.to_string())?;
                }
                n += 1;
            }
            msg = rx.next() => {
                let Some(msg) = msg else { return Err("closed".into()) };
                let Message::Text(t) = msg.map_err(|e| e.to_string())? else { continue };
                match serde_json::from_str::<ServerMsg>(&t) {
                    Ok(ServerMsg::TimeSync { t0, t1 }) => {
                        // offset = server - local, assuming symmetric latency.
                        samples.push(t1 - (t0 + now_ms()) / 2);
                        if samples.len() == 5 {
                            samples.sort();
                            let _ = app.emit("ws://clock", samples[2]);
                            samples.clear();
                        }
                    }
                    Ok(ServerMsg::Devices { devices }) => { let _ = app.emit("ws://devices", devices); }
                    // Playback / Command / Group messages: handled by the Connect & Group UI (later).
                    Ok(other) => { let _ = app.emit("ws://message", other); }
                    Err(err) => eprintln!("ws: bad message: {err}"),
                }
            }
        }
    }
}
