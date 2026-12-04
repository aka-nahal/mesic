//! Mesic app backend: API client (tokens stay in Rust), session persistence,
//! desktop audio engine and the Connect WebSocket.
use std::{path::PathBuf, sync::RwLock};

use mesic_api_client::Client;
use mesic_core::*;
use serde::{Deserialize, Serialize};
use tauri::{ipc::Response, AppHandle, Manager, State};

#[cfg(desktop)]
mod audio;
mod ws;

type Res<T> = Result<T, String>;

#[derive(Serialize, Deserialize)]
struct Saved { server: String, tokens: TokenPair }

#[derive(Serialize)]
struct SessionInfo { server: String, user: User }

pub struct App {
    client: RwLock<Option<Client>>,
    session_file: PathBuf,
    ws: ws::Ws,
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
    *app.client.write().unwrap() = Some(c);
    Ok(t.user)
}

#[tauri::command]
fn logout(app: State<App>) {
    app.ws.stop();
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
    set_liked(id: Id, liked: bool) -> () => set_liked(id, liked);
    liked() -> Vec<Track> => liked();
    playlists() -> Vec<Playlist> => playlists();
    playlist(id: Id) -> PlaylistDetail => playlist(id);
    create_playlist(name: String) -> Playlist => create_playlist(&name);
    playlist_add(id: Id, track_ids: Vec<Id>) -> () => playlist_add(id, track_ids);
    playlist_remove(id: Id, positions: Vec<usize>) -> () => playlist_remove(id, positions);
    report_play(report: PlayReport) -> () => report_play(&report);
    stream_url(id: Id, tier: Tier) -> StreamUrl => stream_url(id, tier);
    lyrics(id: Id) -> Lyrics => lyrics(id);
}

/// Raw image bytes (arrives as an ArrayBuffer in the webview).
#[tauri::command]
async fn cover(app: State<'_, App>, cover_id: String, size: u32) -> Res<Response> {
    Ok(Response::new(app.client()?.cover(&cover_id, size).await.map_err(e)?))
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
            playlist_remove, report_play, stream_url, lyrics, cover, ws_connect, $($extra)*
        ]
    };
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let builder = tauri::Builder::default().setup(|app| {
            let dir = app.path().app_data_dir()?;
            std::fs::create_dir_all(&dir)?;
            let state = App { client: RwLock::new(None), session_file: dir.join("session.json"), ws: ws::Ws::default() };
            if let Ok(saved) = std::fs::read(&state.session_file).map_err(e).and_then(|b| serde_json::from_slice::<Saved>(&b).map_err(e)) {
                *state.client.write().unwrap() = state.make_client(&saved.server, Some(saved.tokens)).ok();
            }
            app.manage(state);
            #[cfg(desktop)]
            if let Err(err) = audio::setup(app.handle()) {
                eprintln!("audio engine unavailable: {err}");
            }
            Ok(())
        });

    #[cfg(desktop)]
    let builder = builder.invoke_handler(handlers![
        audio::player_load, audio::player_play, audio::player_pause, audio::player_seek,
        audio::player_set_rate, audio::player_set_volume, audio::player_position
    ]);
    #[cfg(mobile)]
    let builder = builder.plugin(tauri_plugin_native_audio::init()).invoke_handler(handlers![]);

    builder.run(tauri::generate_context!()).expect("error while running Mesic");
}
