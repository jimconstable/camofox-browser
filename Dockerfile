# Trixie (glibc 2.41), not bookworm (2.36): better-sqlite3 ships an arm64 prebuild
# linked against GLIBC_2.38, so on bookworm it loads and then dies at runtime with
# "version `GLIBC_2.38' not found" the first time a tab is opened. amd64 is
# unaffected because that prebuild targets an older glibc.
#
# Pinned to an immutable multi-arch index digest for reproducible builds; the
# digest still resolves per-platform for linux/amd64 and linux/arm64. Refresh
# with: docker buildx imagetools inspect node:22-trixie-slim
FROM node:22-trixie-slim@sha256:7b8a0c89c54499bee567618f96578e1a12a800f062fbdbfd1fb6a443fa6f6284 AS camofox-browser

# Pinned Camoufox version for reproducible builds
# Update these when upgrading Camoufox
ARG CAMOUFOX_VERSION=152.0.4
ARG CAMOUFOX_RELEASE=beta.30
ARG TARGETARCH

# yt-dlp is pinned to a named upstream release (never "latest") and installed by
# plugins/youtube/post-install.sh, which verifies the download against
# YT_DLP_SHA256 before making it executable. These two ARGs are the pin; the
# checksum is the line for YT_DLP_ASSET (default: the arch-independent `yt-dlp`
# zipapp, which runs on the python3-minimal installed below) from that release's
# SHA2-256SUMS asset. See README "Refreshing deterministic build inputs".
ARG YT_DLP_VERSION=2026.08.19
ARG YT_DLP_SHA256=1fa6733c37ea6fb51c99ad8fe785e7b7e5f3246c9b980230329d4fb72ed8d4d6

# Install dependencies for Camoufox (Firefox-based)
RUN apt-get update && apt-get install -y \
    # Firefox dependencies
    libgtk-3-0 \
    libdbus-glib-1-2 \
    libxt6 \
    libasound2 \
    libx11-xcb1 \
    libxcomposite1 \
    libxcursor1 \
    libxdamage1 \
    libxfixes3 \
    libxi6 \
    libxrandr2 \
    libxrender1 \
    libxss1 \
    libxtst6 \
    # Mesa OpenGL/EGL for WebGL support (software rendering via llvmpipe)
    # Without these, Firefox cannot create WebGL contexts -- a major bot detection signal
    # libegl1 -- named libegl1-mesa on bookworm, dropped in trixie
    libegl1 \
    libgl1-mesa-dri \
    libgbm1 \
    # Xvfb virtual display -- runs Camoufox as if on a real desktop (better anti-detection)
    xvfb \
    # Fonts
    fonts-liberation \
    fonts-noto-color-emoji \
    fontconfig \
    # Utils
    ca-certificates \
    curl \
    unzip \
    # yt-dlp runtime dependency
    python3-minimal \
    && rm -rf /var/lib/apt/lists/*

# Pre-bake Camoufox browser binary into image (downloaded at build time).
#
# The browser is baked to a FIXED, non-home cache path. Two independent
# resolvers must agree on that path, so both env vars below are set:
#
#  1. XDG_CACHE_HOME -- used by our own code: lib/config.js camoufoxCacheDir()
#     and postinstall.js resolve `(XDG_CACHE_HOME || $HOME/.cache) + '/camoufox'`,
#     so the build-time download/verify and the external-executable path land on
#     ${XDG_CACHE_HOME}/camoufox.
#
#  2. CAMOUFOX_INSTALL_DIR -- used by the camoufox-js library that actually
#     LAUNCHES the browser at runtime. That library IGNORES XDG_CACHE_HOME; left
#     to itself it resolves os.homedir()+'/.cache/camoufox', which is exactly the
#     bug: under a non-root / arbitrary UID os.homedir() is no longer /root, the
#     baked binary isn't found, and it re-downloads 1.3 GB at runtime and fails.
#     camoufox-js honors CAMOUFOX_INSTALL_DIR as an explicit override (intended
#     for baking into an image layer), so pinning it to the baked path makes the
#     browser discoverable regardless of home directory or UID.
ENV XDG_CACHE_HOME=/opt/camoufox-cache
ENV CAMOUFOX_INSTALL_DIR=/opt/camoufox-cache/camoufox

# Note: unzip returns exit code 1 for warnings (Unicode filenames), so we use || true and verify
# -f so a 404 fails here instead of writing "Not Found" into the .zip: without it the
# build dies three commands later on "unzip: cannot find zipfile directory", which
# points at the archive rather than at the URL that was actually wrong. Note the Linux
# BuildKit supplies TARGETARCH; map its names to Camoufox release asset names.
RUN case "${TARGETARCH}" in \
      amd64) CAMOUFOX_ARCH="x86_64" ;; \
      arm64) CAMOUFOX_ARCH="arm64" ;; \
      *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
    && mkdir -p ${XDG_CACHE_HOME}/camoufox \
    && curl -fL -o /tmp/camoufox.zip "https://github.com/daijro/camoufox/releases/download/v${CAMOUFOX_VERSION}-${CAMOUFOX_RELEASE}/camoufox-${CAMOUFOX_VERSION}-${CAMOUFOX_RELEASE}-lin.${CAMOUFOX_ARCH}.zip" \
    && (unzip -q /tmp/camoufox.zip -d ${XDG_CACHE_HOME}/camoufox || true) \
    && rm /tmp/camoufox.zip \
    && echo "{\"version\":\"${CAMOUFOX_VERSION}\",\"release\":\"${CAMOUFOX_RELEASE}\"}" > ${XDG_CACHE_HOME}/camoufox/version.json \
    && chmod -R a+rX ${XDG_CACHE_HOME} \
    && test -f ${XDG_CACHE_HOME}/camoufox/camoufox-bin && echo "Camoufox installed successfully"

# yt-dlp is installed and verified by the enabled YouTube plugin hook below.

WORKDIR /app

COPY package.json package-lock.json postinstall.js ./
COPY lib/camoufox-download.js ./lib/
COPY scripts/ ./scripts/
# --ignore-scripts: Camoufox is already unpacked into the image above, and
# better-sqlite3 >= 13.0.1 ships prebuildify prebuilds (prebuilds/linux-{x64,arm64}.node)
# with no `install` script -- but it does ship binding.gyp, so npm's implicit
# `node-gyp rebuild` would run and fail on node:*-slim with "not found: make".
# Skipping scripts avoids the compile entirely and is why this image needs no C++
# toolchain. (Upstream v1.14.0 fixes the same failure by installing and purging
# build-essential in this layer; skipping the compile is cheaper and equivalent
# here because the prebuild is what gets loaded either way. The glibc note at the
# FROM line is a separate, still-required constraint on that prebuild.)
RUN npm ci --omit=dev --ignore-scripts

COPY server.js ./
COPY camofox.config.json ./
COPY lib/ ./lib/
# lib/cookies.js is a compatibility re-export from ../mcp/lib/cookies.mjs, so mcp/
# must ship even though the MCP server itself is not run here. Without it the
# persistence plugin dies at load with ERR_MODULE_NOT_FOUND, the server starts
# anyway, /health keeps reporting ok, and no profile is ever written -- i.e. the
# container silently loses the durable-profile feature it exists to provide.
COPY mcp/ ./mcp/
COPY plugins/ ./plugins/
COPY scripts/ ./scripts/

# Install default plugin dependencies (apt packages + post-install hooks).
# The YouTube hook reads YT_DLP_VERSION / YT_DLP_SHA256 from the build args
# above (declared ARGs are visible to RUN as environment variables), so the
# yt-dlp install is pinned and integrity-verified rather than "latest".
RUN sh scripts/install-plugin-deps.sh

# Validate that the MCP-backed cookie module used by core persistence resolves
RUN node -e "import('./lib/cookies.js')"

ENV NODE_ENV=production
ENV CAMOFOX_PORT=9377

EXPOSE 9377

# OCI image metadata. Populated by the publisher via --build-arg; defaults keep
# the source label meaningful for local builds.
ARG IMAGE_SOURCE=https://github.com/jimconstable/camofox-browser
ARG IMAGE_REVISION=
ARG IMAGE_VERSION=
LABEL org.opencontainers.image.source=$IMAGE_SOURCE \
      org.opencontainers.image.revision=$IMAGE_REVISION \
      org.opencontainers.image.version=$IMAGE_VERSION

# ---- Non-root / arbitrary-UID runtime (OpenShift-compatible) ----
# By default the image runs as uid 1000 ("camofox") whose PRIMARY group is 0
# (root group). Every path the app reads or writes is group-0 owned and
# group-writable, so an ARBITRARY runtime UID also works as long as it runs with
# GID 0 -- which is exactly OpenShift's contract (unknown high UID, always GID 0).
#
# HOME is pinned to a real, group-0-writable directory. os.homedir() returns
# $HOME when set, so even an arbitrary UID with no /etc/passwd entry (which would
# otherwise make os.homedir() return '/') resolves to /home/camofox, and the
# writable runtime dirs (lib/config.js: $HOME/.camofox/{cookies,uploads,profiles,
# traces}) land somewhere writable. XDG_CACHE_HOME (set above) keeps the baked,
# read-only browser binary discoverable no matter the home dir.
ENV HOME=/home/camofox
# The node base image ships a "node" user at uid 1000; remove it so we can claim
# uid 1000 for the camofox runtime user (primary group 0).
RUN userdel -r node 2>/dev/null || true \
    && useradd -u 1000 -g 0 -m -d /home/camofox -s /usr/sbin/nologin camofox \
    && mkdir -p /home/camofox/.camofox/cookies \
               /home/camofox/.camofox/uploads \
               /home/camofox/.camofox/profiles \
               /home/camofox/.camofox/traces \
    && chgrp -R 0 /home/camofox /app \
    && chmod -R g=u /home/camofox /app

USER 1000

# exec: node must be PID 1 to receive docker stop's SIGTERM. Under a plain
# `sh -c` the shell swallows it, gracefulShutdown() (and the persistence
# plugin's shutdown checkpoint) never runs, and the container is SIGKILLed.
CMD ["sh", "-c", "exec node --max-old-space-size=${MAX_OLD_SPACE_SIZE:-128} server.js"]

# Optional: rebuild plugin deps after adding third-party plugins
# Usage: docker build --target with-plugins -t camofox-browser .
FROM camofox-browser AS with-plugins
# install-plugin-deps.sh installs apt packages and runs post-install hooks, which
# need root. The base stage ends as USER 1000, so switch back to root for the
# install, re-apply group-0 ownership/perms to any newly copied plugin files, then
# drop back to the non-root default so the final image still runs unprivileged.
USER root
COPY plugins/ ./plugins/
COPY camofox.config.json ./
COPY scripts/install-plugin-deps.sh /tmp/install-plugin-deps.sh
RUN /tmp/install-plugin-deps.sh && rm /tmp/install-plugin-deps.sh \
    && chgrp -R 0 /app && chmod -R g=u /app
USER 1000
