<p align="center">
  <img src="landing/public/favicon.svg" width="72" alt="Mesic logo">
</p>

<h1 align="center">Mesic</h1>

<p align="center">
  <b>Your own music streaming service.</b><br>
  One small Rust server for your library, with apps for Android and desktop and a player in the browser.
</p>

<p align="center">
  <a href="https://play.google.com/store/apps/details?id=com.lonedetective.mesic"><img src="https://img.shields.io/badge/Google_Play-get_it-01875f?logo=googleplay&logoColor=white" alt="Get it on Google Play"></a>
  <a href="https://github.com/aka-nahal/mesic/releases/latest"><img src="https://img.shields.io/github/v/release/aka-nahal/mesic?label=release&color=d42a6c" alt="Latest release"></a>
  <a href="https://github.com/aka-nahal/mesic/actions/workflows/ci.yml"><img src="https://github.com/aka-nahal/mesic/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/aka-nahal/mesic/pkgs/container/mesic"><img src="https://img.shields.io/badge/docker-ghcr.io-2496ed" alt="Docker image"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
</p>

<p align="center">
  <a href="https://mesic.lonedetective.moe">Website</a> ·
  <a href="https://mesic.lonedetective.moe/docs/">Docs</a> ·
  <a href="https://github.com/aka-nahal/mesic/releases/latest">Download</a> ·
  <a href="https://play.google.com/store/apps/details?id=com.lonedetective.mesic">Google Play</a> ·
  <a href="#run-it">Run it</a>
</p>

![The Mesic app on the desktop: home with shortcuts, new albums and Jump back in, a song playing](landing/public/img/docs/app-home.webp)

## Why Mesic

- **Small.** About 17 MB of RAM at idle and a ~72 MB Docker image, ffmpeg included.
- **Instant play.** Songs are encoded ahead of time, so pressing play only reads a file.
- **Pick your quality.** Low, Normal, High or the original file, set per network, with an Auto mode that steps down on a bad connection.
- **Better together.** Friends, listening activity, and group sessions where everyone hears the same second.
- **Works with what you have.** Any Subsonic app (Symfonium, Feishin, Tempo) can connect too.
- **Private.** Your files on your server. Stream links are signed and expire after 10 minutes.

## Get the app

| Platform | Download |
|---|---|
| Android | [Google Play](https://play.google.com/store/apps/details?id=com.lonedetective.mesic), or [`mesic-android.apk`](https://github.com/aka-nahal/mesic/releases/latest/download/mesic-android.apk) |
| Linux | [`.deb`](https://github.com/aka-nahal/mesic/releases/latest/download/mesic-linux-amd64.deb) or [`.tar.gz`](https://github.com/aka-nahal/mesic/releases/latest/download/mesic-linux-x64.tar.gz) |
| Windows | [`mesic-windows-x64.zip`](https://github.com/aka-nahal/mesic/releases/latest/download/mesic-windows-x64.zip) |
| macOS | [`mesic-macos.dmg`](https://github.com/aka-nahal/mesic/releases/latest/download/mesic-macos.dmg) |
| Browser | Open your server's address: the web player is built in |

No server yet? **Use without a server** on the sign-in screen plays the music already on the
device; connect a server any time from Settings.

The Android app (`com.lonedetective.mesic`) is [on Google Play](https://play.google.com/store/apps/details?id=com.lonedetective.mesic), which keeps it updated. If you
install the APK instead, install a newer APK over it to update. The desktop apps check for updates themselves. Windows and macOS builds are not code-signed, so the first launch
needs a click through the system warning.

## Screenshots

<p>
  <img src="landing/public/img/docs/app-fullscreen.webp" width="72%" alt="The full-screen player: the cover ringed by the Halo visualizer, with the song, progress and controls">
  <img src="landing/public/img/docs/app-phone.webp" width="25%" alt="The Mesic app on a phone: Now Playing with the cover, controls and stream quality">
</p>

<p>
  <img src="landing/public/img/docs/app-album.webp" width="49%" alt="An album in the app: cover, tracks and the song playing">
  <img src="landing/public/img/docs/app-quality.webp" width="49%" alt="The sound quality selector: Auto, Low, Normal, High and Original, per network">
</p>

<details>
<summary><b>The web player</b> (built into the server, at <code>/</code>)</summary>
<br>

<p>
  <img src="landing/public/img/docs/web-home.webp" width="72%" alt="The web player in a browser: home with greeting, quick picks, a spotlight album and a song playing">
  <img src="landing/public/img/docs/web-phone.webp" width="25%" alt="The web player on a phone: Now Playing with the cover and controls">
</p>

<p>
  <img src="landing/public/img/docs/web-fullscreen.webp" width="49%" alt="The web player in full screen with the Halo visualizer">
  <img src="landing/public/img/docs/web-quality.webp" width="49%" alt="The web player's sound quality selector">
</p>

</details>

<details>
<summary><b>The admin panel</b> (at <code>/admin</code>)</summary>
<br>

![The Mesic admin dashboard: library totals, listening activity, live streams and background jobs](landing/public/img/docs/admin-dashboard.webp)

</details>

## Run it

### One-line install

```sh
curl -fsSL https://mesic.lonedetective.moe/install.sh | sh
```

Needs Docker. Sets up Docker Compose in `~/mesic` with a random admin password, starts the
server and prints where to sign in. Run it again to update: it keeps your settings, data and
music. Options (music folder, port, public URL):
[docs](https://mesic.lonedetective.moe/docs/install/#one-line). The script is
[`landing/public/install.sh`](landing/public/install.sh).

### Docker Compose

```sh
cd deploy
docker compose pull
ADMIN_USER=admin ADMIN_PASSWORD=change-me docker compose up -d
```

Put music in `deploy/music`, readable by the server's user id 65532
([permissions](https://mesic.lonedetective.moe/docs/install/#music-permissions)).
It is mounted read-write at `/music`, so the file manager and tag editor can change it; add `:ro` to lock it. Open `http://localhost:8080/admin` to manage the
server, or `http://localhost:8080/` to listen in a browser. Data (database, covers, transcodes)
lives in the `mesic-data` volume at `/data`.

Prebuilt images: `ghcr.io/aka-nahal/mesic:stable` (newest release, the default) or `:latest`
(`main`, amd64 only; set `MESIC_TAG=latest`).

### Coolify

Use the **Dockerfile** build pack with `deploy/Dockerfile` (base directory `/`), or point
Coolify at the GHCR image so your server doesn't compile Rust. Full steps, volumes and backups:
[`deploy/README.md`](deploy/README.md).

### From source

```sh
cargo run -p mesic-server --release   # needs ffmpeg on PATH
```

## Configuration

| Variable | Default | Meaning |
|---|---|---|
| `MUSIC_DIR` | `/music` | Your library (read-write; `:ro` also works, then only uploads are editable) |
| `DATA_DIR` | `/data` | Database, covers, transcodes, uploads |
| `PORT` | `8080` | HTTP port |
| `PUBLIC_URL` | | External URL, used in share links |
| `ADMIN_USER` | `admin` | First admin's name, created on first start only |
| `ADMIN_PASSWORD` | random, printed in the log | First admin's password, first start only |
| `JWT_SECRET` / `STREAM_SIGNING_KEY` | random, saved in `DATA_DIR` | Token and stream-URL signing keys |
| `TRANSCODE_WORKERS` | `1` | Background encoders |
| `PREBUILD_TIERS` | `normal` | Tiers built ahead of time |
| `FFMPEG_PATH` | `ffmpeg` | ffmpeg binary |
| `RUST_LOG` | `info` in the image | Log level (`info,sqlx=warn,symphonia=warn` when unset) |

API keys are not environment variables. Set the Last.fm API key and secret, and the Coolify
deploy webhook URL and API token, in the admin panel under **Settings → Integrations**. They are
stored in the database, apply without a restart, and are never shown again once saved. An
install that still has `LASTFM_API_KEY`, `LASTFM_API_SECRET` or `UPDATE_WEBHOOK_*` set has them
copied there once on the first start of this version (with a deprecation warning in the log);
remove the variables afterwards.

![Admin settings, Integrations: Last.fm keys and the Coolify deploy webhook](landing/public/img/docs/admin-settings.webp)

## Features

**Server**
- Library scan: incremental (mtime + size), live file watcher, covers (embedded or `cover.jpg`), loudness (ReplayGain tags, else EBU R128).
- Streaming: AAC tiers Low 96 / Normal 160 / High 256 kbps, pre-built in a low-priority background job, built on first play when missing. Range requests, ETag, signed short-lived URLs. Optional original-file tier.
- APIs: JSON API at `/api/v1` (OpenAPI at `/api/docs`), OpenSubsonic API at `/rest`.
- Auth: argon2 passwords, JWT access + refresh tokens for apps, cookie sessions for the admin panel and the web player (separate, never interchangeable), admin/user roles, login rate limit.
- Search: SQLite FTS5 trigram (typo-tolerant), grouped results, recent searches.
- Synced lyrics: embedded → `.lrc` file → LRCLIB lookup, cached. Synced lyrics from LRCLIB replace unsynced local ones; when nothing matches, the closest-named song on LRCLIB is offered instead.
- Home feed, liked songs, saved albums, followed artists, playlists.

**Admin panel** at `/admin`
- Dashboard with live listening activity, library browser (artists, albums, tracks, a *Missing metadata* filter), file manager, online metadata lookup, and a **Ctrl K** jump-to search.
- Users and their devices, listening stats, playlists, share links, transcode queue, logs and settings.

![An album in the admin library: cover, tracks, and per-track tag editing and online lookup](landing/public/img/docs/admin-library.webp)

**App** (Flutter, in `client/`)
- Login to any server URL, then a short first-run setup; browse, search, queue (reorder, shuffle, repeat), Now Playing with synced lyrics and cover-tinted background.
- Lyrics that follow the song frame by frame: a smooth scroll to the line being sung, word-by-word fill for enhanced LRC (`<mm:ss.xx>` word stamps), and dots that fill through instrumental breaks. **Choose lyrics** (in the lyrics view or a song's menu) picks other lyrics from LRCLIB for any song.
- **On this device**: the music already on the phone (Android, through MediaStore) or in your folders (desktop) plays next to the server's, with its tags, cover art and lyrics read from the files (embedded or a `.lrc` next to them). You can also import an `.lrc` file or look lyrics up on LRCLIB. These songs stay on the device: no play reports, playlists or Connect.
- Full-screen player with visualizers that follow the music (Halo, Bars, Aurora, Embers, Pulse, plus the classic Scope, Kaleido and Tunnel), smoothed between analysis frames and auto-levelled so quiet masters move too, or a calm mode with less motion.
- Playback via just_audio (ExoPlayer on Android, libmpv on Linux and Windows, AVPlayer on macOS) with media keys, MPRIS, Windows media controls and Android media controls (notification, Quick Settings card, lock screen, Bluetooth) with cover art, Like, Shuffle and Repeat.
- Desktop extras: a mini player (a small window with the song and its controls, optionally kept on top) and a tray / menu bar icon with play, next, previous and the mini player; closing the window can keep Mesic playing in the tray. On Windows and macOS, global shortcuts (Ctrl+Alt+Shift with Space, ←, →, L or M) control playback from any app. Optionally, your Discord status shows the song you're playing (Settings > Playback > Discord; needs the Discord desktop app). Drop music files or folders on the window to play them; they join On this device.
- Desktop lyrics (Linux, Windows, macOS): a click-through strip on your screen that shows the line being sung; turn it on and off from the tray.
- Ambient display (Android): the song on true black for a phone on the table, in seven designs (Lyrics, Aura, Visualizer, Clock, Cover, Turntable, Minimal). It keeps the screen on, stays over the lock screen and drifts slightly so nothing burns in.
- Android extras: five home-screen widgets in the colours of the song playing (Now playing, which grows from one row to a tall card with shuffle, repeat and what plays next; Mini player; Cover, the art edge to edge; Strip, a slim capsule; Quick actions), a play/pause Quick Settings tile, and long-press launcher shortcuts (Shuffle Liked Songs, Resume, On this device).
- **Lights** that follow the music, from the song's analysis (no microphone): the camera flash pulses on the beat (Android; dims on Android 13+, at most three pulses a second); every device [OpenRGB](https://openrgb.org) controls (keyboards, mice, fans, RAM, LED strips, DIY Arduino/ESP builds) shows the spectrum, as bars on keyboards with a layout, through its SDK server, from the desktop app or a phone on the same network; and [WLED](https://kno.wled.ge) strips take it straight over Wi-Fi. All off by default; devices get their own lighting back when the music stops.
- Encrypted offline downloads (AES-256-GCM, key in the OS keychain), served to the player by a local decrypting server; downloads lock if the device doesn't check in for 30 days or is revoked.
- Quality per network, sleep timer, resume where you left off, listen together with a tap-to-calibrate latency offset.
- Friends: send and accept friend requests, see what friends are playing, and play along.
- Playlists with descriptions and custom covers.
- `mesic://join/CODE` invite links open the app on Android and desktop.

**Web player** at `/` (SvelteKit, built into the server)
- The same design as the app: sidebar on the desktop, bottom tabs and a swipeable player on phones, dark, light and true-black themes, colours taken from the cover.
- Home, search (Ctrl K), albums, artists, mixes, library, history, Wrapped, queue and lyrics.
- Quality selector that switches mid-song without restarting it.
- Full screen with visualizers (Halo, Bars, Ribbons, Embers) and keyboard shortcuts.
- Friends and friend requests, playlist editing with cover upload.

## File manager & metadata lookup

![The admin file manager on the music folder, with Uploads and Trash tabs](landing/public/img/docs/admin-files.webp)

The admin panel's **Files** page browses three folders: Uploads (`DATA_DIR/uploads`), the
music folder (`MUSIC_DIR`) and the Trash (`DATA_DIR/trash`). It creates folders, renames, and
moves, copies or deletes several items at once. Moves and renames keep library tracks with their
likes, plays and playlists. Copies become new tracks. Existing files are never overwritten.
Deleted items go to the Trash (one folder per delete). To restore an item, move it back. The
Trash is never scanned. If `/music` is mounted with `:ro`, the music folder shows a read-only
badge: you can browse it and copy files from it, but you can't change it.

The **Duplicates** page finds songs that are in the library more than once: same artist and
title (ignoring case, punctuation and `feat.` credits) and lengths within 3 seconds, on any album
or only the same album. The best copy (lossless first, then the highest bitrate) is kept and the
others are ticked. Removing them moves the files to the Trash, and their likes, ratings, plays and
playlist entries go to the copy that stays.

![Look up online for one track: candidates from MusicBrainz, iTunes and Deezer, ranked by match, and the changes field by field](landing/public/img/docs/admin-lookup.webp)

**Look up online** (on a track page, an album page, or selected tracks in the Library's
*Missing metadata* filter) searches MusicBrainz, the iTunes Search API and Deezer for each
track (no API keys). It uses the track's tags or, for untagged files, a guess from the file name
such as `Artist/Album/NN - Title.ext` or `Artist - Title.ext`. Decorations like `(feat. X)`,
`- Remastered 2011` or `(Official Video)` are left out of the search. Candidates from all three are ranked together by title and artist match, by how close their duration is to the file's, and official albums before compilations and bootlegs. Each is labelled by source. You see the
changes field by field and choose which ones to apply. Tags and the cover (Cover Art Archive
first, else the official iTunes or Deezer artwork) are written into writable files. For
read-only files they are stored in the library database. MusicBrainz gets at most one request
per second, iTunes one per three seconds. The **Metadata** setting turns the feature off.
`MUSICBRAINZ_URL`, `COVERART_URL`, `ITUNES_URL` and `DEEZER_URL` override the service URLs.

## Using Subsonic apps

Point Symfonium, Feishin or Tempo at your server URL. Plain password login works with your
account password. Apps that use token login (Feishin and most others) need a **Subsonic app
password**: set one with `POST /api/v1/me/subsonic-password` (or from the admin panel's users
page) and use that in the app.

## Updates

**Server.** Once a day the server asks GitHub for the latest release (turn it off under
Settings, **Updates**). A newer release shows a banner on the admin dashboard. Run the image
`ghcr.io/aka-nahal/mesic:stable` and add your Coolify deploy webhook URL and API token under
Admin → Settings → Integrations: **Update now** then waits until the release image is on
GHCR and has Coolify redeploy it. **Update automatically** does this once per release. Without a
webhook, redeploy in Coolify or run `docker compose pull && docker compose up -d`.
Details: [`deploy/README.md`](deploy/README.md#updates).

**App.** On Android, [Google Play](https://play.google.com/store/apps/details?id=com.lonedetective.mesic) updates the app. On desktop, the app asks GitHub for
the latest release at most once a day (toggle and **Check for updates** under Settings, **About &
updates**) and shows an "update available" prompt that opens the right download (`.deb` or
`.tar.gz` on Linux, `.zip` on Windows, `.dmg` on macOS).

## Backups

The image includes a safe snapshot command (SQLite `VACUUM INTO`):

```sh
docker compose exec mesic /app/mesic-server backup
```

It writes `/data/backups/mesic-<timestamp>.db`. Schedule it as a Coolify scheduled task.
Restore steps: [`deploy/README.md`](deploy/README.md#restore).

## Status

| Area | State |
|---|---|
| Server core, streaming, transcoding, lyrics | Done, tested |
| OpenSubsonic `/rest` | Done, tested with a third-party client library |
| Admin panel | Done, tested in a browser |
| Web player at `/` (no downloads, Connect or group play) | Done, tested in Chromium (desktop and phone-sized) |
| Connect + group play (Jam, listen together) | Done; server tested with scripted clients, sync simulated within ~60 ms |
| Radio, autoplay, daily mixes, Discover Weekly | Done, tested on a 120-track library |
| Smart/collaborative playlists, share links, scrobbling, Wrapped | Done, tested |
| Friends and friend requests | Done, tested |
| Full-screen visualizers (server-side spectrum) | Done, tested; real GPU frame times not yet measured |
| Docker image + Coolify deploy | Done: 72 MB image, ~17 MB idle RAM |
| App (Android, Linux, Windows, macOS) | Built and widget-tested; on Google Play; runs on Linux and Android; not yet run on Windows or macOS |

## What's inside

| Part | Path | Stack |
|---|---|---|
| Server | `crates/server` | Axum, Tokio, SQLite (sqlx, WAL), lofty, symphonia, ebur128 |
| Shared types | `crates/core` | the API contract as serde types (incl. WebSocket messages) and the group-sync math |
| App | `client/` | Flutter, Riverpod, go_router, just_audio |
| Web player | `app/` | SvelteKit (static), TypeScript, Tailwind; embedded in the server and served at `/` |
| Deploy | `deploy/` | Dockerfile, docker-compose, Coolify notes |
| Website | `landing/` | static landing page and docs, served by a Cloudflare Worker |
| CI | `.github/workflows` | tests, clippy, GHCR image, app builds |

## Development

```sh
cargo test --workspace
cargo clippy --workspace --all-targets -- -D warnings
bash scripts/gen-test-library.sh /tmp/lib 120   # tagged test files in 5 formats
python3 scripts/subsonic-smoke.py --url http://127.0.0.1:8080 --user admin --password secret  # pip install py-opensonic

cd app && npm ci && npm run check && npm test && npm run build   # web player
```

The app needs Flutter 3.50.2. On Linux also install `clang cmake ninja-build pkg-config
libgtk-3-dev libmpv-dev libsecret-1-dev libjsoncpp-dev`.

```sh
cd client && flutter pub get
flutter analyze && flutter test
flutter run -d linux                            # or windows, macos, an Android device
flutter build apk --release                     # signed if android/key.properties exists
```

`client/android/key.properties` (git-ignored) holds `storeFile`, `storePassword`, `keyAlias` and
`keyPassword`; CI uses the same values from the environment instead. Without either, release
builds are signed with the debug key.

## Releasing

Bump the version in `Cargo.toml` (workspace), `client/pubspec.yaml` and `app/package.json`,
then `git tag vX.Y.Z && git push --tags`. CI publishes the image (`X.Y.Z`, `stable`) and builds
the "Mesic vX.Y.Z" release as a draft with `mesic-android.apk`, `mesic-android.aab`,
`mesic-linux-x64.tar.gz`, `mesic-linux-amd64.deb`, `mesic-windows-x64.zip` and `mesic-macos.dmg`.
It publishes the release only once all six are attached; if a build fails it stays a draft, so
update checks never see a release without its downloads. The app's version comes from the tag.

Repository secrets: `ANDROID_KEYSTORE` (base64), `ANDROID_KEYSTORE_PASSWORD`,
`ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`. For Google Play this keystore is the upload key
(Play App Signing holds the app signing key); upload `mesic-android.aab` in the Play Console.
The package name is `com.lonedetective.mesic`. Releases up to 0.3.1 used `app.mesic.player`, so
those installs don't upgrade in place: install the new app, then uninstall the old one. Android
only installs an update signed with the same key as the installed app: back the keystore up. The old Tauri desktop
app's updater reads `latest.json`, which releases no longer include; desktop users of the old app
install the new one by hand once. The Windows and macOS builds are not code-signed.

## Contributors

- [aka-nahal](https://github.com/aka-nahal)
- [YashitaRathi](https://github.com/YashitaRathi)

## License

MIT
