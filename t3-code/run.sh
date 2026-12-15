#!/usr/bin/with-contenv bashio
# shellcheck shell=bash

set -e
set -o pipefail

readonly PORT=3773
readonly T3_HOME=/data/t3
readonly PAIRING_TTL=10m

# Set by request_t3_connect: true when this machine is on T3 Connect or has a
# request waiting for approval.
CONNECT_ROUTE=false

# Read an add-on option. An environment override wins (for local Docker runs,
# which have no Supervisor); otherwise ask the Supervisor, then fall back to
# the options file the Supervisor writes at start, then to the default.
get_addon_option() {
    local key="$1"
    local default="$2"
    local override="${3:-}"
    local value

    if [ -n "$override" ]; then
        echo "$override"
        return 0
    fi

    value=$(bashio::config "$key" 2>/dev/null) || true
    if [ -z "$value" ] || [ "$value" = "null" ]; then
        value=$(jq -r --arg key "$key" '.[$key] // empty' /data/options.json 2>/dev/null) || true
    fi
    if [ -z "$value" ] || [ "$value" = "null" ]; then
        value="$default"
    fi
    echo "$value"
}

# Everything T3 Code and the agents keep (T3's database, pairings and T3
# Connect key, the Claude and Codex installs T3 sets up, and their sign-ins)
# lives under /data, which survives restarts and updates.
init_environment() {
    bashio::log.info "Initializing T3 Code environment in /data..."

    if ! mkdir -p \
        /data/home/.local/bin \
        /data/.config \
        /data/.cache \
        /data/.local/state \
        /data/.local/share \
        "$T3_HOME"; then
        bashio::log.error "Failed to create persistent directories in /data"
        exit 1
    fi
    chmod 700 /data/home "$T3_HOME"

    export HOME=/data/home
    export XDG_CONFIG_HOME=/data/.config
    export XDG_CACHE_HOME=/data/.cache
    export XDG_STATE_HOME=/data/.local/state
    export XDG_DATA_HOME=/data/.local/share
    export T3CODE_HOME="$T3_HOME"
    # Claude's and Codex's installers put their commands in ~/.local/bin.
    export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"
    # Claude Code needs this marker to accept full-access (bypass) mode as
    # root. The add-on container is the boundary, as in claude-terminal.
    export IS_SANDBOX=1

    bashio::log.info "T3 Code data: $T3CODE_HOME"
    bashio::log.info "Home: $HOME"
}

# T3 names an environment after the machine, which here is the add-on
# container's generated hostname. Give it a readable name once; a name the
# owner sets later (Settings → Environments → Rename) is kept.
name_environment() {
    local settings="$T3_HOME/userdata/settings.json"

    if [ -n "$(jq -r '.environmentName // empty' "$settings" 2>/dev/null)" ]; then
        return 0
    fi
    if ! t3 environment name "Home Assistant" >/dev/null 2>&1; then
        bashio::log.warning "Could not name this T3 Code environment; it shows the container's hostname"
    fi
}

# Ask a signed-in T3 Code device to add this machine to the owner's T3
# account. The machine never receives the account's sign-in: someone signed in
# to that account approves the request (checking the code) from another device,
# within 7 days, and the running server then links itself.
request_t3_connect() {
    local email status_json linked request_json request_status request_for wanted_for

    email=$(get_addon_option 't3_connect_email' '' "${T3_CONNECT_EMAIL:-}")
    email="${email//[[:space:]]/}"
    if [ -n "$email" ] && ! [[ "$email" =~ ^[^@]+@[^@]+\.[^@]+$ ]]; then
        bashio::log.error "T3 Connect: t3_connect_email is not an email address; T3 Connect stays off until it is fixed"
        email=""
    fi

    status_json=$(timeout 60 t3 connect status --json 2>/dev/null) || status_json='{}'
    linked=$(jq -r '.linked // false' <<< "$status_json" 2>/dev/null) || linked=false
    if [ "$linked" = "true" ]; then
        bashio::log.info "T3 Connect: linked. Devices signed in to your T3 account can reach this add-on"
        CONNECT_ROUTE=true
        return 0
    fi

    request_json=$(timeout 30 t3 connect request status --json 2>/dev/null) || request_json='{}'
    request_status=$(jq -r '.status // empty' <<< "$request_json" 2>/dev/null) || request_status=""
    request_for=$(jq -r '.for // empty' <<< "$request_json" 2>/dev/null) || request_for=""

    # Keep a pending request for the same address; it stays valid for 7 days
    # and the code must not change while the owner is checking it. A request
    # for another address, or with the option cleared, is withdrawn.
    wanted_for=""
    if [ -n "$email" ]; then
        wanted_for="${email:0:1}***@${email#*@}"
    fi
    if [ "$request_status" = "pending" ] || [ "$request_status" = "approved" ]; then
        if [ -n "$wanted_for" ] && [ "$request_for" = "$wanted_for" ]; then
            log_connect_request "$request_json"
            CONNECT_ROUTE=true
            return 0
        fi
        bashio::log.info "T3 Connect: withdrawing the request for ${request_for}, because t3_connect_email changed"
        timeout 30 t3 connect request cancel >/dev/null 2>&1 || true
    fi

    if [ -z "$email" ]; then
        bashio::log.info "T3 Connect: off. Set t3_connect_email to request it"
        return 0
    fi

    if ! request_json=$(timeout 120 t3 connect --for "$email" --json 2>/dev/null) \
        || [ -z "$(jq -r '.code // empty' <<< "$request_json" 2>/dev/null)" ]; then
        bashio::log.warning "T3 Connect: could not create a request for ${wanted_for}; the add-on retries on its next start"
        return 0
    fi
    log_connect_request "$request_json"
    CONNECT_ROUTE=true
}

log_connect_request() {
    local request_json="$1"
    local status code for expires

    status=$(jq -r '.status // "unknown"' <<< "$request_json")
    code=$(jq -r '.code // empty' <<< "$request_json")
    for=$(jq -r '.for // empty' <<< "$request_json")
    expires=$(jq -r '.expiresAt // empty' <<< "$request_json")

    bashio::log.info "T3 Connect: request for ${for} is ${status}, valid until ${expires}"
    bashio::log.info "T3 Connect: on a signed-in device open your account menu, T3 Connect, and approve only if it shows code ${code}"
}

# The address other devices use to reach the server when LAN access is on:
# the host's LAN IPv4 address and the host port mapped to 3773/tcp, both read
# from the Supervisor. LAN_HOST_ADDRESS and LAN_HOST_PORT override them for
# local Docker runs. Prints nothing if either is unknown.
lan_base_url() {
    local address="${LAN_HOST_ADDRESS:-}"
    local host_port="${LAN_HOST_PORT:-}"

    if [ -z "$host_port" ]; then
        host_port=$(bashio::app.port "${PORT}/tcp" 2>/dev/null) || host_port=""
    fi
    if [ -z "$address" ]; then
        address=$(bashio::network.ipv4_address 2>/dev/null | head -n 1) || address=""
        address="${address%%/*}"
    fi
    if [ -z "$address" ] || [ "$address" = "null" ] \
        || [ -z "$host_port" ] || [ "$host_port" = "null" ]; then
        return 0
    fi
    echo "http://${address}:${host_port}"
}

# Mint a short-lived, single-use pairing code once the server is up, for
# `t3 environment link` and for direct LAN pairing. It goes to the add-on log
# only. Restart the add-on for a new one; unused codes expire after PAIRING_TTL.
print_pairing_code() {
    local lan_access="$1"
    local base_url="" output token expires pair_url
    local base_args=()

    if [ "$lan_access" = "true" ]; then
        base_url=$(lan_base_url)
        if [ -n "$base_url" ]; then
            base_args=(--base-url "$base_url")
        fi
    fi

    for _ in $(seq 1 60); do
        if output=$(t3 auth pairing create --ttl "$PAIRING_TTL" --label "Add-on log" "${base_args[@]}" --json 2>/dev/null); then
            token=$(jq -r '.credential // empty' <<< "$output" 2>/dev/null) || token=""
            expires=$(jq -r '.expiresAt // empty' <<< "$output" 2>/dev/null) || expires=""
            pair_url=$(jq -r '.pairUrl // empty' <<< "$output" 2>/dev/null) || pair_url=""
            if [ -n "$token" ]; then
                bashio::log.info "Pairing code (single use, expires ${expires}): ${token}"
                if [ -n "$pair_url" ]; then
                    bashio::log.info "Pairing link for devices on your network (same code, plain HTTP): ${pair_url}"
                elif [ "$lan_access" = "true" ]; then
                    bashio::log.info "For LAN pairing, use the code with http://<Home Assistant IP>:<host port mapped to ${PORT}/tcp> (the add-on could not read them from the Supervisor)"
                fi
                return 0
            fi
        fi
        sleep 2
    done
    bashio::log.warning "Could not create a pairing code; restart the add-on to try again"
}

start_server() {
    local lan_access host_args
    lan_access=$(get_addon_option 'lan_access' 'false' "${LAN_ACCESS:-}")

    # Loopback by default: T3 Connect's tunnel runs inside the container and
    # reaches the server on 127.0.0.1, so nothing needs to listen elsewhere.
    host_args=(--host 127.0.0.1)
    if [ "$lan_access" = "true" ]; then
        bashio::log.warning "LAN access is on: anyone who can reach the mapped port and read a pairing code can control this add-on. Plain HTTP"
        host_args=(--host 0.0.0.0 --lan)
    fi

    # A pairing code is only useful if a device can reach the server.
    if [ "$CONNECT_ROUTE" = "true" ] || [ "$lan_access" = "true" ]; then
        print_pairing_code "$lan_access" &
    else
        bashio::log.warning "No access route is configured, so no device can reach T3 Code and no pairing code is created. Set t3_connect_email (T3 Connect, recommended) or turn on lan_access, then restart"
    fi

    # T3 Code logs its own pairing URL on start. It points at 127.0.0.1 inside
    # the add-on, so it can't be used from another device; drop its token and
    # point at the add-on's own code instead.
    exec > >(sed -u -E 's|^( *pairingUrl: ).*$|\1(only reachable inside the add-on; use the add-on'"'"'s pairing code above)|')

    cd /config
    bashio::log.info "Starting T3 Code $(/opt/t3/t3 --version) on port ${PORT} with project /config"
    # The top-level command (not `serve`) is the one that can register /config
    # as a project when it is missing.
    exec /opt/t3/t3 \
        --mode web \
        --no-browser \
        --base-dir "$T3_HOME" \
        --port "$PORT" \
        "${host_args[@]}" \
        --auto-bootstrap-project-from-cwd \
        /config
}

main() {
    init_environment
    name_environment
    request_t3_connect
    start_server
}

main "$@"
