# Mesic build spec (original brief)

## Goal
Self-hosted music streaming system, written in Rust where it counts:
1. **Server**: one small Rust binary that scans a music library, streams audio, and serves the admin panel.
2. **Admin panel**: web UI to manage library, uploads, users, and scans. Served by the same binary.
3. **Client app**: one codebase that ships to Windows, macOS, Linux, Android and iOS.
4. **Deploy** on Coolify using a Dockerfile. Idle RAM under ~50 MB (ffmpeg only as a short-lived background process), image as small as possible with a static ffmpeg build.

## Server
- Axum + Tokio, SQLite via sqlx (WAL). No Postgres, no Redis.
- Symphonia for tags/duration/cover (pure Rust). lofty (or symphonia metadata) for tags; `image` crate for cover thumbnails (cache on disk).
- ffmpeg required for encoding. Server never streams the original by default; it serves its own compressed versions.
- HTTP Range support on stream endpoint.
- Auth: argon2 hashes, short-lived JWT access + refresh tokens for apps; session cookie for admin panel. Roles admin, user.
- Two APIs: own JSON API `/api/v1` (utoipa → OpenAPI at `/api/docs`); OpenSubsonic-compatible `/rest` core: ping, getLicense, getMusicFolders, getArtists, getArtist, getAlbum, getSong, search3, stream, getCoverArt, playlists, star/unstar, scrobble.
- Scanner: walk music folder, incremental by mtime+size, `notify` watcher, background task with progress exposed to admin panel.
- Storage: local folder (Coolify volume). S3 behind a trait = optional later phase.

## Admin panel
- Askama + HTMX + small CSS, embedded via rust-embed. No Node, no WASM. Dark minimal UI.
- Pages: login, dashboard (counts, disk use, last scan, active streams), library browser with tag editing, upload (drag/drop, multi-file, progress), scan controls with live progress (SSE), users (create, reset password, role), playlists, settings (quality tiers, which tiers to pre-build, allow original streaming, download expiry days), logs view.
- Additions: analysis job page (progress, pause/resume, workers), recommendation settings (autoplay default, radio mix weights), lyrics settings, per-user stats, share link management, active group sessions (end button; guest join on/off, max members, max length), per-user device list + revoke, disable downloads per user.

## Client app
- Flutter (`client/`): Riverpod, go_router, dio; tokens in the platform keychain (flutter_secure_storage), offline downloads in local SQLite (sqflite).
- Playback: just_audio (ExoPlayer on Android, AVPlayer on macOS, libmpv via media_kit on Linux and Windows) behind one engine interface; audio_service for MediaSession, MPRIS and Windows media controls.
- Browser web player (`app/`, SvelteKit static, TypeScript, Tailwind), embedded in the server and served at `/`: browse, search, queue, lyrics, history, Wrapped, friends, settings. Downloads, Connect and group play are app-only.
- Features: login to server URL, browse artists/albums/songs/playlists, search, queue (reorder, shuffle, repeat), gapless, favorites, offline downloads (encrypted), resume position, sleep timer, quality picker (Wi-Fi / mobile / downloads), dark full-screen UI.

## Spotify-like features (own library only)
- Home feed `GET /api/v1/home`: Jump back in, Recently played, Made for you (daily mixes), New in library, Top songs this month, Forgotten favorites (liked, not played 60+ days).
- Song/artist/album radio; autoplay when queue ends; Daily Mix 1-6 (cluster top tracks by sound, nightly); Discover Weekly (30 songs, Monday); smart shuffle (mix in recommendations, marked).
- Recommendations: bliss-audio with `symphonia-all` feature → vectors in SQLite, nearest neighbours; mix with same artist/genre/year, plays, skips (skip <30s = negative), likes, co-listen counts. Low-priority background job (1 worker, pausable, resumes after restart).
- Library: Liked Songs, save albums, follow artists, playlist folders, 2x2 mosaic covers or custom upload, collaborative playlists, smart playlists (genre, year, play count, added date, rating, not played in X days), share links (public, optional expiry, small web player page).
- Search: FTS5 trigram, grouped results (top, songs, artists, albums, playlists), recent searches, search inside lyrics.
- Playback: gapless, crossfade 0-12s, loudness normalization (ReplayGain tags, else EBU R128 via `ebur128` during scan), EQ presets, play next vs add to queue, repeat, speed, sleep timer (end of track).
- Synced lyrics: embedded LRC → `.lrc` sidecar → LRCLIB API (no key), cached in DB, admin can disable online lookup. Tap a line to seek.
- Now Playing: background from dominant album-art color, swipe next/prev.

## Connect
- Every app registers as a device over WebSocket `/api/v1/ws`. Device picker; transfer playback keeping position; remote volume. Server holds per-user playback state so any device can resume.

## Group play
- Jam (one host plays out loud, others control) and Listen together (everyone plays, in sync within ~100 ms).
- 6-char code, share link, QR. Account join or optional guest join (admin setting).
- HARD LIMIT 5 people incl. host, enforced server-side, 6th gets "session is full". Host can kick, lock, end.
- Shared queue with "added by"; permissions (add/skip/reorder/play-pause: host only / everyone / vote); vote to skip (> half); upvotes; per-person queue limit; fair queue (round robin); autoplay radio from members' tastes.
- Social: member list, reactions, session chat, recap + save as playlist.
- Sync: server is source of truth (track, state, position at server time, queue, members, permissions), in memory + persisted to SQLite. Clock sync (NTP-style, median of ~5, every ~30 s). Scheduled actions ~500 ms in the future. Drift correction every ~2 s: <40 ms nothing; 40-500 ms rate nudge 0.97-1.03; >500 ms seek. Per-device latency offset + tap calibration. Late join computes position. Host leaves → oldest member becomes host.
- Server: in-process hub (tokio broadcast per session + actor owning state). Typed versioned serde messages in crates/core. Rate-limit reactions/chat/votes. REST create/join/leave/end + code lookup.

## Stats and social
- Listening history (timestamp, duration, device). Scrobble to ListenBrainz and Last.fm (per-user token). Wrapped page (yearly/monthly top artists, songs, genres, minutes). Optional friend activity.

## Fast streaming format
- Pre-build with ffmpeg in a low-priority job after scan/upload (1 worker, pausable, resumes). AAC-LC in .m4a with `-movflags +faststart`.
- Tiers: Low 96, Normal 160 (default), High 256 kbps. Admin chooses pre-built tiers (default Normal; others built on first request then kept). Optional Original tier if admin allows.
- Normalize sample rate to 44.1/48 kHz, keep loudness as metadata (don't bake volume), strip embedded cover art.
- Tier missing on play: transcode on the fly into the stream AND save it. Limit concurrent on-the-fly transcodes (2).
- Storage `/data/transcodes/<track_id>/<tier>.m4a`. Admin shows cache size, rebuild, clear tier.
- Short-lived signed URLs `/api/v1/stream/<id>?tier=normal&exp=..&sig=..` with Range, ETag, long cache headers.
- Client preloads next track a few seconds before the end.

## Downloads (encrypted, in-app only)
- Download compressed tier, store AES-256-GCM in 64 KB chunks (own nonce each), random names, `.mcache`, private app folder; metadata in local SQLite.
- Per-device download key issued at login, stored in the OS keychain.
- Playback via tiny local HTTP server in app (127.0.0.1, random port, per-session token) decrypting with Range support.
- Check-in at least every 30 days (admin setting) or downloads lock; revoked user/device → locked at next check-in.
- Download song/album/playlist; auto-download Liked; Wi-Fi only default; storage limit (remove oldest); resume (Range); queue with progress. Offline queue/likes/history sync later.

## Repo layout
crates/server, crates/core, client/ (Flutter app), app/ (web player), deploy/Dockerfile + docker-compose.yml, landing/, .github/workflows.

## Deployment
- Dockerfile build pack (not Nixpacks). Multi-stage, cargo-chef; release lto thin, codegen-units 1, strip, opt 3; runtime distroless cc-debian12 (or bookworm-slim) + static ffmpeg. Non-root. HEALTHCHECK `/health`.
- Volumes `/music` (ro ok), `/data`. Env: MUSIC_DIR, DATA_DIR, PORT, PUBLIC_URL, JWT_SECRET, ADMIN_USER, ADMIN_PASSWORD (first run), STREAM_SIGNING_KEY, TRANSCODE_WORKERS (1), PREBUILD_TIERS (normal), RUST_LOG.
- CI builds image to GHCR; build-from-repo still works. Backups: `VACUUM INTO` via Coolify scheduled task.

## Done checks
1. cargo test and cargo clippy -- -D warnings pass.
2. docker compose up with 100+ mixed files (mp3, flac, m4a, ogg/opus): all tracks have titles, artists, albums, covers; idle RAM < ~50 MB.
3. `curl -H "Range: bytes=1000000-" <signed URL>` → 206 with right bytes; seeking in app works.
4. Existing Subsonic client (Symfonium/Feishin) logs in, browses, plays.
5. Real Android: background playback with screen off, lock-screen controls.
6. Admin: upload 5 files, they appear without restart; non-admin gets 403 on admin routes.
7. Image size well under ~150 MB.
8. ffprobe Normal tier: AAC ~160 kbps, moov at start; already-built track starts < 1 s; expired signed URL → 403.
9. Downloads play offline + seek; files don't play in VLC; revoke locks at next check-in.
10. 6th group join gets "session is full".
11. Song radio 25+ songs, no repeats, similar mood; skipped songs stop showing up.
12. Synced lyrics in time, tap to seek.
13. Connect: play on phone starts desktop within ~1 s; moving back keeps position.
14. Jam: 3 devices, add shows on others within ~1 s with "added by"; guest without skip rights refused by server; vote-to-skip at majority.
15. Listen together: in sync within ~100 ms after 10 min; 20 s Wi-Fi drop rejoins at right spot; host leaving passes host.
16. bliss analysis on 100 files doesn't make streaming stutter; idle RAM after analysis < ~50 MB.
