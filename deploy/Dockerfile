# syntax=docker/dockerfile:1
# Mesic server image. Build context: repository root.
#   docker build -f deploy/Dockerfile -t mesic .
#
# RUNTIME_TAG: "debug-nonroot" (default) adds a ~2 MB busybox shell so Coolify
# scheduled tasks (run via `sh -c`) work for backups; "nonroot" has no shell.
ARG RUNTIME_TAG=debug-nonroot
ARG FFMPEG_VERSION=7.0.2
ARG CHEF_IMAGE=lukemathwalker/cargo-chef:0.1.78-rust-1-bookworm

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
RUN cargo build --release --locked -p mesic-server \
 && install -D -m 0755 target/release/mesic-server /out/mesic-server

# ---------------------------------------------------------------------------
# Pinned static ffmpeg (johnvansickle.com, GPLv3), checksum verified
# ---------------------------------------------------------------------------
# Runs on the build platform (no emulation); the chef image already has curl/xz.
FROM --platform=$BUILDPLATFORM ${CHEF_IMAGE} AS ffmpeg
ARG TARGETARCH
ARG FFMPEG_VERSION
ARG FFMPEG_SHA256_amd64=abda8d77ce8309141f83ab8edf0596834087c52467f6badf376a6a2a4c87cf67
ARG FFMPEG_SHA256_arm64=f4149bb2b0784e30e99bdda85471c9b5930d3402014e934a5098b41d0f7201b1
WORKDIR /tmp/ffmpeg
RUN set -eu; \
    case "$TARGETARCH" in \
      amd64) sum="$FFMPEG_SHA256_amd64" ;; \
      arm64) sum="$FFMPEG_SHA256_arm64" ;; \
      *) echo "unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    f="ffmpeg-${FFMPEG_VERSION}-${TARGETARCH}-static.tar.xz"; \
    # Current release lives in releases/, superseded ones move to old-releases/.
    curl -fsSL --retry 3 -o "$f" "https://johnvansickle.com/ffmpeg/releases/$f" \
      || curl -fsSL --retry 3 -o "$f" "https://johnvansickle.com/ffmpeg/old-releases/$f"; \
    echo "$sum  $f" | sha256sum -c -; \
    tar -xJf "$f" --strip-components=1 --wildcards '*/ffmpeg'; \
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
    RUST_LOG=info

USER 65532:65532
WORKDIR /data
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
  CMD ["/app/mesic-server", "healthcheck"]
ENTRYPOINT ["/app/mesic-server"]
