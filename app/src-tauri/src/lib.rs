//! Mesic app backend: API client (tokens stay in Rust), session persistence,
//! desktop audio engine, the Connect WebSocket and encrypted offline downloads.
use std::{
    path::PathBuf,
    sync::{Arc, RwLock},
};

use mesic_api_client::Client;
use mesic_core::*;
use serde::{Deserialize, Serialize};
use tauri::{ipc::Response, AppHandle, Manager, State};

#[cfg(desktop)]
mod audio;
mod downloads;
mod keystore;
mod localserver;
mod mcache;
mod rest;
mod store;
mod update;
mod ws;

use downloads::{DlSettings, DlStatus, Downloads};
use store::DlItem;

type Res<T> = Result<T, String>;

#[derive(Serialize, Deserialize)]
struct Saved { server: String, tokens: TokenPair }

#[derive(Serialize)]
struct SessionInfo { server: String, user: User }

pub struct App {
    client: RwLock<Option<Client>>,
    session_file: PathBuf,
    ws: ws::Ws,
    dl: Arc<Downloads>,
}

impl App {
    fn client(&self) -> Res<Client> {
        self.client.read().unwrap().clone().ok_or_else(|| "not logged in".into())
    }
    fn make_client(&self, server: &str, tokens: Option<TokenPair>) -> Res<Client> {
        let file = self.session_file.clone();
        let srv = server.to_string();
        let c = Client::new(server, tokens).map_err(e)?.on_tokens(move |t| {
            let saved = Saved { server: srv.clone(), tokens: t.clone() };
            let _ = std::fs::write(&file, serde_json::to_vec(&saved).unwrap());
        });
        Ok(c)
    }
}

fn e(err: impl std::fmt::Display) -> String { err.to_string() }

#[tauri::command]
fn platform() -> &'static str { std::env::consts::OS }

#[tauri::command]
fn session(app: State<App>) -> Option<SessionInfo> {
    let c = app.client.read().unwrap().clone()?;
    Some(SessionInfo { server: c.server().to_string(), user: c.tokens()?.user })
}

#[tauri::command]
async fn login(app: State<'_, App>, server: String, username: String, password: String) -> Res<User> {
    let c = app.make_client(&server, None)?;
    let t = c.login(&username, &password, Some(format!("Mesic on {}", std::env::consts::OS))).await.map_err(e)?;
    *app.client.write().unwrap() = Some(c.clone());
    let dl = app.dl.clone();
    tauri::async_runtime::spawn(async move { dl.checkin(&c).await }); // fetches the download key
    Ok(t.user)
}

#[tauri::command]
fn logout(app: State<App>) {
    app.ws.stop();
    app.dl.wipe();
    *app.client.write().unwrap() = None;
    let _ = std::fs::remove_file(&app.session_file);
}

/// Defines one async command per api-client call: `name(args) -> T => client.method(args)`.
macro_rules! api {
    ($( $name:ident ( $($arg:ident : $ty:ty),* ) -> $ret:ty => $call:ident ( $($param:expr),* ); )*) => {$(
        #[tauri::command]
        async fn $name(app: State<'_, App>, $($arg: $ty),*) -> Res<$ret> {
            app.client()?.$call($($param),*).await.map_err(e)
        }
    )*};
}

api! {
    home() -> Vec<HomeSection> => home();
    artists() -> Vec<Artist> => artists();
    artist(id: Id) -> ArtistDetail => artist(id);
    albums(sort: String) -> Vec<Album> => albums(&sort);
    album(id: Id) -> AlbumDetail => album(id);
    search(q: String) -> SearchResults => search(&q);
    recent_searches() -> Vec<String> => recent_searches();
    playlists() -> Vec<Playlist> => playlists();
    playlist(id: Id) -> PlaylistDetail => playlist(id);
    create_playlist(name: String) -> Playlist => create_playlist(&name);
    playlist_add(id: Id, track_ids: Vec<Id>) -> () => playlist_add(id, track_ids);
    playlist_remove(id: Id, positions: Vec<usize>) -> () => playlist_remove(id, positions);
    stream_url(id: Id, tier: Tier) -> StreamUrl => stream_url(id, tier);
    lyrics(id: Id) -> Lyrics => lyrics(id);
}

/// Raw image bytes (arrives as an ArrayBuffer in the webview).
#[tauri::command]
async fn cover(app: State<'_, App>, cover_id: String, size: u32) -> Res<Response> {
    Ok(Response::new(app.client()?.cover(&cover_id, size).await.map_err(e)?))
}

// ---------- offline-aware (queued while the server is unreachable) ----------

#[tauri::command]
async fn set_liked(app: State<'_, App>, id: Id, liked: bool) -> Res<()> {
    app.dl.set_liked(&app.client()?, id, liked).await
}

#[tauri::command]
async fn liked(app: State<'_, App>) -> Res<Vec<Track>> {
    app.dl.liked(&app.client()?).await
}

#[tauri::command]
async fn report_play(app: State<'_, App>, report: PlayReport) -> Res<()> {
    app.dl.report_play(&app.client()?, &report).await
}

// ---------- downloads ----------

#[tauri::command]
fn dl_status(app: State<App>) -> DlStatus {
    app.dl.status()
}

#[tauri::command]
fn dl_list(app: State<App>) -> Vec<DlItem> {
    app.dl.list()
}

#[tauri::command]
fn dl_add(app: State<App>, tracks: Vec<Track>) {
    app.dl.add(&tracks, "manual")
}

#[tauri::command]
fn dl_remove(app: State<App>, ids: Vec<Id>) {
    app.dl.remove(&ids)
}

#[tauri::command]
fn dl_retry(app: State<App>, ids: Vec<Id>) {
    app.dl.retry(&ids)
}

#[tauri::command]
async fn dl_set_settings(app: State<'_, App>, settings: DlSettings) -> Res<()> {
    app.dl.set_settings(settings);
    if let Ok(c) = app.client() {
        if let Err(err) = app.dl.sync_liked(&c).await {
            eprintln!("downloads: liked sync: {err}"); // retried at the next check-in
        }
    }
    Ok(())
}

/// Mobile: whether the active connection is cellular (for "download on Wi-Fi only").
#[tauri::command]
fn dl_set_network(app: State<App>, cellular: bool) {
    app.dl.set_cellular(cellular)
}

/// Check in now (app came back online); returns the new status.
#[tauri::command]
async fn dl_checkin(app: State<'_, App>) -> Res<DlStatus> {
    app.dl.checkin(&app.client()?).await;
    Ok(app.dl.status())
}

/// `http://127.0.0.1:<port>/<token>/<id>.m4a` for a finished, unlocked download.
#[tauri::command]
fn dl_local_url(app: State<App>, id: Id) -> Option<String> {
    app.dl.local_url(id)
}

#[tauri::command]
fn ws_connect(app: AppHandle, state: State<App>) -> Res<()> {
    state.ws.start(app, state.client()?);
    Ok(())
}

macro_rules! handlers {
    ($($extra:tt)*) => {
        tauri::generate_handler![
            platform, session, login, logout, home, artists, artist, albums, album, search,
            recent_searches, set_liked, liked, playlists, playlist, create_playlist, playlist_add,
            playlist_remove, report_play, stream_url, lyrics, cover, ws_connect, dl_status, dl_list,
            dl_add, dl_remove, dl_retry, dl_set_settings, dl_set_network, dl_checkin, dl_local_url,
            ws::ws_send, rest::api_call, rest::group_stream_url, rest::api_bytes, rest::group_lookup, rest::guest_join, rest::guest_leave,
            update::latest_release,
            $($extra)*
        ]
    };
}

/// Two async workers cover IPC, the WebSocket, downloads and the local server (blocking work goes
/// to `spawn_blocking`); Tauri's default runtime starts one worker per core. Once per process:
/// the runtime can only be set before first use.
fn small_runtime() {
    static RT: std::sync::OnceLock<Option<tokio::runtime::Runtime>> = std::sync::OnceLock::new();
    RT.get_or_init(|| {
        let rt = tokio::runtime::Builder::new_multi_thread().worker_threads(2).enable_all().build();
        match rt {
            Ok(rt) => { tauri::async_runtime::set(rt.handle().clone()); Some(rt) }
            Err(err) => { eprintln!("small runtime unavailable, using the default: {err}"); None }
        }
    });
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    small_runtime();
    let builder = tauri::Builder::default()
        .plugin(tauri_plugin_deep_link::init())
        .plugin(tauri_plugin_opener::init())
        .setup(|app| {
            let dir = app.path().app_data_dir()?;
            std::fs::create_dir_all(&dir)?;
            let dl = Downloads::open(&dir, true)?;
            dl.attach(app.handle().clone());
            let state = App { client: RwLock::new(None), session_file: dir.join("session.json"), ws: ws::Ws::default(), dl: dl.clone() };
            if let Ok(saved) = std::fs::read(&state.session_file).map_err(e).and_then(|b| serde_json::from_slice::<Saved>(&b).map_err(e)) {
                *state.client.write().unwrap() = state.make_client(&saved.server, Some(saved.tokens)).ok();
            }
            app.manage(state);
            let h = app.handle().clone();
            let client: downloads::ClientFn = Arc::new(move || h.try_state::<App>()?.client().ok());
            tauri::async_runtime::spawn(dl.clone().worker(client.clone()));
            tauri::async_runtime::spawn(dl.clone().checkin_loop(client));
            tauri::async_runtime::spawn(async move {
                match localserver::start(dl.clone()).await {
                    Ok(url) => dl.set_base_url(url),
                    Err(err) => eprintln!("local playback server unavailable: {err}"),
                }
            });
            #[cfg(any(windows, target_os = "linux"))]
            {
                use tauri_plugin_deep_link::DeepLinkExt;
                let _ = app.deep_link().register_all(); // mesic:// for dev builds and AppImages
            }
            #[cfg(desktop)]
            if let Err(err) = audio::setup(app.handle()) {
                eprintln!("audio engine unavailable: {err}");
            }
            Ok(())
        });

    // In-app updates: signed bundles from the GitHub release's latest.json (desktop only).
    #[cfg(desktop)]
    let builder = builder
        .plugin(tauri_plugin_updater::Builder::new().build())
        .plugin(tauri_plugin_process::init());
    #[cfg(desktop)]
    let builder = builder.invoke_handler(handlers![
        audio::player_load, audio::player_play, audio::player_pause, audio::player_seek,
        audio::player_set_rate, audio::player_set_volume, audio::player_position,
        audio::player_preload, audio::player_schedule_start, audio::player_set_crossfade, audio::player_set_eq
    ]);
    #[cfg(mobile)]
    let builder = builder.plugin(tauri_plugin_native_audio::init()).invoke_handler(handlers![]);

    builder.run(tauri::generate_context!()).expect("error while running Mesic");
}
