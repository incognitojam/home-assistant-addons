# shellcheck shell=bash
# Sourced by run.sh: reading and safely changing Claude Code's settings files,
# and the claude_history_retention_days option.
#
# Two start-up steps write Claude's user settings: the history retention
# (cleanupPeriodDays) and the default permission mode
# (permissions.defaultMode). Both go through claude_settings_update, which
# changes only its own key and refuses a file Claude Code can't read, so
# neither step can undo the other's key or replace a file the user can still
# repair. The order between them doesn't matter for that; the retention runs
# first because it must be in place before anything can start Claude.
#
# Claude Code deletes a session transcript, with its subagent and tool-result
# folder, once the transcript's modification time is older than
# cleanupPeriodDays (30 when unset). It runs that cleanup when a session
# starts, at most about once a day (marker ~/.claude/.last-cleanup); memory
# files are kept, and `claude --version` doesn't run it. How Claude Code
# reads each kind of file is described in claude-settings.py, which
# classifies them; tests/retention.sh checks the cases against the Claude
# Code in the image.

readonly CLAUDE_SETTINGS_CLASSIFIER=/opt/scripts/claude-settings.py
readonly CLAUDE_DEFAULT_RETENTION=30
readonly DEFAULT_RETENTION_DAYS=999999
# The value the add-on last wrote, kept outside Claude's settings so a value
# set by hand can be told apart from the add-on's own.
readonly RETENTION_STATE=/data/claude-retention.json

# The user settings file: under CLAUDE_CONFIG_DIR, or ~/.claude when unset.
claude_user_settings() {
    printf '%s\n' "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
}

# Classify a settings file ($1); see claude-settings.py for the answers. If
# the classifier itself fails, the answer is "unchecked" followed by what jq
# alone can tell (claude_settings_basic_status), so the writers can still
# handle a missing, empty or valid JSON object file, and nothing claims to
# know how Claude reads it.
claude_settings_status() {
    local status
    if ! status=$(python3 -I "$CLAUDE_SETTINGS_CLASSIFIER" "$1" 2>/dev/null) || [ -z "$status" ]; then
        status="unchecked $(claude_settings_basic_status "$1")"
    fi
    printf '%s\n' "$status"
}

# What jq alone can tell about a settings file: absent (no file and no
# link), empty (0 bytes), object (exactly one JSON object) or other.
claude_settings_basic_status() {
    local file="$1"
    if [ ! -e "$file" ] && [ ! -L "$file" ]; then
        echo absent
    elif [ ! -f "$file" ]; then
        echo other
    elif [ ! -s "$file" ]; then
        echo empty
    elif jq -se 'length == 1 and (.[0] | type) == "object"' "$file" >/dev/null 2>&1; then
        echo object
    else
        echo other
    fi
}

# Apply a jq filter ($2, with jq arguments after it) to the settings file
# $1. Only a file that is missing, empty, blank or one JSON object is
# changed; its other keys and their order are kept. A symbolic link to a file
# is followed and stays a link. The result is written beside the file, given
# the file's permissions (644 for a new file) and renamed over it, so Claude
# never reads a half-written file.
# Returns 0 when written, 1 when writing failed, 2 when the file was left
# alone because of its state, 3 when jq couldn't process it (jq's own
# message is dropped; the caller logs one line).
claude_settings_update() {
    local file="$1" filter="$2" status target dir tmp mode
    shift 2
    status=$(claude_settings_status "$file")
    case "$status" in
        absent | blank | empty | unset | value\ * | invalid\ *) ;;
        "unchecked absent" | "unchecked empty" | "unchecked object") ;;
        *) return 2 ;;
    esac
    target="$file"
    if [ -L "$file" ]; then
        target=$(readlink -f "$file") || return 2
    fi
    dir=$(dirname "$target")
    mkdir -p "$dir" || return 1
    tmp=$(mktemp "${target}.XXXXXX") || return 1
    mode=644
    if [ -f "$target" ]; then
        mode=$(stat -c %a "$target") || mode=644
    fi
    if ! chmod "$mode" "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    case "$status" in
        absent | blank | empty | "unchecked absent" | "unchecked empty")
            jq -n "$@" "{} | ${filter}" > "$tmp" 2>/dev/null ;;
        *)
            jq "$@" "$filter" "$target" > "$tmp" 2>/dev/null ;;
    esac || { rm -f "$tmp"; return 3; }
    mv -f "$tmp" "$target" || { rm -f "$tmp"; return 1; }
}

# Text from a file name or link target that is safe on one log line.
log_safe() {
    printf '%s' "$1" | LC_ALL=C tr -d '\000-\037\177' | cut -c1-200
}

# The retention Claude Code applies in /config, where the terminal starts.
# Sets:
#   CLAUDE_RETENTION_DAYS    days, or empty when the cleanup is paused
#   CLAUDE_RETENTION_SOURCE  the file that sets it, "default" for Claude's
#                            own default, or the file that pauses the cleanup
#   CLAUDE_RETENTION_REASON  why the cleanup is paused (empty otherwise)
claude_retention_in_force() {
    local file status user found_days="" found_source=""
    CLAUDE_RETENTION_DAYS=""
    CLAUDE_RETENTION_SOURCE=""
    CLAUDE_RETENTION_REASON=""
    user=$(claude_user_settings)
    # Managed, then local, project and user settings; the first value wins,
    # but any file Claude Code can't read pauses the cleanup.
    for file in /etc/claude-code/managed-settings.json \
        /config/.claude/settings.local.json \
        /config/.claude/settings.json \
        "$user"; do
        status=$(claude_settings_status "$file")
        case "$status" in
            unchecked\ *)
                # Without the classifier there is no telling how Claude reads
                # the files, so claim nothing.
                CLAUDE_RETENTION_SOURCE=unchecked
                return 0
                ;;
            empty)
                # Claude Code skips a 0-byte project file but treats a 0-byte
                # user file as broken.
                if [ "$file" = "$user" ]; then
                    CLAUDE_RETENTION_SOURCE="$file"
                    CLAUDE_RETENTION_REASON="$(log_safe "$file") is empty (0 bytes), which Claude Code reads as broken"
                    return 0
                fi
                ;;
            unreadable\ *)
                CLAUDE_RETENTION_SOURCE="$file"
                CLAUDE_RETENTION_REASON="$(log_safe "$file") ${status#unreadable }"
                return 0
                ;;
            invalid\ *)
                CLAUDE_RETENTION_SOURCE="$file"
                CLAUDE_RETENTION_REASON="cleanupPeriodDays in $(log_safe "$file") is ${status#invalid }, which Claude Code rejects (it takes a whole number of at least 1)"
                return 0
                ;;
            value\ *)
                if [ -z "$found_source" ]; then
                    found_days="${status#value }"
                    found_source="$file"
                fi
                ;;
        esac
    done
    if [ -n "$found_source" ]; then
        CLAUDE_RETENTION_DAYS="$found_days"
        CLAUDE_RETENTION_SOURCE="$found_source"
    else
        CLAUDE_RETENTION_DAYS="$CLAUDE_DEFAULT_RETENTION"
        CLAUDE_RETENTION_SOURCE=default
    fi
}

# "30 days", or "999999 days (effectively forever)" from 100 years up.
claude_retention_phrase() {
    if [ "$1" -ge 36500 ] 2>/dev/null; then
        printf '%s days (effectively forever)\n' "$1"
    else
        printf '%s days\n' "$1"
    fi
}

record_retention() {
    local tmp
    # Renaming over a directory would move the file into it instead.
    if [ -e "$RETENTION_STATE" ] && { [ -L "$RETENTION_STATE" ] || [ ! -f "$RETENTION_STATE" ]; }; then
        bashio::log.warning "Claude history: $(log_safe "$RETENTION_STATE") isn't a regular file, so the add-on can't record the value it wrote, and won't replace that value when the option changes. Remove it and restart the add-on"
        return 0
    fi
    tmp=$(mktemp "${RETENTION_STATE}.XXXXXX") || return 0
    if jq -n --argjson days "$1" '{written: $days}' > "$tmp" && mv -f "$tmp" "$RETENTION_STATE"; then
        return 0
    fi
    rm -f "$tmp"
}

# Write the claude_history_retention_days option into Claude's user settings
# as cleanupPeriodDays, before anything can start Claude. A cleanupPeriodDays
# that differs from the value the add-on last wrote was set by hand and is
# kept. Logs one "Claude history:" line saying which retention is in force
# and why: what is in force, or why it can't tell. Never fails the start.
configure_claude_retention() {
    local desired settings shown status current recorded write=false why_not="" applied=false rc

    desired=$(get_addon_option 'claude_history_retention_days' "$DEFAULT_RETENTION_DAYS" "${CLAUDE_HISTORY_RETENTION_DAYS:-}")
    if ! [[ "$desired" =~ ^[1-9][0-9]{0,5}$ ]]; then
        bashio::log.error "Claude history: claude_history_retention_days must be a whole number from 1 to 999999; using ${DEFAULT_RETENTION_DAYS}"
        desired="$DEFAULT_RETENTION_DAYS"
    fi

    settings=$(claude_user_settings)
    shown=$(log_safe "$settings")
    recorded=$(jq -r '.written // empty' "$RETENTION_STATE" 2>/dev/null) || recorded=""
    [[ "$recorded" =~ ^[1-9][0-9]*$ ]] || recorded=""
    status=$(claude_settings_status "$settings")
    case "$status" in
        absent | blank | empty | unset | "unchecked absent" | "unchecked empty")
            write=true
            ;;
        dangling\ *)
            why_not="${shown} is a symbolic link to $(log_safe "${status#dangling }"), which doesn't exist, and the add-on doesn't create files through links"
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
        "unchecked object")
            # jq's view only: the same rules, without knowing whether Claude
            # accepts the value.
            current=$(jq -r 'if has("cleanupPeriodDays") then (.cleanupPeriodDays | tojson) else "" end' "$settings" 2>/dev/null) || current="?"
            if [ -z "$current" ]; then
                write=true
            elif [ "$current" = "$desired" ]; then
                [ "$recorded" = "$desired" ] || record_retention "$desired"
            elif [ -n "$recorded" ] && [ "$current" = "$recorded" ]; then
                write=true
            else
                why_not="${shown} has cleanupPeriodDays $(log_safe "$current" | cut -c1-48), which the add-on didn't write"
            fi
            ;;
        unchecked\ *)
            why_not="the add-on leaves ${shown} as it is, because jq can't read it as one JSON object either"
            ;;
    esac
    if [ "$write" = "true" ]; then
        rc=0
        # shellcheck disable=SC2016 # a jq variable
        claude_settings_update "$settings" '.cleanupPeriodDays = $days' --argjson days "$desired" || rc=$?
        case "$rc" in
            0) record_retention "$desired" ;;
            3) why_not="jq couldn't process ${shown}, so the add-on left it as it is" ;;
            *) why_not="the add-on could not write to ${shown}" ;;
        esac
    fi
    status=$(claude_settings_status "$settings")
    if [ "$status" = "value ${desired}" ]; then
        applied=true
    elif [ "$status" = "unchecked object" ] \
        && jq -e --argjson days "$desired" '.cleanupPeriodDays == $days' "$settings" >/dev/null 2>&1; then
        applied=true
    fi

    claude_retention_in_force
    local source_shown note
    source_shown=$(log_safe "$CLAUDE_RETENTION_SOURCE")
    # Claude Code also skips its cleanup while a settings file has an error
    # that is valid JSON (a setting of the wrong type, for example), which the
    # add-on doesn't check; so no line promises a deletion.
    note="Claude Code deletes nothing at all while one of its settings files has an error"
    if [ "$CLAUDE_RETENTION_SOURCE" = "unchecked" ] && [ "$applied" = "true" ]; then
        bashio::log.warning "Claude history: the add-on couldn't check Claude's settings files (its python3 check failed), so it can't tell which retention Claude Code applies. claude_history_retention_days (${desired}) is set as cleanupPeriodDays in ${shown}; a cleanupPeriodDays in /config/.claude takes precedence"
    elif [ "$CLAUDE_RETENTION_SOURCE" = "unchecked" ]; then
        bashio::log.warning "Claude history: the add-on couldn't check Claude's settings files (its python3 check failed), so it can't tell which retention Claude Code applies. claude_history_retention_days (${desired}) is not applied: ${why_not:-${shown} has a cleanupPeriodDays the add-on did not write}"
    elif [ -z "$CLAUDE_RETENTION_DAYS" ] && [ "$CLAUDE_RETENTION_SOURCE" = "$settings" ]; then
        bashio::log.warning "Claude history: ${CLAUDE_RETENTION_REASON}, so Claude Code skips deleting old transcripts until that is fixed. The add-on leaves that file as it is, so claude_history_retention_days (${desired}) is not applied"
    elif [ -z "$CLAUDE_RETENTION_DAYS" ] && [ "$applied" = "true" ]; then
        bashio::log.warning "Claude history: ${CLAUDE_RETENTION_REASON}, so Claude Code skips deleting old transcripts until that file is fixed. claude_history_retention_days (${desired}) is set in ${shown} and applies once it is"
    elif [ -z "$CLAUDE_RETENTION_DAYS" ]; then
        bashio::log.warning "Claude history: ${CLAUDE_RETENTION_REASON}, so Claude Code skips deleting old transcripts until that file is fixed. claude_history_retention_days (${desired}) is not applied either: ${why_not:-${shown} has a cleanupPeriodDays set by hand}"
    elif [ "$CLAUDE_RETENTION_SOURCE" = "$settings" ] && [ "$CLAUDE_RETENTION_DAYS" = "$desired" ]; then
        bashio::log.info "Claude history: transcripts are kept for at least $(claude_retention_phrase "$CLAUDE_RETENTION_DAYS"), from claude_history_retention_days, set as cleanupPeriodDays in ${shown}. ${note}"
    elif [ "$CLAUDE_RETENTION_SOURCE" = "$settings" ]; then
        bashio::log.warning "Claude history: transcripts are kept for at least $(claude_retention_phrase "$CLAUDE_RETENTION_DAYS"), from the cleanupPeriodDays set by hand in ${shown}; claude_history_retention_days (${desired}) is not applied. Remove cleanupPeriodDays from that file to use the option. ${note}"
    elif [ "$CLAUDE_RETENTION_SOURCE" = "default" ]; then
        bashio::log.error "Claude history: Claude Code applies its default retention of ${CLAUDE_RETENTION_DAYS} days and deletes transcripts older than that, because ${why_not:-the add-on could not apply claude_history_retention_days}; claude_history_retention_days (${desired}) is not applied. ${note}"
    elif [ "$applied" = "true" ]; then
        bashio::log.warning "Claude history: transcripts are kept for at least $(claude_retention_phrase "$CLAUDE_RETENTION_DAYS"), from cleanupPeriodDays in ${source_shown}, which takes precedence over claude_history_retention_days (${desired}, set in ${shown}). ${note}"
    else
        bashio::log.warning "Claude history: transcripts are kept for at least $(claude_retention_phrase "$CLAUDE_RETENTION_DAYS"), from cleanupPeriodDays in ${source_shown}, which takes precedence over ${shown}; claude_history_retention_days (${desired}) is not applied. ${note}"
    fi
    return 0
}
