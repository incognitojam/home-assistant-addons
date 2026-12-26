FROM ghcr.io/home-assistant/base-debian:trixie-2026.11.1

ARG BUILD_ARCH
ARG TARGETARCH
ARG CLI_VERSION=5.2.0
# The ha CLI release publishes no checksum file; these are the SHA-256
# digests GitHub records for the release's ha_amd64 and ha_aarch64 assets.
ARG CLI_SHA256_AMD64=701be67aee9f1e092254097a40d006b450d1578641a262258b182237987e7479
ARG CLI_SHA256_AARCH64=af8c03ccddb65d223d7b7dab1570197b8a2ff8fc7139c1db054d08a91a4f8073
# T3 Code release from https://github.com/pingdotgg/t3code/releases, with the
# archive checksums published in that release's SHA256SUMS. This is only the
# seed: run.sh copies it into /data on an install that has no T3 Code there
# yet, and from then on the T3 Code app updates the server.
ARG T3_VERSION=0.1.18
ARG T3_SHA256_ARM64=2ca70437fa3e5ab01db0c9f97a8d4a8e9cd5f774815522816536f1ba6ed09bb5
ARG T3_SHA256_X64=f0e117ca1fd9319a6161db432f99db7f51ef26d59e1efdb5dd3001eab97f75b2
# npm from the npm registry, verified against the SHA-512 behind the
# registry's published integrity. npm 11 is the newest line that runs on
# Debian's Node.js 20. Debian's own npm package is older (9.2) and pulls in
# about 350 packages, roughly 100 MB more than this self-contained tarball.
ARG NPM_VERSION=11.21.3
ARG NPM_SHA512=e427fe8c4f9772d6e11ffce338ea970be8adcbb79e73f4e4938425dfcb5feb0fb586da76c183c7984e1cd51d44b370d8db6ec0735e3e48bae5609c2406271b4e

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# T3 Code is glibc-linked (libstdc++, libm, libc). The rest is for the agents:
# git and ripgrep for code work, python3 for Home Assistant scripting, and curl
# and tar for the Claude and Codex installers T3 runs from its Set up button.
# T3 needs a `node` on PATH for Antigravity and its sign-in, and for local
# device support; Debian 13 ships Node.js 20, fixed with the pinned base image.
# npm (with npx, below) is for MCP servers and tools agents install, and
# sqlite3 for inspecting SQLite files such as Home Assistant's database;
# nothing else in the image, T3 Code or the providers supplies them. Left out
# because a provider brings its own: bubblewrap (Codex ships bwrap).
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        git \
        jq \
        less \
        libstdc++6 \
        nano \
        nodejs \
        openssh-client \
        procps \
        python3 \
        ripgrep \
        sqlite3 \
        tar \
        unzip \
    && rm -rf /var/lib/apt/lists/*

RUN curl -fsSLo /tmp/npm.tgz "https://registry.npmjs.org/npm/-/npm-${NPM_VERSION}.tgz" \
    && echo "${NPM_SHA512}  /tmp/npm.tgz" | sha512sum -c - \
    && mkdir -p /usr/lib/node_modules/npm \
    && tar -xzf /tmp/npm.tgz -C /usr/lib/node_modules/npm --strip-components=1 --no-same-owner \
    && rm /tmp/npm.tgz \
    && ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/bin/npm \
    && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/bin/npx \
    && test "$(npm --version)" = "${NPM_VERSION}"

# Supervisor passes BUILD_ARCH; plain docker builds fall back to TARGETARCH.
RUN set -eux; \
    arch="${BUILD_ARCH:-${TARGETARCH:-$(uname -m)}}"; \
    case "${arch}" in \
        amd64|x86_64) ha_arch=amd64; ha_sha="${CLI_SHA256_AMD64}"; t3_arch=x64; t3_sha="${T3_SHA256_X64}" ;; \
        aarch64|arm64) ha_arch=aarch64; ha_sha="${CLI_SHA256_AARCH64}"; t3_arch=arm64; t3_sha="${T3_SHA256_ARM64}" ;; \
        *) echo "Unsupported architecture: ${arch}" >&2; exit 1 ;; \
    esac; \
    archive="t3-${T3_VERSION}-linux-${t3_arch}.tar.gz"; \
    curl -fsSLo "/tmp/${archive}" \
        "https://github.com/pingdotgg/t3code/releases/download/v${T3_VERSION}/${archive}"; \
    echo "${t3_sha}  /tmp/${archive}" | sha256sum -c -; \
    mkdir -p /opt/t3; \
    tar -xzf "/tmp/${archive}" -C /opt/t3 --strip-components=1 --no-same-owner; \
    rm "/tmp/${archive}"; \
    test "$(/opt/t3/t3 --version)" = "t3 v${T3_VERSION}"; \
    curl -fsSLo /usr/bin/ha \
        "https://github.com/home-assistant/cli/releases/download/${CLI_VERSION}/ha_${ha_arch}"; \
    echo "${ha_sha}  /usr/bin/ha" | sha256sum -c -; \
    chmod a+x /usr/bin/ha; \
    ha help >/dev/null

# The version run.sh seeds /data/t3/runtime/versions/ with.
ENV OUTPOST_T3_SEED_VERSION=${T3_VERSION}

COPY t3-wrapper.sh /usr/local/bin/t3
COPY run.sh /run.sh
COPY home-assistant-context.md /opt/home-assistant-context.md
COPY outpost-import.sh /usr/local/bin/outpost-import
COPY import-archive.py /opt/outpost/import-archive.py
COPY claude-retention.sh /opt/outpost/claude-retention.sh
COPY t3-runtime.sh /opt/outpost/t3-runtime.sh
COPY health.py /opt/outpost/health.py
COPY systemd-inhibit.sh /usr/local/bin/systemd-inhibit
RUN chmod a+x /usr/local/bin/t3 /run.sh /usr/local/bin/outpost-import /usr/local/bin/systemd-inhibit \
    && chmod 644 /opt/home-assistant-context.md /opt/outpost/import-archive.py /opt/outpost/claude-retention.sh /opt/outpost/t3-runtime.sh /opt/outpost/health.py

WORKDIR /config

CMD ["/run.sh"]
