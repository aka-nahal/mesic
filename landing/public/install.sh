#!/bin/sh
# Mesic server installer.
#
#   curl -fsSL https://mesic.lonedetective.moe/install.sh | sh
#
# Sets up Mesic with Docker Compose in ~/mesic (a compose file, a .env with a random admin
# password, and a music folder), starts it and prints where to sign in. Run it again to update:
# it keeps your .env and pulls the newest release.
#
# Options, as environment variables (put them before `sh`: `... | MESIC_PORT=9000 sh`):
#   MESIC_DIR         install folder                      (default ~/mesic)
#   MESIC_MUSIC_DIR   your music folder on this machine   (default $MESIC_DIR/music)
#   MESIC_PORT        port on this machine                (default 8080)
#   MESIC_PUBLIC_URL  external address, e.g. https://music.example.com (default empty)
#   MESIC_ADMIN_USER  first admin's name                  (default admin)
#   MESIC_TAG         image tag                           (default stable)
#
# Source: https://github.com/aka-nahal/mesic/blob/main/landing/public/install.sh

set -eu

# Everything runs from main, called on the last line, so a cut-off download runs nothing.
main() {
  if [ -t 1 ]; then
    BOLD=$(printf '\033[1m'); PINK=$(printf '\033[38;5;162m'); RED=$(printf '\033[31m'); RESET=$(printf '\033[0m')
  else
    BOLD=''; PINK=''; RED=''; RESET=''
  fi

  dir=${MESIC_DIR:-$HOME/mesic}
  music=${MESIC_MUSIC_DIR:-$dir/music}
  port=${MESIC_PORT:-8080}
  public_url=${MESIC_PUBLIC_URL:-}
  admin_user=${MESIC_ADMIN_USER:-admin}
  tag=${MESIC_TAG:-stable}

  say "${PINK}${BOLD}Mesic${RESET} installer"

  find_docker
  find_compose

  new_music=0
  [ -d "$music" ] || new_music=1
  mkdir -p "$dir" "$music"
  # The server runs as uid 65532. As root, hand it a new music folder so the file manager and
  # tag editor can write there; as another user the folder stays yours and the server only reads it.
  if [ $new_music -eq 1 ]; then
    chmod 755 "$music"
    if [ "$(id -u)" -eq 0 ]; then chown 65532:65532 "$music"; fi
  fi
  dir=$(cd "$dir" && pwd)
  music=$(cd "$music" && pwd)
  cd "$dir"

  write_compose

  new_install=0
  if [ -f .env ]; then
    say "Keeping your settings in $dir/.env"
  else
    new_install=1
    password=$(random_password)
    (umask 077; cat > .env) <<EOF
# Mesic settings, read by docker compose. See https://mesic.lonedetective.moe/docs/configuration/
MESIC_TAG=$tag
HOST_PORT=$port
MUSIC_HOST_DIR=$music
PUBLIC_URL=$public_url
# Only read on the first start, to create the admin account. Change the password in the admin
# panel afterwards; you can then delete this line.
ADMIN_USER=$admin_user
ADMIN_PASSWORD=$password
EOF
  fi

  # Port and music folder from .env, so a rerun reports what is really in use.
  port=$(env_value HOST_PORT "$port")
  music=$(env_value MUSIC_HOST_DIR "$music")

  say "Downloading the image (about 72 MB)..."
  $COMPOSE pull --quiet 2>/dev/null || $COMPOSE pull
  say "Starting Mesic..."
  $COMPOSE up -d --remove-orphans

  printf 'Waiting for the server'
  ok=0
  i=0
  while [ $i -lt 60 ]; do
    if probe "http://127.0.0.1:$port/health"; then ok=1; break; fi
    printf '.'
    sleep 2
    i=$((i + 1))
  done
  printf '\n'

  if [ $ok -ne 1 ]; then
    say "${RED}Mesic did not answer on port $port yet.${RESET} Check the log:"
    say "  cd $dir && $COMPOSE logs mesic"
    exit 1
  fi

  host=$(host_address)
  say ""
  say "${BOLD}Mesic is running.${RESET}"
  say ""
  say "  Admin panel   http://$host:$port/admin"
  say "  Web player    http://$host:$port/"
  if [ $new_install -eq 1 ]; then
    say "  Sign in as    $admin_user"
    say "  Password      $password"
    say "                (also in $dir/.env; change it in the admin panel)"
  fi
  say ""
  say "  Music folder  $music"
  say "  Settings      $dir/.env"
  say ""
  say "Put your music in the music folder; Mesic picks new files up by itself."
  say "Update later by running this installer again, or: cd $dir && $COMPOSE pull && $COMPOSE up -d"
  say "Next steps: https://mesic.lonedetective.moe/docs/first-steps/"
}

say() { printf '%s\n' "$*"; }

die() {
  printf '%sError:%s %s\n' "$RED" "$RESET" "$*" >&2
  exit 1
}

have() { command -v "$1" >/dev/null 2>&1; }

# DOCKER: `docker`, or `sudo docker` when this user can't reach the Docker daemon.
find_docker() {
  if ! have docker; then
    die "Docker is not installed. Install it first (Linux: curl -fsSL https://get.docker.com | sh,
       macOS and Windows: Docker Desktop), then run this again.
       Guide: https://mesic.lonedetective.moe/docs/install/"
  fi
  if docker info >/dev/null 2>&1; then
    DOCKER=docker
  elif [ "$(id -u)" -ne 0 ] && have sudo && sudo docker info >/dev/null 2>&1; then
    say "Using sudo for Docker (add yourself to the docker group to skip this)."
    DOCKER="sudo docker"
  else
    die "Docker is installed but not running, or you don't have access to it. Start Docker and try again."
  fi
}

# COMPOSE: the compose plugin (`docker compose`) or the old standalone `docker-compose`.
find_compose() {
  if $DOCKER compose version >/dev/null 2>&1; then
    COMPOSE="$DOCKER compose"
  elif have docker-compose; then
    case $DOCKER in sudo*) COMPOSE="sudo docker-compose" ;; *) COMPOSE=docker-compose ;; esac
  else
    die "Docker Compose is missing. Install the Docker Compose plugin (docker-compose-plugin) and try again."
  fi
}

# The compose file is the installer's: it is rewritten on every run. Your settings live in .env.
write_compose() {
  cat > docker-compose.yml <<'EOF'
# Written by the Mesic installer (https://mesic.lonedetective.moe/install.sh), which replaces
# this file when you run it again. Put your settings in .env next to it.
services:
  mesic:
    image: ghcr.io/aka-nahal/mesic:${MESIC_TAG:-stable}
    restart: unless-stopped
    ports:
      - "${HOST_PORT:-8080}:8080"
    volumes:
      - ${MUSIC_HOST_DIR:-./music}:/music
      - mesic-data:/data
    environment:
      MUSIC_DIR: /music
      DATA_DIR: /data
      PORT: "8080"
      PUBLIC_URL: ${PUBLIC_URL:-}
      ADMIN_USER: ${ADMIN_USER:-admin}
      ADMIN_PASSWORD: ${ADMIN_PASSWORD:-}
      TRANSCODE_WORKERS: ${TRANSCODE_WORKERS:-1}
      PREBUILD_TIERS: ${PREBUILD_TIERS:-normal}
      RUST_LOG: ${RUST_LOG:-info}

volumes:
  mesic-data:
EOF
}

random_password() {
  if have openssl; then
    openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | cut -c1-20
  else
    LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 20
  fi
}

# env_value NAME DEFAULT: NAME's value in ./.env, else DEFAULT.
env_value() {
  v=$(sed -n "s/^$1=//p" .env | tail -n 1)
  printf '%s' "${v:-$2}"
}

probe() {
  if have curl; then
    curl -fsS -o /dev/null --max-time 3 "$1" 2>/dev/null
  elif have wget; then
    wget -q -O /dev/null -T 3 "$1" 2>/dev/null
  else
    # No HTTP client: ask the container's own health check.
    $COMPOSE exec -T mesic /app/mesic-server healthcheck >/dev/null 2>&1
  fi
}

# This machine's LAN address for the links, else localhost.
host_address() {
  a=''
  if have hostname; then a=$(hostname -I 2>/dev/null | awk '{print $1}') || a=''; fi
  if [ -z "$a" ] && have ipconfig; then a=$(ipconfig getifaddr en0 2>/dev/null) || a=''; fi
  printf '%s' "${a:-localhost}"
}

main "$@"
