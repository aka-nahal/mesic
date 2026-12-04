#!/usr/bin/env bash
# Generate a tagged test music library with ffmpeg.
#
#   scripts/gen-test-library.sh [OUT_DIR] [N]
#
#   OUT_DIR  target directory (default: ./test-library)
#   N        number of tracks (default: 120)
#   JOBS     env, parallel ffmpeg jobs (default: nproc)
#
# Layout: OUT_DIR/<Artist>/<Year> - <Album>/<NN> - <Title>.<ext>
# Formats rotate per album: mp3, flac, m4a (AAC), ogg (Vorbis), opus.
# mp3/flac/m4a get an embedded cover; ogg/opus albums get a folder cover.jpg.
# Every 7th track (except m4a) carries ReplayGain tags; the first track of the first album
# gets a synced .lrc sidecar.
set -euo pipefail

ARTISTS=(
  "Amber Coast" "Brass Lantern" "Cold Harbor" "Delta Nine" "Ember Field" "Fjordlight"
  "Glass Tiger Club" "Hollow Pines" "Iron Meadow" "Juniper Static" "Kite Season" "Low Orbit"
)
ALBUM_WORDS=(
  "Northern" "Paper" "Silver" "Quiet" "Electric" "Velvet" "Distant" "Golden" "Broken" "Midnight"
  "Signals" "Rivers" "Engines" "Gardens" "Satellites" "Echoes" "Harbors" "Lanterns" "Mirrors" "Tides"
)
TITLE_WORDS=(
  "Morning" "Static" "Runaway" "Blue" "Falling" "Neon" "Slow" "Hidden" "Wild" "Paper"
  "Heart" "Light" "Road" "Dream" "Signal" "Window" "Shadow" "Summer" "Ghost" "Fire"
)
GENRES=("Rock" "Electronic" "Jazz" "Ambient" "Pop" "Folk" "Hip-Hop" "Classical" "Indie" "Metal")
FORMATS=(mp3 flac m4a ogg opus)
NUM_ALBUMS_MAX=25

die() { echo "error: $*" >&2; exit 1; }

# Deterministic metadata for album index $1 -> globals.
album_meta() {
  local a=$1
  ALBUM_ARTIST=${ARTISTS[$((a % ${#ARTISTS[@]}))]}
  ALBUM_TITLE="${ALBUM_WORDS[$((a % 10))]} ${ALBUM_WORDS[$((10 + (a * 3 + a / 10) % 10))]}"
  ALBUM_YEAR=$((1978 + (a * 7) % 46))
  ALBUM_GENRE=${GENRES[$((a % ${#GENRES[@]}))]}
  ALBUM_FMT=${FORMATS[$((a % ${#FORMATS[@]}))]}
  ALBUM_DIR="$OUT/$ALBUM_ARTIST/$ALBUM_YEAR - $ALBUM_TITLE"
}

num_albums() { echo $((N < NUM_ALBUMS_MAX ? N : NUM_ALBUMS_MAX)); }

gen_cover() {
  local a=$1
  album_meta "$a"
  mkdir -p "$ALBUM_DIR"
  local hue=$(((a * 47) % 360)) pattern
  # Alternate two test patterns so covers differ beyond hue.
  if ((a % 2)); then pattern="testsrc2=size=500x500:rate=1"; else pattern="testsrc=size=500x500:rate=1"; fi
  ffmpeg -nostdin -hide_banner -loglevel error -y \
    -f lavfi -i "$pattern" -ss "$((a % 9))" -frames:v 1 \
    -vf "hue=h=${hue}:s=1.4" -q:v 3 "$ALBUM_DIR/cover.jpg"
}

gen_track() {
  local i=$1 A a n total
  A=$(num_albums)
  a=$((i % A))
  n=$((i / A + 1))
  total=$(((N - 1 - a) / A + 1))
  album_meta "$a"

  local title="${TITLE_WORDS[$((i % 20))]} ${TITLE_WORDS[$(((i * 7 + 3) % 20))]}"
  ((i >= 20)) && title="$title $((i / 20 + 1))"
  local dur=$((20 + (i * 13) % 41))
  local f1=$((110 + (i * 37) % 770)) f2=$((220 + (i * 53) % 1100))
  local base
  base=$(printf '%02d - %s' "$n" "$title")
  local out="$ALBUM_DIR/$base.$ALBUM_FMT"
  local cover="$ALBUM_DIR/cover.jpg"

  # Two detuned sines plus a little pink noise, slow tremolo; stereo, 44.1 kHz.
  local src="aevalsrc=exprs='0.25*sin(2*PI*${f1}*t)*(0.7+0.3*sin(2*PI*0.5*t))+0.08*sin(2*PI*${f2}*t)|0.25*sin(2*PI*${f1}*1.003*t)*(0.7+0.3*sin(2*PI*0.4*t))+0.08*sin(2*PI*${f2}*0.997*t)':s=44100:d=${dur}"
  local noise="anoisesrc=color=pink:amplitude=0.03:sample_rate=44100:duration=${dur}"

  local -a meta=(
    -metadata "title=$title" -metadata "artist=$ALBUM_ARTIST" -metadata "album_artist=$ALBUM_ARTIST"
    -metadata "album=$ALBUM_TITLE" -metadata "track=$n/$total" -metadata "genre=$ALBUM_GENRE"
    -metadata "date=$ALBUM_YEAR"
  )
  # ffmpeg cannot write freeform MP4 atoms without dropping the cover, so no RG in m4a.
  if ((i % 7 == 3)) && [[ $ALBUM_FMT != m4a ]]; then
    meta+=(
      -metadata "REPLAYGAIN_TRACK_GAIN=-$((5 + i % 4)).$((i % 10))0 dB" -metadata "REPLAYGAIN_TRACK_PEAK=0.9$((i % 10))1234"
      -metadata "REPLAYGAIN_ALBUM_GAIN=-6.50 dB" -metadata "REPLAYGAIN_ALBUM_PEAK=0.988776"
    )
  fi

  local -a in=(-f lavfi -i "$src" -f lavfi -i "$noise")
  local mix="[0:a][1:a]amix=inputs=2:normalize=0,aformat=channel_layouts=stereo[a]"
  local -a args
  case "$ALBUM_FMT" in
    mp3)
      args=("${in[@]}" -i "$cover" -filter_complex "$mix" -map "[a]" -map 2:v
        -c:a libmp3lame -b:a 192k -c:v copy -id3v2_version 3
        -metadata:s:v "title=Album cover" -metadata:s:v "comment=Cover (front)") ;;
    flac)
      args=("${in[@]}" -i "$cover" -filter_complex "$mix" -map "[a]" -map 2:v
        -c:a flac -c:v copy -disposition:v attached_pic
        -metadata:s:v "comment=Cover (front)") ;;
    m4a)
      args=("${in[@]}" -i "$cover" -filter_complex "$mix" -map "[a]" -map 2:v
        -c:a aac -b:a 192k -c:v copy -disposition:v attached_pic
        -movflags +faststart) ;;
    ogg)
      args=("${in[@]}" -filter_complex "$mix" -map "[a]" -c:a libvorbis -q:a 5) ;;
    opus)
      args=("${in[@]}" -filter_complex "$mix" -map "[a]" -c:a libopus -b:a 128k -ar 48000) ;;
  esac

  ffmpeg -nostdin -hide_banner -loglevel error -y "${args[@]}" "${meta[@]}" "$out"

  if ((i == 0)); then
    {
      echo "[ti:$title]"
      echo "[ar:$ALBUM_ARTIST]"
      echo "[al:$ALBUM_TITLE]"
      local s
      for ((s = 0; s < dur; s += 4)); do
        printf '[%02d:%02d.%02d]Line %d of %s\n' $((s / 60)) $((s % 60)) $(((s * 37) % 100)) $((s / 4 + 1)) "$title"
      done
    } >"$ALBUM_DIR/$base.lrc"
  fi
  echo "$out"
}

# Worker entry points (called through xargs).
if [[ ${1:-} == __cover || ${1:-} == __track ]]; then
  : "${OUT:?}" "${N:?}"
  if [[ $1 == __cover ]]; then gen_cover "$2"; else gen_track "$2"; fi
  exit 0
fi

OUT=${1:-./test-library}
N=${2:-${N:-120}}
JOBS=${JOBS:-$(nproc 2>/dev/null || echo 4)}
[[ $N =~ ^[0-9]+$ && $N -ge 1 ]] || die "N must be a positive integer"
command -v ffmpeg >/dev/null || die "ffmpeg not found on PATH"
encoders=$(ffmpeg -hide_banner -encoders 2>/dev/null)
for enc in libmp3lame libvorbis libopus aac flac mjpeg; do
  grep -qE "^ [A-Z.]{6} $enc " <<<"$encoders" || die "ffmpeg lacks encoder: $enc"
done

mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
export OUT N
self=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")

A=$(num_albums)
echo "Generating $N tracks in $A albums under $OUT (jobs: $JOBS)"
seq 0 $((A - 1)) | xargs -P "$JOBS" -I{} bash "$self" __cover {}
seq 0 $((N - 1)) | xargs -P "$JOBS" -I{} bash "$self" __track {} >/dev/null

# Covers stay as folder art only where the format has no embedded picture.
for ((a = 0; a < A; a++)); do
  album_meta "$a"
  case "$ALBUM_FMT" in ogg | opus) ;; *) rm -f "$ALBUM_DIR/cover.jpg" ;; esac
done

count=$(find "$OUT" -type f \( -name '*.mp3' -o -name '*.flac' -o -name '*.m4a' -o -name '*.ogg' -o -name '*.opus' \) | wc -l)
echo "Done: $count audio files in $OUT"
