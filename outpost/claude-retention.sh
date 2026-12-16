# shellcheck shell=bash
# Sourced by run.sh and outpost-import: which transcript retention Claude Code
# applies (its cleanupPeriodDays setting), read from the settings files it
# loads, highest precedence first. Claude Code deletes a session transcript,
# with its subagent and tool-result folder, once the transcript's
# modification time is older than that many days; memory files are kept. It
# runs that cleanup when it starts, at most about once a day (marker
# ~/.claude/.last-cleanup).
#
# Checked against Claude Code 2.1.347: cleanupPeriodDays must be a whole
# number from 1 to 9007199254740991 (0 is rejected; some earlier versions
# took 0 to mean "write no transcripts"). Missing means 30. While a settings
# file can't be parsed, or the value is invalid, Claude Code skips the
# cleanup. Local and project settings in /config/.claude override the user's.

# The user settings file Outpost writes the option into. Outpost doesn't set
# CLAUDE_CONFIG_DIR, so this is ~/.claude under /data/home.
claude_user_settings() {
    printf '%s\n' "${CLAUDE_CONFIG_DIR:-${HOME:-/data/home}/.claude}/settings.json"
}

readonly CLAUDE_DEFAULT_RETENTION=30
readonly CLAUDE_MAX_RETENTION=9007199254740991

# Classify one settings file ($1). Prints one of:
#   absent            no such file (or empty)
#   unreadable        not a regular file, unreadable, or not a JSON object
#   unset             a JSON object without cleanupPeriodDays
#   value <days>      a valid cleanupPeriodDays
#   invalid <json>    cleanupPeriodDays that Claude Code rejects
claude_settings_retention() {
    local file="$1" raw
    if [ ! -e "$file" ] && [ ! -L "$file" ]; then
        echo absent
        return 0
    fi
    if [ ! -f "$file" ] || [ ! -r "$file" ]; then
        echo unreadable
        return 0
    fi
    if [ ! -s "$file" ]; then
        echo absent
        return 0
    fi
    if ! raw=$(jq -cre 'if type == "object" then (.cleanupPeriodDays // "unset" | tojson) else error end' \
        "$file" 2>/dev/null); then
        echo unreadable
        return 0
    fi
    if [ "$raw" = '"unset"' ]; then
        # `// "unset"` also turns null and false into "unset"; Claude Code
        # rejects those, so look again.
        if jq -e 'has("cleanupPeriodDays")' "$file" >/dev/null 2>&1; then
            echo "invalid $(jq -c '.cleanupPeriodDays' "$file")"
        else
            echo unset
        fi
        return 0
    fi
    if jq -e --argjson max "$CLAUDE_MAX_RETENTION" \
        '.cleanupPeriodDays | type == "number" and . == floor and . >= 1 and . <= $max' "$file" >/dev/null 2>&1; then
        echo "value $(jq -r '.cleanupPeriodDays' "$file")"
    else
        echo "invalid $(printf '%s' "$raw" | cut -c1-40)"
    fi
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
            unreadable)
                CLAUDE_RETENTION_SOURCE="$file"
                CLAUDE_RETENTION_REASON="${file} can't be read as JSON"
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
