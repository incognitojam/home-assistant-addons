ARG BUILD_FROM
FROM ${BUILD_FROM}

# Build arguments for Home Assistant CLI
ARG BUILD_ARCH
ARG TARGETARCH
ARG TARGETVARIANT
ARG CLI_VERSION=5.2.0

# Map Docker's TARGETARCH to Home Assistant's architecture naming
# Claude Code native builds currently support linux/amd64 and linux/arm64 only.
RUN if [ -z "$BUILD_ARCH" ]; then \
        case "$TARGETARCH" in \
            amd64) export HA_ARCH=amd64 ;; \
            arm64) export HA_ARCH=aarch64 ;; \
            *) echo "Unsupported architecture: ${TARGETARCH}${TARGETVARIANT:+/$TARGETVARIANT}" && exit 1 ;; \
        esac; \
        echo "$HA_ARCH" > /tmp/ha_arch; \
    else \
        case "$BUILD_ARCH" in \
            amd64|aarch64) echo "$BUILD_ARCH" > /tmp/ha_arch ;; \
            *) echo "Unsupported architecture: $BUILD_ARCH" && exit 1 ;; \
        esac; \
    fi

# Install packages in a single layer to minimize image size
# hadolint ignore=DL3018
RUN apk add --no-cache \
    nodejs \
    npm \
    bash \
    curl \
    git \
    jq \
    libgcc \
    libstdc++ \
    nano \
    python3 \
    ripgrep \
    socat \
    sqlite \
    tmux \
    ttyd

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Install Claude Code using native installer
# Alpine/musl requires USE_BUILTIN_RIPGREP=0 with system ripgrep installed
ENV USE_BUILTIN_RIPGREP=0
ENV PATH="/root/.local/bin:${PATH}"
RUN curl -fsSL https://claude.ai/install.sh | bash \
    && /root/.local/bin/claude --version

# Install Home Assistant CLI
RUN HA_ARCH=$(cat /tmp/ha_arch) && \
    echo "Downloading ha CLI for architecture: $HA_ARCH" && \
    curl -Lso /usr/bin/ha \
        "https://github.com/home-assistant/cli/releases/download/${CLI_VERSION}/ha_${HA_ARCH}" \
    && chmod a+x /usr/bin/ha \
    && rm /tmp/ha_arch

# Set working directory to the runtime Home Assistant configuration mount
WORKDIR /config

# Copy startup script, helper scripts, tmux config, and Home Assistant context for Claude
COPY run.sh /run.sh
COPY scripts/ /opt/scripts/
COPY tmux.conf /opt/tmux.conf
COPY home-assistant-context.md /opt/home-assistant-context.md
RUN chmod +x /run.sh \
    && chmod +x /opt/scripts/*.sh \
    && chmod 644 /opt/tmux.conf /opt/home-assistant-context.md \
    && /opt/scripts/create-ttyd-index.sh

# Use exec form for better signal handling
CMD ["/run.sh"]
