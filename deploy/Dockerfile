# syntax=docker/dockerfile:1
# Mesic server image. Build context: repository root.
#   docker build -f deploy/Dockerfile -t mesic .
#
# RUNTIME_TAG: "debug-nonroot" (default) adds a ~2 MB busybox shell so Coolify
# scheduled tasks (run via `sh -c`) work for backups; "nonroot" has no shell.
ARG RUNTIME_TAG=debug-nonroot
ARG FFMPEG_VERSION=7.1.1
ARG CHEF_IMAGE=lukemathwalker/cargo-chef:0.1.78-rust-1-bookworm

# ---------------------------------------------------------------------------
# Web player: the SvelteKit app (app/) built for the browser, embedded in the server binary
# ---------------------------------------------------------------------------
FROM --platform=$BUILDPLATFORM node:22-bookworm-slim AS web
WORKDIR /app
COPY app/package.json app/package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY app/ ./
RUN npm run build

# ---------------------------------------------------------------------------
# Rust build with cargo-chef dependency caching
# ---------------------------------------------------------------------------
FROM ${CHEF_IMAGE} AS chef
WORKDIR /src
ENV CARGO_TERM_COLOR=never \
    SQLX_OFFLINE=true \
    CARGO_PROFILE_RELEASE_OPT_LEVEL=3 \
    CARGO_PROFILE_RELEASE_LTO=thin \
    CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 \
    CARGO_PROFILE_RELEASE_STRIP=true

FROM chef AS planner
COPY . .
RUN cargo chef prepare --recipe-path recipe.json

FROM chef AS builder
COPY --from=planner /src/recipe.json recipe.json
RUN cargo chef cook --release --locked -p mesic-server --recipe-path recipe.json
COPY . .
COPY --from=web /app/build app/build
# Commit shown by GET /api/v1/version (optional; empty = unknown).
ARG GIT_SHA=""
RUN cargo build --release --locked -p mesic-server \
 && install -D -m 0755 target/release/mesic-server /out/mesic-server

# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# Minimal audio-only ffmpeg built from source (~2.5 MB, links only libc/libm,
# which distroless/cc provides). Covers the decoders the scanner accepts and
# the AAC/MP4 encoder the transcoder uses.
FROM ${CHEF_IMAGE} AS ffmpeg
ARG FFMPEG_VERSION
ARG FFMPEG_SHA256=733984395e0dbbe5c046abda2dc49a5544e7e0e1e2366bba849222ae9e3a03b1
WORKDIR /tmp/ffmpeg
RUN apt-get update && apt-get install -y --no-install-recommends nasm && rm -rf /var/lib/apt/lists/*
RUN set -eu; \
    f="ffmpeg-${FFMPEG_VERSION}.tar.xz"; \
    curl -fsSL --retry 3 -o "$f" "https://ffmpeg.org/releases/$f"; \
    echo "$FFMPEG_SHA256  $f" | sha256sum -c -; \
    tar -xJf "$f" --strip-components=1; \
    ./configure --disable-everything --disable-autodetect --disable-doc --disable-debug \
      --disable-ffplay --disable-ffprobe --disable-avdevice --disable-swscale --disable-network \
      --enable-small --enable-swresample \
      --enable-protocol=file,pipe \
      --enable-demuxer=mp3,flac,mov,ogg,wav,aac,aiff,matroska,w64,caf \
      --enable-decoder=mp3,mp3float,flac,aac,aac_fixed,alac,vorbis,opus,pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le,pcm_s16be,pcm_s24be,pcm_u8,pcm_f64le,pcm_s64le,pcm_alaw,pcm_mulaw \
      --enable-parser=mpegaudio,flac,aac,vorbis,opus \
      --enable-encoder=aac,pcm_f32le --enable-muxer=mp4,ipod,f32le \
      --enable-filter=abuffer,abuffersink,aresample,aformat,anull; \
    make -j"$(nproc)"; \
    strip ffmpeg; \
    install -D -m 0755 ffmpeg /out/ffmpeg

# Empty volume mount points owned by the distroless nonroot user.
FROM --platform=$BUILDPLATFORM ${CHEF_IMAGE} AS dirs
RUN mkdir -p /out/data /out/music && chown -R 65532:65532 /out

# ---------------------------------------------------------------------------
# Runtime
# ---------------------------------------------------------------------------
FROM gcr.io/distroless/cc-debian12:${RUNTIME_TAG}
COPY --from=ffmpeg /out/ffmpeg /usr/local/bin/ffmpeg
COPY --from=builder /out/mesic-server /app/mesic-server
COPY --from=dirs --chown=65532:65532 /out/data /data
COPY --from=dirs --chown=65532:65532 /out/music /music

ENV MUSIC_DIR=/music \
    DATA_DIR=/data \
    PORT=8080 \
    FFMPEG_PATH=/usr/local/bin/ffmpeg \
    TRANSCODE_WORKERS=1 \
    PREBUILD_TIERS=normal \
    RUST_LOG=info \
    # Two malloc arenas keep idle RSS ~15 MB instead of ~60 MB after scans.
    MALLOC_ARENA_MAX=2

USER 65532:65532
WORKDIR /data
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
  CMD ["/app/mesic-server", "healthcheck"]
ENTRYPOINT ["/app/mesic-server"]
