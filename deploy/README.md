# Deploying Mesic

One container: the `mesic-server` binary plus a small audio-only ffmpeg (built from source) on a distroless
(`cc-debian12`) base, running as uid/gid 65532. Image built by
`.github/workflows/image.yml` and published as `ghcr.io/aka-nahal/mesic`.

| Tag | When | Platforms |
|---|---|---|
| `latest`, `sha-<short>` | every push to `main` | linux/amd64 |
| `X.Y.Z`, `X.Y`, `stable`, `sha-<short>` | tag `vX.Y.Z` | linux/amd64, linux/arm64 |

`stable` is the newest release; use it in production so a redeploy (or the admin panel's
**Update now**) moves to the newest release. `latest` follows `main` only (release tags do not
move it), so it is always amd64.

## Coolify

Pick one of these:

1. **Dockerfile (build from repo).** New resource, then Public/Private repository, Build Pack **Dockerfile**.
   Base Directory `/`, Dockerfile Location `/deploy/Dockerfile`. Ports Exposes `8080`.
2. **Docker Compose (build from repo).** Build Pack **Docker Compose**, Base Directory `/`,
   Docker Compose Location `/deploy/docker-compose.yml`. Coolify reads the `${VAR}` entries
   and shows them as environment variables. All are optional.
3. **Prebuilt image (fastest deploys, recommended once a release is published).** New resource, then Docker Image,
   `ghcr.io/aka-nahal/mesic:stable` (newest release; `latest` follows `main`). If the package is private, add a GHCR login on the server
   (`docker login ghcr.io` with a PAT that has `read:packages`). Ports Exposes `8080`.

For options 1 and 3, add the volumes under **Persistent Storage**:

| Container path | Purpose |
|---|---|
| `/music` | Music library, mounted read-write so the admin file manager and tag editor can change it. Add `:ro` to lock it. |
| `/data` | SQLite DBs, transcodes, cover cache, backups. A named volume. |

The image has its own `HEALTHCHECK` (`mesic-server healthcheck`, which calls `GET /health`).
Coolify uses it automatically. Set the domain to port 8080.

On a plain Docker host, the one-line installer
([`landing/public/install.sh`](../landing/public/install.sh)) writes its own compose file with the
same settings; see the [docs](https://mesic.lonedetective.moe/docs/install/#one-line).

## Environment

These are read by the compose file, not the server: `MESIC_TAG` (image tag, default `stable`)
and `HOST_PORT` (default `8080`; `127.0.0.1:8080` keeps it on this machine). `MUSIC_HOST_DIR`
(default `./music`) is the music folder on the host; uid 65532 must be able to read it.

| Variable | Default | Notes |
|---|---|---|
| `PUBLIC_URL` | (none) | External URL, e.g. `https://music.example.com`. Set it: it is used in share links and signed stream URLs, and an `https://` value marks the admin cookie `Secure`. |
| `JWT_SECRET` | random, saved in `/data` | Optional. If set, random 32+ bytes (`openssl rand -hex 32`). |
| `STREAM_SIGNING_KEY` | random, saved in `/data` | Optional. If set, random 32+ bytes. Rotating it invalidates outstanding stream URLs. |
| `ADMIN_USER` | `admin` | Read on first run only, when no users exist. |
| `ADMIN_PASSWORD` | (none) | Read on first run only. Remove it after the admin user exists. |
| `MUSIC_DIR` | `/music` | |
| `DATA_DIR` | `/data` | |
| `PORT` | `8080` | |
| `FFMPEG_PATH` | `/usr/local/bin/ffmpeg` | Audio-only ffmpeg built into the image. |
| `TRANSCODE_WORKERS` | `1` | Background pre-build workers. |
| `PREBUILD_TIERS` | `normal` | Comma list of `low`, `normal`, `high`. |
| `RUST_LOG` | `info` | |

API keys and tokens are not environment variables. Set them in the admin panel under
**Admin → Settings → Integrations**: the Last.fm API key and shared secret (lets users link
Last.fm), and the Coolify deploy webhook URL, API token and method (POST for current Coolify
v4, GET for old versions or other hooks). They are stored in the database, apply without a
restart, and saved secrets are never shown again (leave a field blank to keep it, or tick
**Clear**). If `LASTFM_API_KEY`, `LASTFM_API_SECRET` or `UPDATE_WEBHOOK_URL` / `_TOKEN` /
`_METHOD` are still set from an older version, the first start copies them there once and logs
that they are deprecated; remove them from the resource afterwards.

## Updates

The server checks `api.github.com` once a day for a new release (setting **Check GitHub for new
releases**; nothing about your server is sent). When one exists, the dashboard shows a banner.
**Update now** checks that the release image is on GHCR, then calls Coolify's deploy webhook,
which pulls `:stable` again and restarts the container. **Update automatically** does the same
once per new release.

1. Use the image `ghcr.io/aka-nahal/mesic:stable` (option 3 above).
2. In Coolify, open the resource, **Webhooks**, copy the **Deploy Webhook** URL
   (`https://coolify.example/api/v1/deploy?uuid=...&force=false`).
3. Create an API token under **Keys & Tokens**, **API tokens**, with the `deploy` permission.
4. In Mesic, open **Admin → Settings → Integrations**, paste the URL and the token, and save.
   No redeploy needed.

Without them, the banner tells you to redeploy in Coolify, or with Compose:
`docker compose pull && docker compose up -d`.

## Reverse proxy

Run Mesic behind a TLS-terminating proxy (Coolify/Traefik, Caddy, nginx). The admin session
cookie is marked `Secure` when `PUBLIC_URL` starts with `https://` or the request carries
`X-Forwarded-Proto: https`. The server trusts that header as sent, so only expose port 8080
through the proxy, and have the proxy overwrite (not pass through) `X-Forwarded-Proto`.

## Backups

The database lives in `/data/*.db` (SQLite, WAL). Copying the files while the server runs can
produce a torn copy. Use the built-in snapshot instead, which runs `VACUUM INTO` and gives a
consistent single-file copy:

```
/app/mesic-server backup /data/backups/mesic-$(date +%Y%m%d-%H%M%S).db
```

In Coolify, open the resource, then **Scheduled Tasks**, then Add:

- Command: the line above
- Frequency: `17 3 * * *` (daily, 03:17)
- Container: `mesic` (when using Compose)

The default image tag variant (`debug-nonroot`) includes a minimal busybox shell. Coolify runs
scheduled tasks through `sh -c`, which needs that shell. If you build with
`--build-arg RUNTIME_TAG=nonroot` (no shell), run `mesic-server backup` with no argument
instead. It writes `/data/backups/mesic-<timestamp>.db` itself.

Snapshots stay on the `/data` volume, so copy them off the host (e.g. Coolify's S3 backup of
the volume, restic, or rsync of the volume directory), and prune old ones.
Transcodes (`/data/transcodes`) and cover thumbnails can be rebuilt and do not need backups.

### Restore

1. Stop the resource in Coolify (or `docker compose stop mesic`).
2. Copy the snapshot over the live DB and remove stale WAL files, from a throwaway container
   that mounts the volume:
   ```
   docker run --rm -v <data-volume>:/data -v "$PWD":/backup alpine sh -c \
     'cp /backup/mesic-YYYYMMDD-HHMMSS.db /data/mesic.db && rm -f /data/mesic.db-wal /data/mesic.db-shm && chown 65532:65532 /data/mesic.db'
   ```
   (`docker volume ls` shows the volume name. Coolify prefixes it with the resource id.)
3. Start the resource again.

## Local test

```
scripts/gen-test-library.sh deploy/music 120     # 120 tagged files, mixed formats
cd deploy && JWT_SECRET=dev STREAM_SIGNING_KEY=dev ADMIN_PASSWORD=admin docker compose up --build
docker stats --no-stream                         # idle RAM
docker image ls ghcr.io/aka-nahal/mesic          # image size
```
