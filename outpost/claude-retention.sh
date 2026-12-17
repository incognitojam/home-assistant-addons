# shellcheck shell=bash
# Sourced by run.sh and outpost-import: which transcript retention Claude Code
# applies (its cleanupPeriodDays setting), read from the settings files it
# loads, highest precedence first. Claude Code deletes a session transcript,
# with its subagent and tool-result folder, once the transcript's
# modification time is older than that many days; memory files are kept. It
# runs that cleanup when it starts, at most about once a day (marker
# ~/.claude/.last-cleanup).
#
# Checked against Claude Code 2.1.350 run offline (tests/retention.sh repeats
# the cases that matter): cleanupPeriodDays must be a whole number from 1 to
# 9007199254740991; an integer-valued literal such as 30.0 or 1e3 counts
# (0 is rejected; some earlier versions took 0 to mean "write no
# transcripts"). Missing means 30. Claude Code skips the cleanup while a
# settings file it reads is malformed JSON, not exactly one JSON object, a
# directory, or holds a cleanupPeriodDays it rejects (0, 30.5, "30", null).
# A missing file, a dangling symlink, and a file of only whitespace (also a
# byte-order mark or non-breaking spaces) count as no settings, so the
# default of 30 applies; a 0-byte user settings file pauses the cleanup, a 0-byte project file doesn't. Local and project
# settings in /config/.claude override the user's.

# The user settings file Outpost writes the option into. Outpost doesn't set
# CLAUDE_CONFIG_DIR, so this is ~/.claude under /data/home.
claude_user_settings() {
    printf '%s\n' "${CLAUDE_CONFIG_DIR:-${HOME:-/data/home}/.claude}/settings.json"
}

readonly CLAUDE_DEFAULT_RETENTION=30
readonly CLAUDE_MAX_RETENTION=9007199254740991

# True when a file ($1) holds nothing but whitespace, a UTF-8 byte-order mark
# and non-breaking spaces, which Claude Code reads as no settings.
claude_settings_blank() {
    ! LC_ALL=C sed 's/\xef\xbb\xbf//g; s/\xc2\xa0//g' "$1" 2>/dev/null | grep -q '[^[:space:]]'
}

# Classify one settings file ($1). Prints one of:
#   absent            no such file, or only whitespace
#   dangling          a symbolic link to nothing (Claude reads it as absent)
#   empty             0 bytes (pauses the cleanup for the user settings only)
#   unreadable        a directory or other non-file, malformed JSON, or not
#                     exactly one JSON object
#   unset             a JSON object without cleanupPeriodDays
#   value <days>      a valid cleanupPeriodDays, as a plain integer
#   invalid <json>    cleanupPeriodDays that Claude Code rejects
claude_settings_retention() {
    local file="$1" kind
    if [ -L "$file" ] && [ ! -e "$file" ]; then
        echo dangling
        return 0
    fi
    if [ ! -e "$file" ]; then
        echo absent
        return 0
    fi
    if [ ! -f "$file" ]; then
        echo unreadable
        return 0
    fi
    if [ ! -s "$file" ]; then
        echo empty
        return 0
    fi
    if claude_settings_blank "$file"; then
        echo absent
        return 0
    fi
    # Slurped, so a file holding two documents is one answer, not two.
    if ! kind=$(jq -sre --argjson max "$CLAUDE_MAX_RETENTION" '
        if length == 1 and (.[0] | type) == "object" then .[0] else error end
        | if has("cleanupPeriodDays") | not then "unset"
          elif (.cleanupPeriodDays | type == "number" and . == floor and . >= 1 and . <= $max)
          then "value \(.cleanupPeriodDays | floor | tostring)"
          else "invalid \(.cleanupPeriodDays | tojson)" end' "$file" 2>/dev/null); then
        echo unreadable
        return 0
    fi
    case "$kind" in
        invalid\ *) printf '%s\n' "$kind" | head -n 1 | cut -c1-48 ;;
        *) printf '%s\n' "$kind" ;;
    esac
}

# The retention Claude Code applies in /config. Sets:
#   CLAUDE_RETENTION_DAYS    days, or empty when the cleanup is paused
#   CLAUDE_RETENTION_SOURCE  the file that sets it, "default" for Claude's
#                            own default, or the file that pauses the cleanup
#   CLAUDE_RETENTION_REASON  why the cleanup is paused (empty otherwise)
# shellcheck disable=SC2034 # read by the scripts that source this file
claude_retention_in_force() {
    local file status found_days="" found_source=""
    CLAUDE_RETENTION_DAYS=""
    CLAUDE_RETENTION_SOURCE=""
    CLAUDE_RETENTION_REASON=""
    # Managed, then local, project and user settings. (Command-line
    # --settings would sit between managed and local; T3 Code passes none
    # that set this.)
    for file in /etc/claude-code/managed-settings.json \
        /config/.claude/settings.local.json \
        /config/.claude/settings.json \
        "$(claude_user_settings)"; do
        status=$(claude_settings_retention "$file")
        case "$status" in
            empty)
                if [ "$file" = "$(claude_user_settings)" ]; then
                    CLAUDE_RETENTION_SOURCE="$file"
                    CLAUDE_RETENTION_REASON="${file} is empty (0 bytes), which Claude Code reads as broken"
                    return 0
                fi
                ;;
            unreadable)
                CLAUDE_RETENTION_SOURCE="$file"
                CLAUDE_RETENTION_REASON="${file} isn't a file holding one JSON object"
                return 0
                ;;
            invalid\ *)
                CLAUDE_RETENTION_SOURCE="$file"
                CLAUDE_RETENTION_REASON="cleanupPeriodDays in ${file} is ${status#invalid }, which Claude Code rejects (it takes a whole number of at least 1)"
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
