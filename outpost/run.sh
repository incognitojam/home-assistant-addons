#!/usr/bin/with-contenv bashio
# shellcheck shell=bash

set -e
set -o pipefail

readonly PORT=3773
readonly T3_HOME=/data/t3
readonly PAIRING_TTL=10m
# The add-on's own state (not T3 Code's, which is in $T3_HOME).
readonly OUTPOST_STATE_DIR=/data/outpost
# The image's own command directories; /command holds s6's tools.
readonly SYSTEM_PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/command
export PATH="$SYSTEM_PATH"
# shellcheck source=claude-retention.sh
. /opt/outpost/claude-retention.sh
# shellcheck source=t3-runtime.sh
. /opt/outpost/t3-runtime.sh

# Set by request_t3_connect: true when this machine is on T3 Connect or has a
# request waiting for approval.
CONNECT_ROUTE=false
# Set when t3_connect_email is set but its request could not be made.
CONNECT_REQUEST_FAILED=false

# Read an add-on option. An environment override wins (for local Docker runs,
# which have no Supervisor). Otherwise read the options file the Supervisor
# writes, resolved, before every start; ask the Supervisor only if that file
# is missing. Reading the file first also keeps the Claude token out of
# bashio's option cache in /tmp.
get_addon_option() {
    local key="$1"
    local default="$2"
    local override="${3:-}"
    local value=""

    if [ -n "$override" ]; then
        printf '%s\n' "$override"
        return 0
    fi

    if [ -f /data/options.json ]; then
        # A missing key or JSON null reads as empty; the string "null" stays.
        value=$(jq -r --arg key "$key" '.[$key] // empty | tostring' /data/options.json 2>/dev/null) || value=""
    else
        value=$(bashio::config "$key" 2>/dev/null) || value=""
        # bashio prints "null" for an option that isn't set.
        [ "$value" = "null" ] && value=""
    fi
    if [ -z "$value" ]; then
        value="$default"
    fi
    printf '%s\n' "$value"
}

# Earlier trial builds kept the add-on's state as /data/t3-code-* files. Move
# each into /data/outpost under its new name, once: only when the old file
# exists and the new one doesn't, so it is safe to run on every start and
# with any subset of files present.
#
# runtime-mode-set is no longer used: it marked trial installs where the
# add-on once set T3 Code's default access mode to Auto. The add-on doesn't
# read or write that setting any more, so the marker is an inert leftover; it
# is still moved here so nothing is stranded loose in /data.
migrate_state() {
    local pair old new moved=0
    for pair in \
        "t3-code-names.json:names.json" \
        "t3-code-connect.json:connect.json" \
        "t3-code-options-seen.json:options-seen.json" \
        "t3-code-runtime-mode-set:runtime-mode-set"; do
        old="/data/${pair%%:*}"
        new="${OUTPOST_STATE_DIR}/${pair##*:}"
        if [ -e "$old" ] && [ ! -e "$new" ]; then
            if mv "$old" "$new"; then
                moved=$((moved + 1))
            else
                bashio::log.warning "Could not move ${old} to ${new}"
            fi
        fi
    done
    if [ "$moved" -gt 0 ]; then
        bashio::log.info "Moved ${moved} state file(s) from an earlier build into ${OUTPOST_STATE_DIR}"
    fi
}

# Everything T3 Code and the agents keep (T3's database, pairings and T3
# Connect key, the Claude and Codex installs T3 sets up, and their sign-ins)
# lives under /data, which survives restarts and updates.
init_environment() {
    bashio::log.info "Initializing Outpost in /data..."

    if ! mkdir -p \
        "$OUTPOST_STATE_DIR" \
        /data/home/.local/bin \
        /data/.config \
        /data/.cache \
        /data/.local/state \
        /data/.local/share \
        /data/npm/bin \
        "$T3_HOME"; then
        bashio::log.error "Failed to create persistent directories in /data"
        exit 1
    fi
    chmod 700 /data/home "$T3_HOME" "$OUTPOST_STATE_DIR"
    migrate_state

    export HOME=/data/home
    export XDG_CONFIG_HOME=/data/.config
    export XDG_CACHE_HOME=/data/.cache
    export XDG_STATE_HOME=/data/.local/state
    export XDG_DATA_HOME=/data/.local/share
    export T3CODE_HOME="$T3_HOME"
    # Global npm installs (MCP servers, tools agents add) persist in /data, as
    # in the Codex terminal add-on.
    export NPM_CONFIG_PREFIX=/data/npm
    # System directories come first, for this script and for the server and
    # agents it starts, so nothing installed into /data (by npm, an agent or
    # a provider) can shadow t3, ha, git, jq, node, npm, curl or anything else
    # the image provides. The user-writable directories come last: Claude's
    # and Codex's installers put their commands in ~/.local/bin, and global
    # npm installs go to /data/npm/bin. The image ships no claude or codex,
    # so those are found there, including versions their updaters install.
    export PATH="${SYSTEM_PATH}:$HOME/.local/bin:/data/npm/bin"
    # Claude Code needs this marker to accept full-access (bypass) mode as
    # root. The add-on container is the boundary, as in claude-terminal.
    export IS_SANDBOX=1

    bashio::log.info "T3 Code data: $T3CODE_HOME"
    bashio::log.info "Home: $HOME"
}

# Names the add-on gives the T3 Code environment and the /config project. The
# state file records what it set last time (and the project's id), so a later
# change of the Home Assistant name follows through only while the current
# name is still exactly that; any other name is the owner's.
readonly NAMES_STATE="${OUTPOST_STATE_DIR}/names.json"
# Only on an install without that state file (trial builds before it
# existed), these names count as the add-on's: "Home Assistant" and
# "<name> (Home Assistant)" for the environment, "config", "Home Assistant",
# "Home Assistant config" and "<name> (Home Assistant config)" for the
# project.
is_addon_environment_name() {
    [ "$1" = "Home Assistant" ] || [[ "$1" == *" (Home Assistant)" ]]
}
is_addon_project_title() {
    [ "$1" = "config" ] || [ "$1" = "Home Assistant config" ] \
        || [ "$1" = "Home Assistant" ] || [[ "$1" == *" (Home Assistant config)" ]]
}
# Lucide's plain house outline, as T3 Code's icon picker stores it.
readonly PROJECT_ICON='{"kind":"lucide","name":"house","color":"gray"}'

# The name for the environment and the /config project, from the
# environment_name option. An empty, whitespace-only or unusable value falls
# back to "Home Assistant" with a log line saying why. The add-on reads
# nothing else for names: not the Home Assistant instance name (often a street
# address) or the host name, since the environment name is shown in the T3
# account and on every linked device.
readonly DEFAULT_ENVIRONMENT_NAME="Home Assistant"
readonly MAX_NAME_LENGTH=64
configured_name() {
    local name
    name=$(get_addon_option 'environment_name' "$DEFAULT_ENVIRONMENT_NAME" "${ENVIRONMENT_NAME:-}")
    # Trim surrounding whitespace; keep inner spaces.
    name="${name#"${name%%[![:space:]]*}"}"
    name="${name%"${name##*[![:space:]]}"}"
    if [ -z "$name" ]; then
        name="$DEFAULT_ENVIRONMENT_NAME"
    elif [[ "$name" =~ [[:cntrl:]] ]]; then
        bashio::log.error "Naming: environment_name contains control characters; using \"${DEFAULT_ENVIRONMENT_NAME}\""
        name="$DEFAULT_ENVIRONMENT_NAME"
    elif [ "${#name}" -gt "$MAX_NAME_LENGTH" ]; then
        bashio::log.error "Naming: environment_name is longer than ${MAX_NAME_LENGTH} characters; using \"${DEFAULT_ENVIRONMENT_NAME}\""
        name="$DEFAULT_ENVIRONMENT_NAME"
    fi
    printf '%s\n' "$name"
}

# Talk to the running server's HTTP API with a short-lived session that is
# revoked straight after. $1 is the scope, $2 the method, $3 the path and $4
# an optional JSON body.
server_api() {
    local scope="$1" method="$2" path="$3" body="${4:-}"
    local session token session_id output status=0
    session=$(t3 auth session issue --scope "$scope" --ttl 2m --label "Outpost naming" --json 2>/dev/null) || return 1
    token=$(jq -r '.token // empty' <<< "$session")
    session_id=$(jq -r '.sessionId // empty' <<< "$session")
    # The header goes to curl on stdin, so the bearer never appears on a
    # command line.
    local body_args=()
    if [ -n "$body" ]; then
        body_args=(-H "Content-Type: application/json" --data "$body")
    fi
    output=$(curl -fsS -m 10 -X "$method" -H @- "${body_args[@]}" \
        "http://127.0.0.1:${PORT}${path}" 2>/dev/null <<< "Authorization: Bearer ${token}") || status=1
    if [ -n "$session_id" ]; then
        t3 auth session revoke "$session_id" >/dev/null 2>&1 || true
    fi
    [ "$status" -eq 0 ] || return 1
    printf '%s\n' "$output"
}

# The /config project as JSON (id, title, projectIcon).
read_project() {
    server_api orchestration:read GET /api/projects \
        | jq -ec '[.projects[] | select(.workspaceRoot == "/config" and .deletedAt == null)][0] // empty
            | {id, title, projectIcon}'
}

# Register /config as a project when it has none (a new install, or the
# owner removed it), titled "config" like any folder T3 Code adds. The server
# T3 Code's launcher starts doesn't do this itself. Fails, for a retry, when
# the server's API doesn't answer.
ensure_config_project() {
    local projects
    projects=$(server_api orchestration:read GET /api/projects) || return 1
    if jq -e '[.projects[] | select(.workspaceRoot == "/config" and .deletedAt == null)] | length > 0' \
        <<< "$projects" >/dev/null 2>&1; then
        return 0
    fi
    if t3 project add -- /config >/dev/null 2>&1; then
        bashio::log.info "Added /config as a T3 Code project"
    else
        bashio::log.warning "Could not add /config as a T3 Code project; trying again at the next start"
    fi
}

# Name the environment and the /config project from the environment_name
# option. The option is the owner's explicit choice, so changing it renames
# both. A rename done in T3 Code is kept for as long as the option keeps the
# value the add-on last applied. Runs in the background once the server is up.
apply_names() {
    local env_name project_title settings current state_env state_project
    local project="" current_icon payload state_icon title_ours=false
    local state_project_id initialized project_id="" state_option option_changed=false
    # Cleared when a rename fails or the project can't be read. The option is
    # then not recorded as applied, so the next start tries again.
    local names_applied=true
    settings="$T3_HOME/userdata/settings.json"

    env_name=$(configured_name)
    project_title="$env_name"
    bashio::log.info "Naming: using \"${env_name}\" from environment_name"

    state_env=$(jq -r '.environment // empty' "$NAMES_STATE" 2>/dev/null) || state_env=""
    state_project=$(jq -r '.project // empty' "$NAMES_STATE" 2>/dev/null) || state_project=""
    state_icon=$(jq -r '.icon // false' "$NAMES_STATE" 2>/dev/null) || state_icon=false
    [ "$state_icon" = "true" ] || state_icon=false
    state_project_id=$(jq -r '.projectId // empty' "$NAMES_STATE" 2>/dev/null) || state_project_id=""
    # The option value last applied. Absent on installs from before the
    # option existed, whose names were derived by the add-on and so are
    # renamed by the ownership rules below, not by this.
    state_option=$(jq -r '.option // empty' "$NAMES_STATE" 2>/dev/null) || state_option=""
    if [ -n "$state_option" ] && [ "$state_option" != "$env_name" ]; then
        option_changed=true
        bashio::log.info "Naming: environment_name changed, so the environment and project are renamed"
    fi
    initialized=false
    [ -f "$NAMES_STATE" ] && initialized=true

    current=$(jq -r '.environmentName // empty' "$settings" 2>/dev/null) || current=""
    if [ "$option_changed" = "true" ] || [ -z "$current" ] \
        || { [ -n "$state_env" ] && [ "$current" = "$state_env" ]; } \
        || { [ "$initialized" = "false" ] && is_addon_environment_name "$current"; }; then
        # `--` lets a name that starts with "-" through as a name.
        if [ "$current" = "$env_name" ] || t3 environment name -- "$env_name" >/dev/null 2>&1; then
            state_env="$env_name"
            [ "$current" = "$env_name" ] || bashio::log.info "Naming: environment is now \"${env_name}\""
        else
            bashio::log.warning "Naming: could not rename the environment; trying again at the next start"
            names_applied=false
        fi
    else
        bashio::log.info "Naming: keeping the environment name set in T3 Code; change environment_name to rename it from here"
    fi

    # Issue the read session only once the server's API answers: a session
    # revoked while the server is still starting stays active until it
    # expires. Unauthenticated, the API says 503 while the server starts
    # (for a few seconds after it listens) and 401 once it is ready.
    local api_status
    for _ in $(seq 1 90); do
        api_status=$(curl -s -o /dev/null -m 2 -w '%{http_code}' "http://127.0.0.1:${PORT}/api/projects") || true
        [ "$api_status" != "000" ] && [ "$api_status" != "503" ] && break
        sleep 1
    done
    local ensured=false
    for _ in $(seq 1 30); do
        if [ "$ensured" = "false" ] && ensure_config_project; then
            ensured=true
        fi
        if [ "$ensured" = "true" ] && project=$(read_project); then
            break
        fi
        project=""
        sleep 2
    done
    if [ "$ensured" = "false" ]; then
        bashio::log.warning "Could not check that /config is a T3 Code project, because the server's API did not answer; trying again at the next start"
    fi
    current=$(jq -r '.title // empty' <<< "$project" 2>/dev/null) || current=""
    project_id=$(jq -r '.id // empty' <<< "$project" 2>/dev/null) || project_id=""
    # A project with another id was created anew (T3 Code registers /config
    # again, titled "config", after the owner removes it), so its title and
    # icon are T3's defaults again.
    if [ -n "$project_id" ] && [ -n "$state_project_id" ] && [ "$project_id" != "$state_project_id" ]; then
        state_project=""
        state_icon=false
        if [ "$current" = "config" ]; then
            state_project="config"
        fi
    fi
    if [ -z "$current" ]; then
        bashio::log.warning "Naming: could not read the /config project; trying again at the next start"
        names_applied=false
    elif [ "$option_changed" = "true" ] \
        || { [ -n "$state_project" ] && [ "$current" = "$state_project" ]; } \
        || { [ "$initialized" = "false" ] && is_addon_project_title "$current"; }; then
        title_ours=true
        if [ "$current" = "$project_title" ] || t3 project rename -- /config "$project_title" >/dev/null 2>&1; then
            state_project="$project_title"
            [ "$current" = "$project_title" ] || bashio::log.info "Naming: /config project is now \"${project_title}\""
        else
            bashio::log.warning "Naming: could not rename the /config project; trying again at the next start"
            names_applied=false
        fi
    else
        bashio::log.info "Naming: keeping the /config project title set in T3 Code; change environment_name to rename it from here"
    fi

    # Give the project a house icon, once, while its title is still the
    # add-on's. A project without an icon that the add-on already gave one was
    # cleared by the owner, so it stays clear.
    if [ "$title_ours" = "true" ]; then
        current_icon=$(jq -c '.projectIcon // empty' <<< "$project")
        if [ -z "$current_icon" ] && [ "$state_icon" != "true" ]; then
            payload=$(jq -nc --arg projectId "$(jq -r '.id' <<< "$project")" \
                --arg commandId "$(cat /proc/sys/kernel/random/uuid)" --argjson icon "$PROJECT_ICON" \
                '{type: "project.update", commandId: $commandId, projectId: $projectId, projectIcon: $icon}')
            if server_api orchestration:operate POST /api/projects/mutate "$payload" >/dev/null; then
                state_icon=true
                bashio::log.info "Naming: /config project icon set to a house"
            else
                bashio::log.warning "Naming: could not set the /config project icon"
            fi
        elif [ -n "$current_icon" ]; then
            # An icon is present: the add-on's own or the owner's; either way
            # never set it again.
            state_icon=true
        fi
    fi

    # Record the option as applied only when every rename it called for
    # worked; otherwise keep the value applied before (possibly none).
    local applied_option="$state_option"
    if [ "$names_applied" = "true" ]; then
        applied_option="$env_name"
    fi
    if ! jq -n --arg environment "$state_env" --arg project "$state_project" --argjson icon "$state_icon" \
        --arg projectId "${project_id:-$state_project_id}" --arg option "$applied_option" \
        '{environment: $environment, project: $project, icon: $icon, projectId: $projectId}
            + (if $option == "" then {} else {option: $option} end)' > "${NAMES_STATE}.tmp" \
        || ! mv "${NAMES_STATE}.tmp" "$NAMES_STATE"; then
        rm -f "${NAMES_STATE}.tmp"
    fi
}


# Give Claude Code and Codex the add-on's Home Assistant guidance, in their
# global instruction locations under /data, never in /config, so a
# /config/CLAUDE.md or /config/AGENTS.md stays the user's. Claude's copy is a
# rules file the add-on owns and replaces on every start. Codex's AGENTS.md is
# replaced only while it is still a copy the add-on wrote (tracked by a
# checksum), so edits there are kept.
install_agent_context() {
    local source_file=/opt/home-assistant-context.md
    local claude_rules="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/rules"
    local codex_home="${CODEX_HOME:-$HOME/.codex}"
    local codex_file="${codex_home}/AGENTS.md"
    local stamp="${codex_home}/home-assistant-context.sha256"
    local source_hash current_hash previous_hash=""

    if mkdir -p "$claude_rules" && cp "$source_file" "${claude_rules}/home-assistant.md"; then
        chmod 644 "${claude_rules}/home-assistant.md" 2>/dev/null || true
    else
        bashio::log.warning "Could not install Home Assistant guidance for Claude Code"
    fi

    source_hash=$(sha256sum "$source_file" | cut -d ' ' -f1)
    [ -f "$stamp" ] && previous_hash=$(head -n 1 "$stamp" 2>/dev/null)
    if [ -e "$codex_file" ] || [ -L "$codex_file" ]; then
        current_hash=$(sha256sum "$codex_file" 2>/dev/null | cut -d ' ' -f1) || current_hash=""
        if [ -L "$codex_file" ] || [ "$current_hash" = "$source_hash" ] \
            || [ -z "$previous_hash" ] || [ "$current_hash" != "$previous_hash" ]; then
            # Up to date, or someone else's file: leave it.
            [ "$current_hash" = "$source_hash" ] && echo "$source_hash" > "$stamp"
            return 0
        fi
    fi
    if mkdir -p "$codex_home" && cp "$source_file" "${codex_file}.tmp" \
        && mv "${codex_file}.tmp" "$codex_file"; then
        chmod 644 "$codex_file" 2>/dev/null || true
        echo "$source_hash" > "$stamp"
    else
        rm -f "${codex_file}.tmp"
        bashio::log.warning "Could not install Home Assistant guidance for Codex"
    fi
}

# Git for agents, as Home Assistant's version-control add-ons do it: trust
# /config even when its repository is owned by another user (a copied-in or
# differently created repository), and give commits an identity when none is
# set. The global config is ~/.gitconfig under /data/home, so it persists, and
# an identity the owner or an agent sets is never overwritten.
configure_git() {
    # --includes follows [include] files, so a setting kept in an included
    # file counts as set.
    if ! grep -qx /config <<< "$(git config --global --includes --get-all safe.directory 2>/dev/null)"; then
        git config --global --add safe.directory /config \
            || bashio::log.warning "Could not add /config to git's safe.directory"
    fi
    if [ -z "$(git config --global --includes user.name 2>/dev/null)" ]; then
        git config --global user.name "Outpost" \
            || bashio::log.warning "Could not set a default git user.name"
    fi
    if [ -z "$(git config --global --includes user.email 2>/dev/null)" ]; then
        git config --global user.email "outpost@local" \
            || bashio::log.warning "Could not set a default git user.email"
    fi
}

# Remember which options had a value at the last start (not the values), so a
# value that disappears without the owner clearing it is pointed out.
readonly OPTIONS_SEEN="${OUTPOST_STATE_DIR}/options-seen.json"
option_was_set() {
    [ "$(jq -r --arg key "$1" '.[$key] // false' "$OPTIONS_SEEN" 2>/dev/null)" = "true" ]
}
remember_option_set() {
    local tmp
    tmp=$(mktemp "${OPTIONS_SEEN}.XXXXXX") || return 0
    if ! jq --arg key "$1" --argjson set "$2" '.[$key] = $set' "$OPTIONS_SEEN" > "$tmp" 2>/dev/null; then
        jq -n --arg key "$1" --argjson set "$2" '{($key): $set}' > "$tmp"
    fi
    mv "$tmp" "$OPTIONS_SEEN" || rm -f "$tmp"
}

# Claude Code deletes session transcripts older than cleanupPeriodDays (30 by
# default) when it starts, going by the files' modification times, so history
# imported from the terminal add-ons, which keeps its original times, can
# vanish the first time Claude runs. Outpost writes the
# claude_history_retention_days option into Claude's user settings (the file
# Claude itself edits, which every Claude process T3 Code starts reads)
# before anything can start Claude: before the server and the import.
#
# Only the one key is changed, and only when needed; the file is replaced
# atomically (through a symbolic link, the file it points at), and a file that
# isn't one JSON object, or a link to nothing, is left untouched. The
# value last written is recorded in /data/outpost/claude-retention.json, so a
# cleanupPeriodDays the owner set by hand (any other value) is kept, with a
# log line saying so.
readonly RETENTION_STATE="${OUTPOST_STATE_DIR}/claude-retention.json"
readonly DEFAULT_RETENTION_DAYS=999999
configure_claude_retention() {
    local desired settings target status current recorded write=false why_not="" applied=false

    desired=$(get_addon_option 'claude_history_retention_days' "$DEFAULT_RETENTION_DAYS" "${CLAUDE_HISTORY_RETENTION_DAYS:-}")
    if ! [[ "$desired" =~ ^[1-9][0-9]{0,5}$ ]]; then
        bashio::log.error "Claude history: claude_history_retention_days must be a whole number from 1 to 999999; using ${DEFAULT_RETENTION_DAYS}"
        desired="$DEFAULT_RETENTION_DAYS"
    fi

    settings=$(claude_user_settings)
    # A symbolic link to a file is followed: the option is written into the
    # file it points at, and the link stays.
    target="$settings"
    recorded=$(jq -r '.written // empty' "$RETENTION_STATE" 2>/dev/null) || recorded=""
    status=$(claude_settings_retention "$settings")
    case "$status" in
        absent | empty | unset)
            write=true
            ;;
        dangling)
            why_not="${settings} is a symbolic link to $(readlink "$settings"), which doesn't exist, and the add-on doesn't create files through links"
            ;;
        value\ *)
            current="${status#value }"
            if [ "$current" = "$desired" ]; then
                # Already in force; count it as the add-on's from now on.
                [ "$recorded" = "$desired" ] || record_retention "$desired"
            elif [ -n "$recorded" ] && [ "$current" = "$recorded" ]; then
                write=true
            fi
            ;;
    esac
    if [ "$write" = "true" ] && [ -L "$settings" ]; then
        target=$(readlink -f "$settings")
    fi
    if [ "$write" = "true" ]; then
        if write_retention "$target" "$desired"; then
            record_retention "$desired"
        else
            why_not="the add-on could not write to ${target}"
        fi
    fi
    [ "$(claude_settings_retention "$settings")" = "value ${desired}" ] && applied=true

    # One line on what is in force, and why when it isn't the option.
    claude_retention_in_force
    if [ -z "$CLAUDE_RETENTION_DAYS" ] && [ "$CLAUDE_RETENTION_SOURCE" = "$settings" ]; then
        bashio::log.warning "Claude history: ${CLAUDE_RETENTION_REASON}, so Claude Code skips deleting old transcripts until that is fixed. The add-on leaves that file as it is, so claude_history_retention_days (${desired}) is not applied"
    elif [ -z "$CLAUDE_RETENTION_DAYS" ] && [ "$applied" = "true" ]; then
        bashio::log.warning "Claude history: ${CLAUDE_RETENTION_REASON}, so Claude Code skips deleting old transcripts until that file is fixed. claude_history_retention_days (${desired}) is set in ${settings} and applies once it is"
    elif [ -z "$CLAUDE_RETENTION_DAYS" ]; then
        bashio::log.warning "Claude history: ${CLAUDE_RETENTION_REASON}, so Claude Code skips deleting old transcripts until that file is fixed. claude_history_retention_days (${desired}) is not applied either: ${why_not:-${settings} has a cleanupPeriodDays set by hand}"
    elif [ "$CLAUDE_RETENTION_SOURCE" = "$settings" ] && [ "$CLAUDE_RETENTION_DAYS" = "$desired" ]; then
        bashio::log.info "Claude history: transcripts are kept for $(claude_retention_phrase "$CLAUDE_RETENTION_DAYS"), from claude_history_retention_days"
    elif [ "$CLAUDE_RETENTION_SOURCE" = "$settings" ]; then
        bashio::log.warning "Claude history: transcripts are kept for $(claude_retention_phrase "$CLAUDE_RETENTION_DAYS"), from the cleanupPeriodDays set by hand in ${settings}; claude_history_retention_days (${desired}) is not applied. Remove cleanupPeriodDays from that file to use the option"
    elif [ "$CLAUDE_RETENTION_SOURCE" = "default" ]; then
        bashio::log.error "Claude history: Claude Code applies its default retention of ${CLAUDE_RETENTION_DAYS} days and deletes transcripts older than that, because ${why_not:-the add-on could not apply claude_history_retention_days}; claude_history_retention_days (${desired}) is not applied"
    elif [ "$applied" = "true" ]; then
        bashio::log.warning "Claude history: transcripts are kept for $(claude_retention_phrase "$CLAUDE_RETENTION_DAYS"), from cleanupPeriodDays in ${CLAUDE_RETENTION_SOURCE}, which takes precedence over claude_history_retention_days (${desired}, set in ${settings})"
    else
        bashio::log.warning "Claude history: transcripts are kept for $(claude_retention_phrase "$CLAUDE_RETENTION_DAYS"), from cleanupPeriodDays in ${CLAUDE_RETENTION_SOURCE}, which takes precedence over ${settings}; claude_history_retention_days (${desired}) is not applied"
    fi
}

# Set cleanupPeriodDays ($2) in a settings file ($1) that is missing, empty,
# only whitespace or a JSON object, keeping its other keys, their order and
# its permissions. The new file is written beside it and moved over it, so
# Claude never reads a half-written file.
write_retention() {
    local file="$1" days="$2" tmp
    mkdir -p "${file%/*}" || return 1
    tmp=$(mktemp "${file}.XXXXXX") || return 1
    if [ -e "$file" ]; then
        chmod --reference="$file" "$tmp" 2>/dev/null || true
    else
        chmod 644 "$tmp"
    fi
    if ! claude_settings_blank "$file"; then
        jq --argjson days "$days" '.cleanupPeriodDays = $days' "$file" > "$tmp" || { rm -f "$tmp"; return 1; }
    else
        jq -n --argjson days "$days" '{cleanupPeriodDays: $days}' > "$tmp" || { rm -f "$tmp"; return 1; }
    fi
    mv "$tmp" "$file" || { rm -f "$tmp"; return 1; }
}

record_retention() {
    local tmp
    tmp=$(mktemp "${RETENTION_STATE}.XXXXXX") || return 0
    if jq -n --argjson days "$1" '{written: $days}' > "$tmp" && mv "$tmp" "$RETENTION_STATE"; then
        return 0
    fi
    rm -f "$tmp"
}

# A fresh Outpost has no agent: T3 Code installs Claude Code and Codex into
# ~/.local/bin from its provider settings (Anthropic's and OpenAI's
# installers), and until then a thread fails with "process exited with code
# 127". Say so for each agent that can't run. `--version` doesn't start a
# session, so it runs no cleanup and needs no sign-in.
check_agents() {
    local binary name where path
    for binary in claude codex; do
        if [ "$binary" = "claude" ]; then
            name="Claude Code"
            where="Settings → Providers → Claude Code → Set up, which installs it and starts the sign-in (or set the long-lived token option)"
        else
            name="Codex"
            where="Settings → Providers → Codex → Sign in to Codex, which installs it and starts the sign-in"
        fi
        if ! path=$(command -v "$binary"); then
            bashio::log.info "Agents: ${name} is not installed yet, so a ${name} thread fails (\"process exited with code 127\"). Install it from a connected T3 Code app with this environment selected: ${where}"
        elif ! timeout 30 "$binary" --version >/dev/null 2>&1; then
            bashio::log.warning "Agents: ${name} at ${path} does not run (${binary} --version failed). Reinstall it from a connected T3 Code app: ${where}"
        fi
    done
}

# Authenticate Claude with a long-lived token from `claude setup-token`, if
# set. The token is exported into the environment T3 Code runs in, which the
# Claude Code processes it starts inherit; it is never logged or passed on a
# command line. Claude ranks CLAUDE_CODE_OAUTH_TOKEN above a saved login.
configure_oauth_token() {
    local token credentials
    token=$(get_addon_option 'claude_code_oauth_token' '' "${CLAUDE_CODE_OAUTH_TOKEN:-}")
    # Drop whitespace pasted with the token, including where it wrapped.
    token="${token//[[:space:]]/}"

    if [ -z "$token" ]; then
        unset CLAUDE_CODE_OAUTH_TOKEN
        if option_was_set claude_code_oauth_token; then
            bashio::log.warning "Claude authentication: claude_code_oauth_token was set at the last start and is empty now, so Claude uses its own sign-in, if any. If you didn't clear it, paste the token again in the Configuration tab"
        else
            bashio::log.info "Claude authentication: sign in from T3 Code (no long-lived token set)"
        fi
        remember_option_set claude_code_oauth_token false
        return 0
    fi
    remember_option_set claude_code_oauth_token true

    export CLAUDE_CODE_OAUTH_TOKEN="$token"
    bashio::log.info "Claude authentication: long-lived token from claude_code_oauth_token"

    # A saved login is unused while the token is set but keeps its full
    # access, including claude.ai connectors, until it is removed.
    credentials="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json"
    if jq -e '.claudeAiOauth' "$credentials" >/dev/null 2>&1; then
        bashio::log.warning "A full Claude sign-in is still saved in ${credentials}. Remove it with Sign out on the Claude provider in T3 Code (Settings → Providers)"
    fi
}

# Ask a signed-in T3 Code device to add this machine to the owner's T3
# account. The machine never receives the account's sign-in: someone signed in
# to that account approves the request (checking the code) from another device,
# within 7 days, and the running server then links itself.
request_t3_connect() {
    local email raw_email email_hash status_json enabled linked request_json request_status
    local request_for requested_hash linked_hash

    email=$(get_addon_option 't3_connect_email' '' "${T3_CONNECT_EMAIL:-}")
    email="${email//[[:space:]]/}"
    raw_email="$email"
    if [ -n "$email" ] && ! [[ "$email" =~ ^[^@]+@[^@]+\.[^@]+$ ]]; then
        bashio::log.error "T3 Connect: t3_connect_email is not an email address; T3 Connect stays off until it is fixed"
        email=""
    fi
    email_hash=""
    if [ -n "$email" ]; then
        email_hash=$(printf '%s' "${email,,}" | sha256sum | cut -d ' ' -f1)
    fi
    requested_hash=$(jq -r '.requested // empty' "$CONNECT_STATE" 2>/dev/null) || requested_hash=""
    linked_hash=$(jq -r '.linked // empty' "$CONNECT_STATE" 2>/dev/null) || linked_hash=""

    # Both commands read local state only and answer in about a second. When
    # either fails, the add-on can't tell whether this machine is linked, so
    # it changes nothing: no new request, nothing withdrawn.
    if ! status_json=$(timeout 15 t3 status --json 2>/dev/null) \
        || ! enabled=$(jq -er '.connect.enabled | if type == "boolean" then tostring else error end' <<< "$status_json" 2>/dev/null); then
        connect_state_unknown "local settings"
        return 0
    fi
    linked=false
    if [ "$enabled" = "true" ]; then
        linked=true
    elif ! status_json=$(timeout 15 t3 connect status --json 2>/dev/null) \
        || ! linked=$(jq -er '.linked | if type == "boolean" then tostring else error end' <<< "$status_json" 2>/dev/null); then
        connect_state_unknown "link status"
        return 0
    fi

    if [ "$linked" = "true" ]; then
        CONNECT_ROUTE=true
        # The request that led to the link was for the address recorded then.
        if [ -z "$linked_hash" ] && [ -n "$requested_hash" ]; then
            linked_hash="$requested_hash"
            save_connect_state "" "$linked_hash"
        fi
        if [ -z "$email" ]; then
            bashio::log.info "T3 Connect: linked. Devices signed in to your T3 account can reach this add-on. t3_connect_email is only needed to make the request, so leaving it empty is fine"
        elif [ -n "$linked_hash" ] && [ "$email_hash" != "$linked_hash" ]; then
            bashio::log.warning "T3 Connect: linked, but to the account of an earlier t3_connect_email, not the one set now. The add-on stays on that account. To move it, deregister it there (account menu, T3 Connect, Deregister), then restart the add-on to request the new address"
        else
            bashio::log.info "T3 Connect: linked. Devices signed in to your T3 account can reach this add-on"
        fi
        return 0
    fi

    # T3 exits non-zero with "No T3 Connect request on this machine." when
    # there has never been a request. Any other failure, including a
    # timeout, means the add-on can't tell, and it must not replace a request
    # the owner may be checking.
    local request_error
    request_error=$(mktemp)
    if ! request_json=$(timeout 15 t3 connect request status --json 2>"$request_error"); then
        if grep -qF -e "No T3 Connect request on this machine" "$request_error"; then
            request_json='{}'
        else
            rm -f "$request_error"
            connect_state_unknown "pending request"
            return 0
        fi
    fi
    rm -f "$request_error"
    request_status=$(jq -r '.status // empty' <<< "$request_json" 2>/dev/null) || request_status=""
    request_for=$(jq -r '.for // empty' <<< "$request_json" 2>/dev/null) || request_for=""

    # Keep a pending request for the same address; it stays valid for 7 days
    # and the code must not change while the owner is checking it. The
    # address it was made for is recorded as a hash of the full address,
    # because T3 shows only a masked form. A request for another address, one
    # whose address wasn't recorded, or one with the option cleared is
    # withdrawn.
    if [ "$request_status" = "pending" ] || [ "$request_status" = "approved" ]; then
        if [ -n "$email_hash" ] && [ "$requested_hash" = "$email_hash" ]; then
            log_connect_request "$request_json"
            CONNECT_ROUTE=true
            return 0
        fi
        bashio::log.info "T3 Connect: withdrawing the request for ${request_for}, because t3_connect_email changed"
        timeout 15 t3 connect request cancel >/dev/null 2>&1 || true
        save_connect_state "" ""
    fi

    if [ -z "$email" ]; then
        if [ -z "$raw_email" ] && option_was_set t3_connect_email; then
            bashio::log.warning "T3 Connect: off. t3_connect_email was set at the last start and is empty now; if you didn't clear it, enter it again"
        else
            bashio::log.info "T3 Connect: off. Set t3_connect_email to request it"
        fi
        remember_option_set t3_connect_email false
        return 0
    fi
    remember_option_set t3_connect_email true

    if ! request_json=$(timeout 30 t3 connect --for "$email" --json 2>/dev/null) \
        || [ -z "$(jq -r '.code // empty' <<< "$request_json" 2>/dev/null)" ]; then
        bashio::log.warning "T3 Connect: could not create a request for ${email:0:1}***@${email#*@}; the add-on retries on its next start"
        CONNECT_REQUEST_FAILED=true
        return 0
    fi
    save_connect_state "$email_hash" ""
    log_connect_request "$request_json"
    CONNECT_ROUTE=true
}

# The add-on couldn't read T3 Connect's state. Leave everything as it is and
# still create a pairing code, since the machine may well be linked.
connect_state_unknown() {
    bashio::log.warning "T3 Connect: could not read the ${1}; leaving T3 Connect as it is. Restart the add-on to try again"
    CONNECT_ROUTE=true
}

# Hashes of the full email address of the pending request and of the one the
# machine was linked with. An empty argument clears that field, except that
# linking keeps the requested address as the linked one.
readonly CONNECT_STATE="${OUTPOST_STATE_DIR}/connect.json"
save_connect_state() {
    local tmp
    tmp=$(mktemp "${CONNECT_STATE}.XXXXXX") || return 0
    if jq -n --arg requested "$1" --arg linked "$2" \
        '{requested: $requested, linked: $linked} | with_entries(select(.value != ""))' > "$tmp" \
        && mv "$tmp" "$CONNECT_STATE"; then
        return 0
    fi
    rm -f "$tmp"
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
    # T3 Code shows this approval screen name, not the environment name: it
    # is the add-on container's hostname, which an add-on cannot change.
    bashio::log.info "T3 Connect: the approval screen names this machine \"$(hostname)\"; it shows the environment name once linked"
}

# The address other devices use to reach the server when LAN access is on:
# the host's IPv4 address on its primary interface (Supervisor
# /network/interface/default/info) and the host port published for 3773/tcp
# (Supervisor /addons/self/info, `network`). LAN_HOST_ADDRESS and
# LAN_HOST_PORT override them for local Docker runs. Sets LAN_BASE_URL when
# both are known, else LAN_HINT, and logs which one is missing.
LAN_BASE_URL=""
LAN_HINT=""
resolve_lan_address() {
    local address="${LAN_HOST_ADDRESS:-}" host_port="${LAN_HOST_PORT:-}"
    local port_known=true address_known=true

    if [ -z "$host_port" ]; then
        # Exits non-zero only if the Supervisor can't be asked; an unpublished
        # port reads as empty.
        if host_port=$(bashio::app.port "${PORT}/tcp" 2>/dev/null); then
            if [ -z "$host_port" ] || [ "$host_port" = "null" ]; then
                host_port=""
                bashio::log.warning "LAN access is on, but no host port is published for ${PORT}/tcp, so no device can reach T3 Code. In the add-on's Network card, show disabled ports, set ${PORT}/tcp (or press Reset to defaults), save and restart"
            fi
        else
            host_port=""
            port_known=false
            bashio::log.warning "LAN access: could not read the published port for ${PORT}/tcp from the Supervisor"
        fi
    fi
    if [ -z "$address" ]; then
        address=$(bashio::network.ipv4_address 2>/dev/null | head -n 1) || address=""
        address="${address%%/*}"
        if [ -z "$address" ] || [ "$address" = "null" ]; then
            address=""
            address_known=false
            bashio::log.warning "LAN access: could not read this machine's IPv4 address from the Supervisor"
        fi
    fi

    if [ -n "$address" ] && [ -n "$host_port" ]; then
        LAN_BASE_URL="http://${address}:${host_port}"
        bashio::log.info "LAN access: T3 Code answers at ${LAN_BASE_URL}"
    elif [ -n "$host_port" ]; then
        LAN_HINT="http://<Home Assistant IP>:${host_port}"
    elif [ "$port_known" = "false" ] && [ "$address_known" = "true" ] && [ -n "$address" ]; then
        LAN_HINT="http://${address}:<host port for ${PORT}/tcp>"
    elif [ "$port_known" = "false" ]; then
        LAN_HINT="http://<Home Assistant IP>:<host port for ${PORT}/tcp>"
    fi
}

# Mint a short-lived, single-use pairing code once the server is up, for
# `t3 environment link` and for direct LAN pairing. It goes to the add-on log
# only. Restart the add-on for a new one; unused codes expire after PAIRING_TTL.
print_pairing_code() {
    local output token expires pair_url
    local base_args=()

    if [ -n "$LAN_BASE_URL" ]; then
        base_args=(--base-url "$LAN_BASE_URL")
    fi

    for _ in $(seq 1 60); do
        if output=$(t3 auth pairing create --ttl "$PAIRING_TTL" --label "Outpost log" "${base_args[@]}" --json 2>/dev/null); then
            token=$(jq -r '.credential // empty' <<< "$output" 2>/dev/null) || token=""
            expires=$(jq -r '.expiresAt // empty' <<< "$output" 2>/dev/null) || expires=""
            pair_url=$(jq -r '.pairUrl // empty' <<< "$output" 2>/dev/null) || pair_url=""
            if [ -n "$token" ]; then
                bashio::log.info "Pairing code (single use, expires ${expires}): ${token}"
                if [ -n "$pair_url" ]; then
                    bashio::log.info "Pairing link for devices on your network (same code, plain HTTP): ${pair_url}"
                elif [ -n "$LAN_HINT" ]; then
                    bashio::log.info "For LAN pairing, use the code with ${LAN_HINT}"
                fi
                return 0
            fi
        fi
        sleep 2
    done
    bashio::log.warning "Could not create a pairing code; restart the add-on to try again"
}

# Every start sweeps away temporary backups an interrupted import may have
# left (they hold the old add-on's sign-ins); with import_terminal_addons on,
# it also imports session history and memory from this repository's terminal
# add-ons, once per source add-on (recorded in /data/outpost/imports.json).
# Both run in the background, quietly when there is nothing to do: the import
# waits for the Supervisor to finish starting, which at boot is after this
# add-on starts.
start_import() {
    local enabled
    enabled=$(get_addon_option 'import_terminal_addons' 'false' "${IMPORT_TERMINAL_ADDONS:-}")
    if [ "$enabled" = "true" ]; then
        /usr/local/bin/outpost-import --startup &
    else
        /usr/local/bin/outpost-import --sweep &
    fi
}

# The T3 Code the server runs: the launcher's active version in /data if its
# directory is complete, which is where the T3 Code app's updates go, so it
# wins even over a newer copy in the image. Without one (a new install, or an
# install from before 0.2.0) the image's copy in /opt/t3 is copied into
# /data as T3 Code's launcher would install it: into a temporary sibling,
# the .install-complete marker last, then renamed into place. Sets T3_DIR.
readonly T3_SEED_VERSION="${OUTPOST_T3_SEED_VERSION:?}"
T3_DIR=""
select_runtime() {
    local versions="${T3_RUNTIME_DIR}/versions" staging
    T3_DIR=$(t3_active_dir)
    if [ -n "$T3_DIR" ]; then
        return 0
    fi
    T3_DIR="${versions}/${T3_SEED_VERSION}"
    if t3_version_complete "$T3_SEED_VERSION"; then
        return 0
    fi
    bashio::log.info "Copying T3 Code ${T3_SEED_VERSION} from the image into ${versions}, once (about 500 MB)"
    staging="${versions}/.outpost-seed-${T3_SEED_VERSION}"
    rm -rf "$staging" "$T3_DIR"
    if ! mkdir -p "$versions" \
        || ! cp -a /opt/t3 "$staging" \
        || ! printf '%s' "$T3_SEED_VERSION" > "${staging}/.install-complete" \
        || ! mv "$staging" "$T3_DIR"; then
        rm -rf "$staging"
        bashio::log.error "Could not copy T3 Code into ${versions} (is the storage full?)"
        exit 1
    fi
}

LAUNCHER_PID=""
STOPPING=false
stop_launcher() {
    STOPPING=true
    if [ -n "$LAUNCHER_PID" ]; then
        kill -TERM "$LAUNCHER_PID" 2>/dev/null || true
    fi
}

start_server() {
    local lan_access
    lan_access=$(get_addon_option 'lan_access' 'false' "${LAN_ACCESS:-}")

    # T3 Code's launcher takes its settings from the environment and passes
    # them on to the server it starts. The host is always set: without it, a
    # launcher-managed server listens on every interface.
    export T3CODE_MODE=web
    export T3CODE_PORT="$PORT"
    export T3CODE_NO_BROWSER=true
    # Loopback by default: T3 Connect's tunnel runs inside the container and
    # reaches the server on 127.0.0.1, so nothing needs to listen elsewhere.
    export T3CODE_HOST=127.0.0.1
    export T3CODE_LAN=false
    unset T3_BOOT_SERVICE_UNIT
    if [ "$lan_access" = "true" ]; then
        bashio::log.warning "LAN access is on: T3 Code accepts connections from your network over plain HTTP. Anyone who can reach it and read a pairing code can control this add-on, and anyone watching the network can read the traffic"
        export T3CODE_HOST=0.0.0.0
        export T3CODE_LAN=true
        resolve_lan_address
    fi

    # A pairing code is only useful if a device can reach the server.
    local pairing_note
    if [ "$CONNECT_ROUTE" = "true" ] || [ "$lan_access" = "true" ]; then
        print_pairing_code &
        pairing_note="only reachable inside the add-on; use the add-on's pairing code above"
    elif [ "$CONNECT_REQUEST_FAILED" = "true" ]; then
        bashio::log.warning "No device can reach T3 Code until the T3 Connect request is made, so no pairing code is created. Restart the add-on once it can reach the internet"
        pairing_note="only reachable inside the add-on"
    else
        bashio::log.warning "No access route is configured, so no device can reach T3 Code and no pairing code is created. Set t3_connect_email (T3 Connect, recommended) or turn on lan_access, then restart"
        pairing_note="only reachable inside the add-on"
    fi

    apply_names &
    # The Supervisor watchdog's health check (port 3774, see health.py).
    python3 -I /opt/outpost/health.py &

    # T3 Code may log its own pairing URL on start. It points at 127.0.0.1
    # inside the add-on, so it can't be used from another device; drop its
    # token.
    exec > >(sed -u -E "s|^( *pairingUrl: ).*\$|\\1(${pairing_note})|")

    cd /config
    trap stop_launcher TERM INT
    # The launcher runs the server as its child and swaps it for a new
    # version when the T3 Code app asks for an update. If the server dies,
    # the launcher exits non-zero; start it again, picking the active version
    # anew, unless that happened 5 times within 10 minutes.
    local status failures=()
    while :; do
        select_runtime
        bashio::log.info "Starting T3 Code ${T3_DIR##*/} on port ${PORT} with project /config"
        "${T3_DIR}/t3" __service-launcher &
        LAUNCHER_PID=$!
        status=0
        wait "$LAUNCHER_PID" || status=$?
        # A stop signal interrupts wait; wait again for the launcher to stop
        # its server.
        while [ "$STOPPING" = "true" ] && kill -0 "$LAUNCHER_PID" 2>/dev/null; do
            wait "$LAUNCHER_PID" || true
        done
        LAUNCHER_PID=""
        if [ "$STOPPING" = "true" ]; then
            exit 0
        fi
        if [ "$status" -eq 0 ]; then
            bashio::log.info "T3 Code's launcher stopped"
            exit 0
        fi
        local now kept=() t
        now=$(date +%s)
        for t in "${failures[@]}" "$now"; do
            if [ $((now - t)) -lt 600 ]; then
                kept+=("$t")
            fi
        done
        failures=("${kept[@]}")
        if [ "${#failures[@]}" -ge 5 ]; then
            bashio::log.error "T3 Code stopped 5 times within 10 minutes (last exit code ${status}); stopping the add-on"
            exit 1
        fi
        bashio::log.warning "T3 Code stopped unexpectedly (exit code ${status}); starting it again in 5 seconds"
        sleep 5 &
        wait $! || true
        if [ "$STOPPING" = "true" ]; then
            exit 0
        fi
    done
}

main() {
    init_environment
    # Before anything that can start Claude Code (the server and the import).
    configure_claude_retention
    configure_git
    configure_oauth_token
    install_agent_context
    check_agents
    request_t3_connect
    start_import
    start_server
}

main "$@"
