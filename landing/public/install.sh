#!/bin/sh
# Mesic server installer.
#
#   curl -fsSL https://mesic.lonedetective.moe/install.sh | sh
#
# Sets up Mesic with Docker Compose in ~/mesic (a compose file, a .env with a random admin
# password, and a music folder), starts it and prints where to sign in. Run it again to update:
# it keeps your settings and data and pulls the newest release.
#
# Options, as environment variables (put them before `sh`: `... | MESIC_PORT=9000 sh`):
#   MESIC_DIR         install folder                      (default ~/mesic)
#   MESIC_MUSIC_DIR   your music folder on this machine   (default $MESIC_DIR/music)
#   MESIC_PORT        port on this machine, or address:port such as 127.0.0.1:8080 (default 8080)
#   MESIC_PUBLIC_URL  external address, e.g. https://music.example.com (default empty)
#   MESIC_ADMIN_USER  first admin's name                  (default admin)
#   MESIC_TAG         image tag                           (default stable)
# On a rerun, the options you set are changed in .env; the others stay as they are.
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
  dir=$(expand_home "$dir")
  read_options
  # Compose prefers these over .env, so a stray one in your shell would win over your settings.
  unset MESIC_TAG HOST_PORT MUSIC_HOST_DIR PUBLIC_URL ADMIN_USER ADMIN_PASSWORD CDPATH

  say "${PINK}${BOLD}Mesic${RESET} installer"

  find_docker
  find_compose

  # Relative folders count from where you started the installer, so resolve both before the cd.
  mkdir -p -- "$dir" || die "Can't create $dir. Choose another folder with MESIC_DIR."
  dir=$(cd -- "$dir" && pwd) || die "Can't open $dir."
  new_install=1
  if [ -e "$dir/.env" ]; then
    new_install=0
    [ -r "$dir/.env" ] || die "Can't read $dir/.env. Run this as the user who installed Mesic."
  fi
  check_compose_file
  find_project
  if [ $new_install -eq 1 ]; then
    check_other_install
    [ -n "$opt_music" ] || opt_music=$dir/music
  fi
  if [ -n "$opt_music" ]; then prepare_music; fi
  cd -- "$dir"

  write_compose

  # Is there a database from an earlier start? Then the admin account exists and ADMIN_* do nothing.
  running=$($COMPOSE ps -q mesic 2>/dev/null) || running=''
  had_data=0
  if [ -n "$running" ] || $DOCKER volume inspect "${project}_mesic-data" >/dev/null 2>&1; then had_data=1; fi

  if [ $new_install -eq 1 ]; then
    write_env
    split_port "$(env_value HOST_PORT 8080)"
    check_port
  else
    # Before .env changes: a busy MESIC_PORT must not end up in a working install's settings.
    split_port "${opt_port:-$(env_value HOST_PORT 8080)}"
    check_port
    say "Keeping your settings in $dir/.env"
    update_env
  fi

  # From .env, so a rerun reports what is really in use.
  split_port "$(env_value HOST_PORT 8080)"
  music=$(env_value MUSIC_HOST_DIR "$dir/music")
  case $music in ./*) music=$dir/${music#./} ;; esac
  check_music

  say "Downloading the image (about 72 MB)..."
  $COMPOSE pull --quiet 2>/dev/null || $COMPOSE pull ||
    die "Could not download the image (Docker's message is above). Check the internet connection
       and run this again. Your settings and data are safe."
  say "Starting Mesic..."
  $COMPOSE up -d --remove-orphans ||
    die "Docker could not start Mesic (its message is above). If the port is in use, choose another
       by running this again with MESIC_PORT, for example: ... | MESIC_PORT=9000 sh"

  wait_until_up

  case $bind in
    '' | 0.0.0.0 | '[::]') host=$(host_address) ;;
    127.* | '[::1]') host=localhost ;;
    *) host=$bind ;;
  esac
  say ""
  say "${BOLD}Mesic is running.${RESET}"
  say ""
  say "  Admin panel   http://$host:$port/admin"
  say "  Web player    http://$host:$port/"
  password=$(env_value ADMIN_PASSWORD '')
  if [ $had_data -eq 0 ]; then
    say "  Sign in as    $(env_value ADMIN_USER admin)"
    if [ -n "$password" ]; then
      say "  Password      $password"
      say "                (also in $dir/.env; change it in the admin panel)"
    else
      say "  Password      in the log: cd $(sh_quote "$dir") && $COMPOSE logs mesic"
    fi
  elif [ $new_install -eq 1 ]; then
    say "  Sign in       with your existing account: data from an earlier install was found and kept."
    say "                If there is no account yet, use the name and password in $dir/.env"
  else
    say "  Sign in       with your existing account"
    if [ -n "$password" ]; then say "                (the first admin's name and password are in $dir/.env)"; fi
  fi
  say ""
  say "  Music folder  $music"
  say "  Settings      $dir/.env"
  say ""
  say "Put your music in the music folder; Mesic picks new files up by itself."
  say "Update later by running this installer again, or:"
  say "  cd $(sh_quote "$dir") && $COMPOSE pull && $COMPOSE up -d"
  say "Next steps: https://mesic.lonedetective.moe/docs/first-steps/"
}

say() { printf '%s\n' "$*"; }

warn() { printf '%sNote:%s %s\n' "$BOLD" "$RESET" "$*" >&2; }

die() {
  printf '%sError:%s %s\n' "$RED" "$RESET" "$*" >&2
  exit 1
}

have() { command -v "$1" >/dev/null 2>&1; }

# A quoted "~/Music" reaches us with the ~ still in it.
expand_home() {
  # shellcheck disable=SC2088
  case $1 in
    '~') printf '%s' "$HOME" ;;
    '~/'*) printf '%s/%s' "$HOME" "${1#??}" ;;
    *) printf '%s' "$1" ;;
  esac
}

# sh_quote TEXT: TEXT ready to paste into a shell.
sh_quote() {
  case $1 in
    *[!A-Za-z0-9_./-]*) printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;;
    *) printf '%s' "$1" ;;
  esac
}

# The MESIC_* options, checked before anything is changed. Empty means not set.
read_options() {
  opt_music=$(expand_home "${MESIC_MUSIC_DIR:-}")
  opt_port=${MESIC_PORT:-}
  opt_url=${MESIC_PUBLIC_URL:-}
  opt_url_set=${MESIC_PUBLIC_URL+1}
  opt_user=${MESIC_ADMIN_USER:-}
  opt_tag=${MESIC_TAG:-}

  if [ -n "$opt_port" ]; then
    split_port "$opt_port"
    case $port in
      '' | 0* | *[!0-9]* | ??????*) port=0 ;;
    esac
    if [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
      die "MESIC_PORT must be a port from 1 to 65535, not \"$opt_port\"."
    fi
    case $bind in
      *[!0-9.]*) case $bind in '['*']') ;; *) die "MESIC_PORT=$opt_port: use a port, or an IP address and port." ;; esac ;;
    esac
  fi
  case $opt_url in
    '' | http://?* | https://?*) ;;
    *) die "MESIC_PUBLIC_URL must start with http:// or https://, for example https://$opt_url" ;;
  esac
  case $opt_tag in
    *[!A-Za-z0-9_.-]*) die "MESIC_TAG is not a valid image tag: $opt_tag" ;;
  esac
  for v in "$opt_music" "$opt_url" "$opt_user"; do env_quote "$v" >/dev/null; done
}

# split_port VALUE: sets port, and bind to the address before it ("127.0.0.1:8080") or ''.
split_port() {
  port=${1##*:}
  bind=''
  case $1 in *:*) bind=${1%:*} ;; esac
}

# DOCKER: `docker`, or `sudo docker` when this user can't reach the Docker daemon.
find_docker() {
  if ! have docker; then
    die "Docker is not installed. Install it first (Linux: curl -fsSL https://get.docker.com | sh,
       macOS and Windows: Docker Desktop), then run this again.
       Guide: https://mesic.lonedetective.moe/docs/install/"
  fi
  if err=$(docker info 2>&1 >/dev/null); then
    DOCKER=docker
    return
  fi
  # sudo only helps when a daemon is there and refuses this user; don't ask for a password otherwise.
  if [ "$(id -u)" -ne 0 ] && have sudo && docker_refused; then
    say "Your user can't reach Docker, so this uses sudo, which may ask for your password."
    say "(Add yourself to the docker group to skip this.)"
    if sudo docker info >/dev/null; then
      DOCKER="sudo docker"
      return
    fi
  fi
  if [ -n "$err" ]; then printf '%s\n' "$err" >&2; fi
  if [ "$(uname -s)" = Darwin ]; then
    hint="Open Docker Desktop, wait until it says it is running, then run this again."
  elif is_wsl; then
    hint="Start Docker Desktop in Windows and turn on this distribution under
       Settings > Resources > WSL integration, then run this again."
  else
    hint="Start it (usually: sudo systemctl start docker), then run this again."
  fi
  die "Docker is installed but not running, or you don't have access to it (its message is above).
       $hint"
}

docker_refused() {
  case $err in *[Pp]"ermission denied"*) return 0 ;; esac
  [ "$(uname -s)" != Darwin ] && [ -S /var/run/docker.sock ]
}

is_wsl() { grep -qi microsoft /proc/version 2>/dev/null; }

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

# Never replace, or get shadowed by, a compose file this installer didn't write.
check_compose_file() {
  for f in compose.yaml compose.yml docker-compose.yaml docker-compose.yml; do
    [ -e "$dir/$f" ] || continue
    if [ $f = docker-compose.yml ] && grep -q 'Written by the Mesic installer' "$dir/$f"; then continue; fi
    die "$dir/$f was not written by this installer, so it was left alone.
       To update that setup: cd $(sh_quote "$dir") && $COMPOSE pull && $COMPOSE up -d
       To install somewhere else, set MESIC_DIR to another folder."
  done
}

# project: the name Compose gives this install, which its container and data volume carry.
find_project() {
  project=''
  if [ $new_install -eq 0 ]; then project=$(cd -- "$dir" && env_value COMPOSE_PROJECT_NAME ''); fi
  project=${COMPOSE_PROJECT_NAME:-$project}
  if [ -z "$project" ]; then
    project=$(basename -- "$dir" | tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -cd 'a-z0-9_-' | sed 's/^[_-]*//')
  fi
  [ -n "$project" ] || die "The name of the install folder ($dir) needs a letter a-z or a digit."
}

# Two folders with the same name share one container and data volume, so a second install would
# take over the first one with an empty music folder. Stop and point at the first instead.
check_other_install() {
  id=$($DOCKER ps -aq --filter "label=com.docker.compose.project=$project" \
    --filter label=com.docker.compose.service=mesic 2>/dev/null | head -n 1) || id=''
  [ -n "$id" ] || return 0
  other=$($DOCKER inspect -f '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$id" 2>/dev/null) || other=''
  if [ -z "$other" ] || is_gone "$other"; then return 0; fi
  if [ "$(cd -- "$other" 2>/dev/null && pwd -P)" = "$(cd -- "$dir" && pwd -P)" ]; then return 0; fi
  die "Mesic is already installed in $other.
       To update it, run this as the user who installed it, with MESIC_DIR=$(sh_quote "$other")
       For a second server, use a folder with another name, such as MESIC_DIR=~/mesic2, and another MESIC_PORT."
}

# is_gone PATH: PATH doesn't exist, as opposed to being in a folder this user can't look into.
is_gone() {
  p=$1
  [ ! -e "$p" ] || return 1
  while [ ! -e "$p" ]; do p=$(dirname -- "$p"); done
  [ -x "$p" ]
}

# Makes the folder in opt_music if needed, and opt_music absolute.
prepare_music() {
  case $opt_music in
    *:* | *\\*) die "Docker can't use a music folder with : or \\ in its path: $opt_music" ;;
  esac
  if [ ! -d "$opt_music" ]; then
    mkdir -p -- "$opt_music" || die "Can't create the music folder $opt_music. Create it yourself, or set MESIC_MUSIC_DIR."
    say "Created the music folder $opt_music"
    chmod 755 "$opt_music"
    # The server runs as uid 65532. As root, hand it the new folder so the file manager and tag
    # editor can write there; as another user the folder stays yours and the server only reads it.
    if [ "$(id -u)" -eq 0 ]; then chown 65532:65532 "$opt_music" || :; fi
  fi
  opt_music=$(cd -- "$opt_music" && pwd) || die "Can't open the music folder $opt_music."
  case $opt_music in
    *:* | *\\*) die "Docker can't use a music folder with : or \\ in its path: $opt_music" ;;
  esac
  env_quote "$opt_music" >/dev/null
}

# Says so when the server (uid 65532) can't read the music folder. Docker Desktop maps
# permissions itself, so macOS is skipped.
check_music() {
  case $music in *'$'* | '~'*) [ -d "$music" ] || return 0 ;; esac
  if [ ! -d "$music" ]; then
    if is_gone "$music"; then warn "The music folder $music doesn't exist. Is its drive connected?"; fi
    return 0
  fi
  [ "$(uname -s)" != Darwin ] || return 0
  # shellcheck disable=SC2012
  access=$(ls -ldn -- "$music" 2>/dev/null | awk 'NR == 1 {
    at = ($3 == 65532) ? 2 : ($4 == 65532) ? 5 : 8
    if (substr($1, 11, 1) == "+") print "acl"; else print substr($1, at, 3)
  }')
  case $access in
    acl | r?[xst] | '') ;;
    *)
      warn "Mesic (user id 65532) can't read $music. To let it:
      chmod -R o+rX $(sh_quote "$music")"
      ;;
  esac
}

# Stops when another program has the port; Docker's own error for that is hard to read.
check_port() {
  # A running Mesic on this port is ours. One without a published port has its own network setup.
  if [ -n "$running" ]; then
    published=$($COMPOSE port mesic 8080 2>/dev/null) || published=''
    case $published in '' | *":$port") return 0 ;; esac
  fi
  have curl || return 0
  # Any connection counts, whatever the program there speaks.
  t=$(no_proxy_env curl -gs -o /dev/null --max-time 3 -w '%{time_connect}' "http://$(local_address):$port/" 2>/dev/null) || :
  case $t in
    *[1-9]*)
      die "Port $port is already used by another program. Choose another one with MESIC_PORT, for example:
       curl -fsSL https://mesic.lonedetective.moe/install.sh | $(rerun_dir)MESIC_PORT=${bind:+$bind:}$((port < 65535 ? port + 1 : 8081)) sh
       If that program is a Mesic you installed in another folder, set MESIC_DIR to that folder instead."
      ;;
  esac
}

# "MESIC_DIR=... " for the commands we print, when it isn't the default.
rerun_dir() {
  if [ "$dir" != "$HOME/mesic" ]; then printf 'MESIC_DIR=%s ' "$(sh_quote "$dir")"; fi
}

# The compose file is the installer's: it is rewritten on every run. Your settings live in .env.
write_compose() {
  cat > .docker-compose.yml.new <<'EOF' || die "Can't write to $dir. Run this as the user who installed Mesic."
# Written by the Mesic installer (https://mesic.lonedetective.moe/install.sh), which replaces
# this file when you run it again. Put your settings in .env next to it, and other changes in
# docker-compose.override.yml, which Docker Compose adds to this file.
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
  # Comments aside, does it differ from the last one? Then someone edited it: keep their copy.
  if [ -f docker-compose.yml ] &&
    [ "$(grep -v '^#' docker-compose.yml)" != "$(grep -v '^#' .docker-compose.yml.new)" ]; then
    cp docker-compose.yml docker-compose.yml.old || die "Can't write to $dir."
    warn "docker-compose.yml was replaced. The one you had is now docker-compose.yml.old;
      put your own changes in docker-compose.override.yml, which is kept."
  fi
  mv -f .docker-compose.yml.new docker-compose.yml
}

# The first .env.
write_env() {
  password=$(random_password)
  (umask 077; cat > .env.new) <<EOF || die "Can't write to $dir."
# Mesic settings, read by docker compose. See https://mesic.lonedetective.moe/docs/configuration/
MESIC_TAG=${opt_tag:-stable}
HOST_PORT=${opt_port:-8080}
MUSIC_HOST_DIR=$(env_quote "$opt_music")
PUBLIC_URL=$(env_quote "$opt_url")
# Only read on the first start, to create the admin account. Change the password in the admin
# panel afterwards; you can then delete this line.
ADMIN_USER=$(env_quote "${opt_user:-admin}")
ADMIN_PASSWORD=$password
EOF
  mv -f .env.new .env
}

# On a rerun: changes the options that were set, and nothing else.
update_env() {
  if [ -n "$opt_tag" ]; then set_env MESIC_TAG "$opt_tag"; fi
  if [ -n "$opt_port" ]; then set_env HOST_PORT "$opt_port"; fi
  if [ -n "$opt_music" ]; then set_env MUSIC_HOST_DIR "$opt_music"; fi
  if [ -n "$opt_url_set" ]; then set_env PUBLIC_URL "$opt_url"; fi
  if [ -n "$opt_user" ]; then
    if [ $had_data -eq 0 ]; then
      set_env ADMIN_USER "$opt_user"
    elif [ "$opt_user" != "$(env_value ADMIN_USER admin)" ]; then
      warn "MESIC_ADMIN_USER only works on the first install. Manage accounts in the admin panel."
    fi
  fi
}

# set_env NAME VALUE: changes NAME in .env, or adds it. Other lines stay as they are.
set_env() {
  old=$(env_value "$1" '')
  [ "$old" != "$2" ] || return 0
  # cp -p first, so the new file has the old one's owner and permissions.
  cp -p .env .env.new &&
    ENV_LINE="$1=$(env_quote "$2")" awk -v name="$1" '
      { key = $0; sub(/^[ \t]*(export[ \t]+)?/, "", key); sub(/[ \t]*=.*/, "", key) }
      key == name && $0 ~ /=/ && $0 !~ /^[ \t]*#/ { if (!done) print ENVIRON["ENV_LINE"]; done = 1; next }
      { print }
      END { if (!done) print ENVIRON["ENV_LINE"] }
    ' .env > .env.new && mv -f .env.new .env || die "Can't change $dir/.env."
  say "  $1: ${old:-(not set)} -> ${2:-(empty)}"
}

# env_quote VALUE: VALUE as written in .env. Compose expands $ and cuts at " #" unless quoted.
env_quote() {
  case $1 in
    *'
'*) die "Options can't contain line breaks." ;;
    *[!A-Za-z0-9_./:@%+,=-]*) ;;
    *) printf '%s' "$1"; return ;;
  esac
  case $1 in
    *\\*) die "Options can't contain a backslash: $1" ;;
    *\'*)
      case $1 in *[\"\$\`]*) die "Options can't mix ' with \", \$ or \`: $1" ;; esac
      printf '"%s"' "$1"
      ;;
    *) printf "'%s'" "$1" ;;
  esac
}

random_password() {
  if have openssl; then
    openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | cut -c1-20
  else
    LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 20
  fi
}

# env_value NAME DEFAULT: NAME's value in ./.env as Compose reads it (quotes, comments), else DEFAULT.
env_value() {
  v=$(awk -v name="$1" -v sq="'" '
    { sub(/\r$/, ""); key = $0; sub(/^[ \t]*(export[ \t]+)?/, "", key) }
    key !~ /^[A-Za-z_][A-Za-z0-9_]*[ \t]*=/ { next }
    {
      val = key; sub(/[ \t]*=.*/, "", key); if (key != name) next
      sub(/^[^=]*=[ \t]*/, "", val)
      q = substr(val, 1, 1)
      if (q == "\"" || q == sq) {
        val = substr(val, 2); if (i = index(val, q)) val = substr(val, 1, i - 1)
      } else {
        sub(/(^|[ \t]+)#.*/, "", val); sub(/[ \t]+$/, "", val)
      }
      out = val
    }
    END { print out }
  ' .env)
  printf '%s' "${v:-$2}"
}

# Where to reach the published port from this machine.
local_address() {
  case $bind in '' | 0.0.0.0 | '[::]') printf 127.0.0.1 ;; *) printf '%s' "$bind" ;; esac
}

# Runs a command without the proxy settings, which would send 127.0.0.1 to the proxy.
no_proxy_env() { (unset http_proxy all_proxy ALL_PROXY; "$@"); }

probe() {
  if have curl; then
    no_proxy_env curl -gfsS -o /dev/null --max-time 3 "$1" 2>/dev/null
  elif have wget; then
    no_proxy_env wget -q -O /dev/null -T 3 "$1" 2>/dev/null
  else
    # No HTTP client: ask the container's own health check.
    $COMPOSE exec -T mesic /app/mesic-server healthcheck >/dev/null 2>&1
  fi
}

# Waits up to 2 minutes, less when the container keeps crashing, then shows the log and stops.
wait_until_up() {
  printf 'Waiting for the server'
  i=0
  while [ $i -lt 60 ]; do
    if probe "http://$(local_address):$port/health"; then
      printf '\n'
      return
    fi
    id=$($COMPOSE ps -q mesic 2>/dev/null | head -n 1) || id=''
    restarts=0
    if [ -n "$id" ]; then restarts=$($DOCKER inspect -f '{{.RestartCount}}' "$id" 2>/dev/null) || restarts=0; fi
    case $restarts in [3-9] | [1-9][0-9]*) break ;; esac
    printf '.'
    sleep 2
    i=$((i + 1))
  done
  printf '\n'
  say "The last lines of the log:" >&2
  $COMPOSE logs --tail 20 mesic >&2 || :
  die "Mesic did not answer on port $port. The full log:
       cd $(sh_quote "$dir") && $COMPOSE logs mesic
       Help: https://mesic.lonedetective.moe/docs/troubleshooting/"
}

# This machine's LAN address for the links, else localhost.
host_address() {
  a=''
  # Under WSL that address only works inside Windows' own network; localhost works from Windows.
  if is_wsl; then printf localhost; return; fi
  if have hostname; then a=$(hostname -I 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i ~ /^[0-9.]+$/) {print $i; exit}}') || a=''; fi
  if [ -z "$a" ] && have ipconfig; then a=$(ipconfig getifaddr en0 2>/dev/null) || a=''; fi
  printf '%s' "${a:-localhost}"
}

main "$@"
