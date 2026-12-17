#!/usr/bin/with-contenv bashio
# shellcheck shell=bash
# jq filters are single-quoted on purpose; '\\' is tr's backslash.
# shellcheck disable=SC2016,SC1003
#
# outpost-import: bring agent memory and session history over from this
# repository's Claude Code (claude_terminal) and Codex (codex_terminal)
# terminal add-ons, without touching them.
#
# For each source add-on installed from the same repository as Outpost, it
# asks the Supervisor for an unencrypted partial backup of just that add-on,
# in local storage, streams the backup's download through
# /opt/outpost/import-archive.py, which keeps only an allowlist, and deletes
# the backup again. Nothing passes through /config, /share or /backup inside
# this add-on, and the archive is never stored here.
#
#   outpost-import [--dry-run] [--only claude|codex]
#   outpost-import --startup   (at start with import_terminal_addons on)
#   outpost-import --sweep     (at every other start)
#
# The temporary backup holds the old add-on's whole /data, sign-ins
# included, so it must never be left behind. Its name is recorded in
# /data/outpost/import-pending.json before it is requested, and its job id and
# slug as soon as they are known; it is created as a background job so the
# slug is known before it is finished. Every run, and every add-on start,
# first sweeps: it waits for any recorded backup still being made, deletes
# it, and deletes any backup whose name matches the generated pattern.
#
# --dry-run still makes (and deletes) the backup, since that is the only way
# to read the source, but writes nothing and reports what it would import.
# --startup handles each source once: a source imported, or absent, is
# recorded in /data/outpost/imports.json and skipped quietly afterwards. A
# manual run always looks again (merging is idempotent) and records too.

set -o pipefail

readonly SUPERVISOR="${SUPERVISOR_URL:-http://supervisor}"
readonly STATE_DIR=/data/outpost
readonly RECORD="${STATE_DIR}/imports.json"
readonly PENDING="${STATE_DIR}/import-pending.json"
readonly HOME_DIR=/data/home
# Outpost's Claude settings are under this home, also when the command is
# run from a shell with another HOME.
export HOME="$HOME_DIR"
RETENTION_FROM=""
readonly ARCHIVE_READER=/opt/outpost/import-archive.py
# Which transcript retention Claude Code applies (claude_retention_in_force).
# shellcheck source=claude-retention.sh
. /opt/outpost/claude-retention.sh
# Temporary backups are named "outpost-import-tmp-<source>-<12 hex digits>".
# The sweep deletes only names that match this exactly.
readonly BACKUP_PREFIX="outpost-import-tmp-"
readonly BACKUP_NAME_RE='^outpost-import-tmp-(claude|codex)_terminal-[0-9a-f]{12}$'
# Keep this much free in /data while writing imported files (the override is
# for tests).
readonly RESERVE_BYTES="${OUTPOST_IMPORT_RESERVE_BYTES:-$((256 * 1024 * 1024))}"
# How long to wait for the Supervisor to finish starting (it refuses backups
# until Home Assistant and the add-ons have started) and for a backup to be
# made. The overrides are for tests.
readonly RUNNING_WAIT="${OUTPOST_IMPORT_RUNNING_WAIT:-1800}"
readonly BACKUP_WAIT="${OUTPOST_IMPORT_BACKUP_WAIT:-7200}"
readonly POLL_MAX="${OUTPOST_IMPORT_POLL_MAX:-60}"
# A pending record without a job id (the add-on stopped before the request
# was answered) may stand for a backup that is still being made, which the
# Supervisor doesn't list until it is finished. Such a record is kept, and
# swept for by name, for this long after it was written.
readonly NAME_GRACE="${OUTPOST_IMPORT_NAME_GRACE:-3600}"

MODE=import
DRY_RUN=false
ONLY=""

usage() {
    echo "Usage: outpost-import [--dry-run] [--only claude|codex]" >&2
}

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=true ;;
        --startup) MODE=startup ;;
        --sweep) MODE=sweep ;;
        --only)
            shift
            case "${1:-}" in
                claude | codex) ONLY="$1" ;;
                *) usage; exit 2 ;;
            esac
            ;;
        -h | --help) usage; exit 0 ;;
        *) usage; exit 2 ;;
    esac
    shift
done

log_prefix="Import"
[ "$DRY_RUN" = "true" ] && log_prefix="Import (dry run)"
# bashio colours every line. Keep that for the add-on's log (the startup and
# sweep runs, which Home Assistant's log viewer shows in colour like the rest
# of it) and a terminal; a run whose output is captured, such as an agent's
# command, gets plain lines in the same format.
# The background sweeps a plain run starts write into the same captured
# output, so they inherit the choice.
PLAIN_LOG=false
if [ "${OUTPOST_IMPORT_PLAIN:-}" = "1" ] || { [ "$MODE" = "import" ] && [ ! -t 1 ]; }; then
    PLAIN_LOG=true
    export OUTPOST_IMPORT_PLAIN=1
fi
plain() {
    printf '[%s] %s: %s\n' "$(date +%T)" "$1" "$2"
}
info() {
    if [ "$PLAIN_LOG" = "true" ]; then plain INFO "${log_prefix}: $*"; else bashio::log.info "${log_prefix}: $*"; fi
}
warn() {
    if [ "$PLAIN_LOG" = "true" ]; then plain WARNING "${log_prefix}: $*"; else bashio::log.warning "${log_prefix}: $*"; fi
}
error() {
    if [ "$PLAIN_LOG" = "true" ]; then plain ERROR "${log_prefix}: $*"; else bashio::log.error "${log_prefix}: $*"; fi
}
debug() {
    [ "$PLAIN_LOG" = "true" ] || bashio::log.debug "${log_prefix}: $*"
}

# Text from outside (the Supervisor's messages, the archive reader's errors)
# made safe for bashio's log, which interprets backslashes: control
# characters and backslashes dropped, length capped.
sanitize() {
    printf '%s' "$1" | tr -d '\000-\037\177' | tr '\\' '?' | cut -c1-200
}

# Call the Supervisor API. $1 method, $2 path, $3 optional JSON body, $4
# timeout. Sets API_DATA to the response's `data` on success. On failure, sets
# API_ERROR to the Supervisor's message (or a transport error) and returns 1.
# Globals, not output, so callers keep the error. The token goes to curl on
# stdin, never on a command line.
API_DATA=""
API_ERROR=""
api() {
    local method="$1" path="$2" body="${3:-}" timeout="${4:-30}" response status=0
    local body_args=()
    API_DATA=""
    API_ERROR=""
    if [ -n "$body" ]; then
        body_args=(-H "Content-Type: application/json" --data "$body")
    fi
    response=$(curl -sS -m "$timeout" -X "$method" -H @- "${body_args[@]}" \
        "${SUPERVISOR}${path}" 2>&1 <<< "Authorization: Bearer ${SUPERVISOR_TOKEN:-}") || status=$?
    if [ "$status" -ne 0 ]; then
        API_ERROR="the Supervisor could not be reached (curl exit ${status})"
        return 1
    fi
    if [ "$(jq -r '.result // empty' <<< "$response" 2>/dev/null)" != "ok" ]; then
        API_ERROR=$(jq -r '.message // empty' <<< "$response" 2>/dev/null) || API_ERROR=""
        [ -n "$API_ERROR" ] || API_ERROR="unexpected answer from the Supervisor"
        API_ERROR=$(sanitize "$API_ERROR")
        return 1
    fi
    API_DATA=$(jq -c '.data // {}' <<< "$response")
}

# Rewrite a JSON state file with a jq filter ($1 file, $2 filter, then jq
# arguments). The file is created as {} when missing or unreadable.
update_json() {
    local file="$1" filter="$2" tmp
    shift 2
    tmp=$(mktemp "${file}.XXXXXX") || return 1
    if ! { jq "$@" "$filter" "$file" 2>/dev/null || jq -n "$@" "{} | ${filter}"; } > "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    mv "$tmp" "$file" || { rm -f "$tmp"; return 1; }
}

# Record a temporary backup: $1 name, $2 job id, $3 slug. The time of the
# first record is kept, for NAME_GRACE.
pending_set() {
    update_json "$PENDING" '.[$name] = {job: $job, slug: $slug, at: (.[$name].at // $now)}' \
        --arg name "$1" --arg job "${2:-}" --arg slug "${3:-}" --argjson now "$(date +%s)"
}

pending_remove() {
    update_json "$PENDING" 'del(.[$name])' --arg name "$1"
    if [ "$(jq 'length' "$PENDING" 2>/dev/null)" = "0" ]; then
        rm -f "$PENDING"
    fi
}

# Delete a backup by slug; a backup that no longer exists counts as deleted.
delete_backup() {
    api DELETE "/backups/$1" && return 0
    [[ "$API_ERROR" == *"does not exist"* ]]
}

# Wait for a backup job to finish. Sets JOB_SLUG (the backup's slug, once
# known) and JOB_ERROR. With $3, the pending record of that name gets the
# slug as soon as the job reports it. Returns 0 when it finished, 1 on
# timeout or when the job can't be read (2 if it no longer exists).
wait_for_job() {
    local job="$1" limit="$2" name="${3:-}" waited=0 delay=2 done_ reference
    JOB_SLUG=""
    JOB_ERROR=""
    while true; do
        if api GET "/jobs/${job}"; then
            reference=$(jq -r '.reference // empty' <<< "$API_DATA")
            if [ -n "$reference" ] && [ "$reference" != "$JOB_SLUG" ]; then
                JOB_SLUG="$reference"
                [ -n "$name" ] && pending_set "$name" "$job" "$JOB_SLUG"
            fi
            done_=$(jq -r '.done // false' <<< "$API_DATA")
            if [ "$done_" = "true" ]; then
                JOB_ERROR=$(sanitize "$(jq -r '[.errors[]? | (.message // "unknown error")] | join("; ")' <<< "$API_DATA")")
                return 0
            fi
        elif [[ "$API_ERROR" == *"does not exist"* ]]; then
            return 2
        fi
        [ "$waited" -ge "$limit" ] && return 1
        sleep "$delay"
        waited=$((waited + delay))
        delay=$((delay * 2 > POLL_MAX ? POLL_MAX : delay * 2))
    done
}

# Delete every temporary backup this command made: recorded ones (waiting
# for those still being made) and any whose name matches the generated
# pattern. Quiet when there is nothing to delete. Sets SWEEP_WAITING when
# records without a job are still within NAME_GRACE, so their backups may
# yet appear.
SWEEP_WAITING=false
sweep() {
    local names name job slug status backups at
    SWEEP_WAITING=false
    if [ -f "$PENDING" ]; then
        names=$(jq -r 'keys[]' "$PENDING" 2>/dev/null) || names=""
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            job=$(jq -r --arg n "$name" '.[$n].job // empty' "$PENDING")
            slug=$(jq -r --arg n "$name" '.[$n].slug // empty' "$PENDING")
            if [ -n "$job" ]; then
                status=0
                wait_for_job "$job" "$BACKUP_WAIT" "$name" || status=$?
                if [ "$status" -eq 1 ]; then
                    warn "a temporary backup is still being made; it is deleted at the next start"
                    continue
                fi
                [ -n "$JOB_SLUG" ] && slug="$JOB_SLUG"
            fi
            if [ -n "$slug" ]; then
                if delete_backup "$slug"; then
                    info "deleted temporary backup ${slug} left by an interrupted import"
                    pending_remove "$name"
                else
                    warn "could not delete temporary backup ${slug}: ${API_ERROR}. Delete it in Settings → System → Backups"
                fi
            fi
            # Without a slug, the name sweep below finds it, if it exists.
        done <<< "$names"
    fi

    if ! api GET /backups; then
        debug "could not list backups to sweep: ${API_ERROR}"
        return 1
    fi
    backups="$API_DATA"
    while IFS=$'\t' read -r slug name; do
        [ -n "$slug" ] || continue
        if delete_backup "$slug"; then
            info "deleted temporary backup ${slug} left by an interrupted import"
        else
            warn "could not delete temporary backup ${slug}: ${API_ERROR}. Delete it in Settings → System → Backups"
            continue
        fi
        [ -f "$PENDING" ] && pending_remove "$name"
    done < <(jq -r --arg re "$BACKUP_NAME_RE" \
        '.backups[]? | select((.name // "") | test($re)) | [.slug, .name] | @tsv' <<< "$backups")
    # Records whose backup never appeared (refused, or failed and removed by
    # the Supervisor) are done with once no such backup is listed: with a
    # job, once the job is over; without one, once NAME_GRACE has passed.
    if [ -f "$PENDING" ]; then
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            jq -e --arg n "$name" '[.backups[]?.name] | index($n)' <<< "$backups" >/dev/null && continue
            job=$(jq -r --arg n "$name" '.[$n].job // empty' "$PENDING")
            if [ -n "$job" ]; then
                status=0
                wait_for_job "$job" 0 || status=$?
                [ "$status" -ne 1 ] && pending_remove "$name"
                continue
            fi
            at=$(jq -r --arg n "$name" '.[$n].at // 0 | floor' "$PENDING" 2>/dev/null) || at=0
            if [ $(($(date +%s) - at)) -lt "$NAME_GRACE" ]; then
                SWEEP_WAITING=true
            else
                pending_remove "$name"
            fi
        done < <(jq -r 'keys[]' "$PENDING" 2>/dev/null)
    fi
    return 0
}

# Sweep until no recorded backup can still appear (for --sweep, which runs
# in the background), with growing pauses.
sweep_until_settled() {
    local delay=5
    sweep || true
    while [ "$SWEEP_WAITING" = "true" ]; do
        sleep "$delay"
        delay=$((delay * 2 > POLL_MAX ? POLL_MAX : delay * 2))
        sweep || true
    done
}

# imports.json keeps, per source, the latest run ("latest") and the first
# run that copied anything ("first"), so a later run that finds nothing new
# doesn't hide what the import brought over. A 0.1.1 record (one flat run)
# becomes both, when it copied anything.
record_import() {
    local source="$1" summary="$2"
    [ "$DRY_RUN" = "true" ] && return 0
    record_run "$source" "$(jq -c --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{at: $at} + .' <<< "$summary")"
}

record_run() {
    update_json "$RECORD" '
        def copied: ((.new // 0) + (.updated // 0) + (.renamed // 0)) > 0;
        (.[$source] // {}) as $old
        | (if ($old | has("latest")) then $old
           elif ($old | has("at")) then {latest: $old} + (if ($old | copied) then {first: $old} else {} end)
           else {} end) as $old
        | .[$source] = ($old + {latest: $run}
            + (if ($old | has("first")) or ($run | copied | not) then {} else {first: $run} end))' \
        --arg source "$1" --argjson run "$2" || true
}

human_size() {
    numfmt --to=iec --suffix=B "${1:-0}" 2>/dev/null || echo "${1:-0} bytes"
}

# The Supervisor makes backups only once Home Assistant and the add-ons have
# started (state "running"); at boot this add-on starts before that. Wait,
# with growing pauses, saying so once.
wait_until_running() {
    local waited=0 delay=5 state said=false
    while true; do
        state=""
        api GET /info && state=$(jq -r '.state // empty' <<< "$API_DATA")
        [ "$state" = "running" ] && return 0
        if [ "$said" = "false" ]; then
            info "waiting for Home Assistant to finish starting before making a backup"
            said=true
        fi
        [ "$waited" -ge "$RUNNING_WAIT" ] && return 1
        sleep "$delay"
        waited=$((waited + delay))
        delay=$((delay * 2 > POLL_MAX ? POLL_MAX : delay * 2))
    done
}

# Import from one source add-on. Runs in a subshell, so its EXIT trap deletes
# the backup and the staging directory however it ends.
import_one() (
    local kind="$1" slug="$2" short="$3" source_state="$4"
    local name stage="" errfile="" job="" backup="" finished=false signaled=false uncertain=false
    local backup_info protected size status summary deadline
    name="${BACKUP_PREFIX}${short}-$(head -c 6 /dev/urandom | od -An -tx1 | tr -d ' \n')"

    # shellcheck disable=SC2329 # run by the EXIT trap
    cleanup() {
        if [ "$finished" = "true" ] && [ -n "$backup" ]; then
            if delete_backup "$backup"; then
                info "deleted the temporary backup of ${slug}"
                pending_remove "$name"
            else
                warn "could not delete the temporary backup ${backup} of ${slug}: ${API_ERROR}. It is deleted at the next start, or delete it in Settings → System → Backups"
            fi
        elif [ -n "$job" ] && [ "$signaled" = "false" ]; then
            # Still being made: the sweep waits for it, then deletes it.
            info "the temporary backup of ${slug} is still being made; it is deleted as soon as it is finished"
            /usr/local/bin/outpost-import --sweep &
        elif [ -n "$job" ] || [ "$uncertain" = "true" ] || [ "$signaled" = "true" ]; then
            # Interrupted, or the request's answer was lost: the record stays
            # for the sweep at the next start.
            info "the temporary backup of ${slug}, if it was made, is deleted at the next start"
        else
            # Never requested, or refused: nothing to wait for.
            pending_remove "$name"
        fi
        [ -n "$stage" ] && rm -rf "$stage"
        [ -n "$errfile" ] && rm -f "$errfile"
    }
    trap cleanup EXIT
    trap 'signaled=true; exit 130' INT TERM

    local free
    free=$(df -B1 --output=avail /data | tail -n 1 | tr -d ' ')
    if [ "${free:-0}" -lt "$RESERVE_BYTES" ]; then
        error "only $(human_size "$free") free in /data; at least $(human_size "$RESERVE_BYTES") is needed. Nothing was backed up"
        exit 4
    fi

    deadline=$((SECONDS + RUNNING_WAIT))
    while true; do
        if ! wait_until_running; then
            error "Home Assistant has not finished starting, so the Supervisor makes no backups yet; nothing was imported from ${slug}"
            exit 1
        fi
        info "asking the Supervisor for a partial backup of ${slug} only (unencrypted, local storage). $(state_note "$source_state") This can take a few minutes"
        # Recorded before the request, so the sweep can find it whatever
        # happens next.
        pending_set "$name"
        if api POST /backups/new/partial \
            "$(jq -nc --arg name "$name" --arg slug "$slug" \
                '{name: $name, addons: [$slug], homeassistant: false, compressed: true, location: null, background: true}')" 120; then
            break
        fi
        # A Supervisor that isn't running (yet, or frozen for another backup)
        # refuses with "system is not running"; that passes.
        if [[ "$API_ERROR" == "the Supervisor could not be reached"* ]]; then
            # The backup may have been started anyway.
            uncertain=true
        elif [[ "$API_ERROR" == *"system is not running"* ]] && [ "$SECONDS" -lt "$deadline" ]; then
            debug "the Supervisor is not ready (${API_ERROR}); trying again"
            sleep 10
            continue
        fi
        error "the Supervisor did not create the backup of ${slug}: ${API_ERROR}"
        exit 1
    done
    job=$(jq -r '.job_id // empty' <<< "$API_DATA")
    backup=$(jq -r '.slug // empty' <<< "$API_DATA")
    pending_set "$name" "$job" "$backup"
    if [ -n "$backup" ]; then
        # Answered with a slug: already finished.
        finished=true
    elif [ -n "$job" ]; then
        status=0
        wait_for_job "$job" "$BACKUP_WAIT" "$name" || status=$?
        [ -n "$JOB_SLUG" ] && backup="$JOB_SLUG"
        if [ "$status" -ne 0 ]; then
            error "the backup of ${slug} did not finish in time; nothing was imported"
            [ "$status" -eq 2 ] && finished=true
            exit 1
        fi
        finished=true
        if [ -n "$JOB_ERROR" ]; then
            error "the Supervisor could not make the backup of ${slug}: ${JOB_ERROR}"
            exit 1
        fi
    fi
    if [ -z "$backup" ]; then
        error "the Supervisor did not return the backup of ${slug}"
        exit 1
    fi

    if ! api GET "/backups/${backup}/info"; then
        error "could not read the backup of ${slug}: ${API_ERROR}"
        exit 1
    fi
    backup_info="$API_DATA"
    protected=$(jq -r '.protected // false' <<< "$backup_info")
    size=$(jq -r '.size_bytes // 0 | floor' <<< "$backup_info" 2>/dev/null) || size=0
    if [ "$protected" = "true" ]; then
        error "the Supervisor encrypted the backup of ${slug}, so it can't be read; nothing was imported"
        exit 3
    fi
    if ! jq -e --arg slug "$slug" '[(.addons // .apps // [])[] | .slug] | index($slug)' <<< "$backup_info" >/dev/null; then
        error "the backup does not contain ${slug}; nothing was imported"
        exit 1
    fi
    info "backup of ${slug} is $(human_size "$size"); reading only the allowlisted files from it"

    stage=$(mktemp -d "${STATE_DIR}/import-${short}.XXXXXX") || { error "could not create a staging directory in ${STATE_DIR}"; exit 1; }
    chmod 700 "$stage"
    errfile=$(mktemp "${STATE_DIR}/import-error.XXXXXX")
    local reader_args=(--kind "$kind" --app "$slug" --label "$short" --home "$HOME_DIR"
        --stage "$stage" --reserve "$RESERVE_BYTES")
    [ "$DRY_RUN" = "true" ] && reader_args+=(--dry-run)
    # Only a plain whole number reaches the reader: working out the retention
    # must never fail the import.
    if [ "$kind" = "claude" ] && [[ "$CLAUDE_RETENTION_DAYS" =~ ^[1-9][0-9]{0,15}$ ]]; then
        reader_args+=(--retention-days "$CLAUDE_RETENTION_DAYS")
    fi

    status=0
    summary=$(curl -sS -f -m "$BACKUP_WAIT" -H @- "${SUPERVISOR}/backups/${backup}/download" \
        2>/dev/null <<< "Authorization: Bearer ${SUPERVISOR_TOKEN:-}" \
        | python3 -I "$ARCHIVE_READER" "${reader_args[@]}" 2>"$errfile") || status=$?
    if [ "$status" -ne 0 ]; then
        case "$status" in
            3) error "the backup of ${slug} is encrypted, so it can't be read; nothing was imported" ;;
            4) error "not enough free space in /data to import from ${slug} (keeping $(human_size "$RESERVE_BYTES") free); nothing was imported" ;;
            *) error "could not import from ${slug}: $(sanitize "$(cat "$errfile")")" ;;
        esac
        exit "$status"
    fi

    report "$slug" "$summary"
    record_import "$short" "$summary"
)

# Print words, sanitised one by one, as lines of at most about 150
# characters after the prefix $1, never splitting a name.
wrap_names() {
    local prefix="$1" line="" name
    shift
    for name in "$@"; do
        # Sanitised like other outside text, but not shortened.
        name=$(printf '%s' "$name" | tr -d '\000-\037\177' | tr '\\' '?')
        if [ -n "$line" ] && [ $((${#line} + ${#name} + 2)) -gt 150 ]; then
            info "${prefix}${line},"
            line=""
        fi
        line="${line:+${line}, }${name}"
    done
    [ -n "$line" ] && info "${prefix}${line}"
    return 0
}

report() {
    local slug="$1" summary="$2" files new identical updated renamed blocked rejected withheld bytes
    local transcripts memory_count other expiring
    local -a memory renamed_memory withheld_names
    files=$(jq -r .files <<< "$summary")
    new=$(jq -r .new <<< "$summary")
    identical=$(jq -r .identical <<< "$summary")
    updated=$(jq -r .updated <<< "$summary")
    renamed=$(jq -r .renamed <<< "$summary")
    blocked=$(jq -r .blocked <<< "$summary")
    rejected=$(jq -r .rejected <<< "$summary")
    withheld=$(jq -r .withheld <<< "$summary")
    bytes=$(jq -r .bytes <<< "$summary")
    transcripts=$(jq -r '.kinds.transcripts // 0' <<< "$summary")
    memory_count=$(jq -r '.kinds.memory // 0' <<< "$summary")
    other=$(jq -r '.kinds.other // 0' <<< "$summary")
    expiring=$(jq -r '.expiring // 0' <<< "$summary")
    # The reader already sanitised these; wrap_names sanitises again.
    mapfile -t memory < <(jq -r '.memory[]' <<< "$summary")
    mapfile -t renamed_memory < <(jq -r '.renamed_memory[]' <<< "$summary")
    mapfile -t withheld_names < <(jq -r '.withheld_names[]' <<< "$summary")

    local suffix=".from-${slug#*_}" verb="imported" were="were"
    [ "$DRY_RUN" = "true" ] && verb="would import" && were="would be"
    if [ "$files" -eq 0 ]; then
        info "${slug}: nothing to import (no session history or memory for /config)"
    else
        info "${slug}: ${verb} ${new} new file(s), ${updated} updated and ${renamed} saved alongside, $(human_size "$bytes"); ${identical} ${were} already here"
        if [ $((new + updated + renamed)) -gt 0 ]; then
            info "${slug}: by kind: ${transcripts} transcript(s), ${memory_count} memory file(s), ${other} other (subagent and tool results)"
        fi
    fi
    if [ "$updated" -gt 0 ]; then
        info "${slug}: ${updated} transcript(s) here ${were} the start of a longer one from ${slug} and ${were} replaced by it"
    fi
    if [ "$renamed" -gt 0 ]; then
        info "${slug}: ${renamed} file(s) ${were} saved next to a different file of the same name, with the suffix ${suffix}"
    fi
    [ "${#memory[@]}" -gt 0 ] && wrap_names "${slug}: memory files: " "${memory[@]}"
    if [ "${#renamed_memory[@]}" -gt 0 ]; then
        warn "${slug}: memory files that clashed with Outpost's own were saved alongside, not merged. Ask the agent to merge them:"
        wrap_names "${slug}:   " "${renamed_memory[@]}"
    fi
    if [ "$expiring" -gt 0 ]; then
        local which="imported files" will="Claude Code deletes them the next time it starts"
        [ "$DRY_RUN" = "true" ] && which="files it would import" && will="Claude Code would delete them the next time it starts"
        warn "${slug}: ${expiring} of the ${which} are older than the ${CLAUDE_RETENTION_DAYS}-day history retention in force (${RETENTION_FROM}), so ${will}. To keep them, raise claude_history_retention_days (or remove that cleanupPeriodDays), restart Outpost and run outpost-import --only claude again"
    fi
    [ "$blocked" -gt 0 ] && warn "${slug}: ${blocked} file(s) could not be placed (a link or folder is in the way)"
    [ "$rejected" -gt 0 ] && warn "${slug}: ignored ${rejected} unsafe archive entr(y/ies) (links, devices or paths leaving the folder)"
    if [ "$withheld" -gt 0 ]; then
        info "${slug}: left out ${withheld} file(s) whose names look like sign-ins, keys or settings:"
        wrap_names "${slug}:   " "${withheld_names[@]}"
    fi
    return 0
}

# What happens to the source add-on while it is backed up, from its state in
# the Supervisor's add-on list. The terminal add-ons are backed up hot, so
# the Supervisor neither stops nor starts them.
state_note() {
    case "$1" in
        started) echo "${slug} is running and keeps running." ;;
        stopped) echo "${slug} is stopped and stays stopped." ;;
        *) echo "The Supervisor doesn't stop or start ${slug} for it." ;;
    esac
}

# Records whose backups may still appear: hand them to a background sweep,
# which waits for this run's lock, so this run doesn't wait for them.
sweep_later() {
    if [ "$SWEEP_WAITING" = "true" ]; then
        /usr/local/bin/outpost-import --sweep 9<&- &
    fi
}

main() {
    local self prefix installed kind short slug any=false failed=false todo=()
    if ! mkdir -p "$STATE_DIR" || ! chmod 700 "$STATE_DIR"; then
        error "cannot use ${STATE_DIR}"
        exit 1
    fi
    # Lock the state directory itself, so no lock file is left behind. A
    # sweep started by an import waits for that import to finish.
    exec 9< "$STATE_DIR"
    if [ "$MODE" = "sweep" ]; then
        flock -w "$BACKUP_WAIT" 9 || exit 0
    elif ! flock -n 9; then
        [ "$MODE" = "startup" ] && exit 0
        error "another import is running"
        exit 1
    fi
    # Staging directories of an interrupted run.
    rm -rf "${STATE_DIR}"/import-claude_terminal.* "${STATE_DIR}"/import-codex_terminal.* "${STATE_DIR}"/import-error.*

    if [ "$MODE" = "sweep" ]; then
        sweep_until_settled
        exit 0
    fi
    if [ "$MODE" = "startup" ]; then
        sweep || true
        sweep_later
    fi

    for kind in claude codex; do
        [ -n "$ONLY" ] && [ "$ONLY" != "$kind" ] && continue
        short="${kind}_terminal"
        if [ "$MODE" = "startup" ] && jq -e --arg s "$short" 'has($s)' "$RECORD" >/dev/null 2>&1; then
            debug "${short}: already handled on $(jq -r --arg s "$short" '.[$s] | (.latest.at // .at)' "$RECORD"); run outpost-import to look again"
            continue
        fi
        todo+=("$kind")
    done
    [ "${#todo[@]}" -eq 0 ] && exit 0

    if ! api GET /addons/self/info; then
        error "the Supervisor is unreachable or refused the request (${API_ERROR}); nothing was imported"
        exit 1
    fi
    self=$(jq -r '.slug // empty' <<< "$API_DATA")
    # An add-on's slug is "<repository id>_<add-on slug>"; only add-ons from
    # Outpost's own repository are sources.
    if [[ "$self" != *_outpost ]]; then
        error "unexpected add-on slug; nothing was imported"
        exit 1
    fi
    prefix="${self%_outpost}"
    if ! api GET /addons; then
        error "could not list installed add-ons: ${API_ERROR}"
        exit 1
    fi
    installed="$API_DATA"
    if [ "$MODE" = "import" ]; then
        sweep || true
        sweep_later
    fi

    for kind in "${todo[@]}"; do
        short="${kind}_terminal"
        slug="${prefix}_${short}"
        if ! jq -e --arg slug "$slug" '[.addons[]?.slug] | index($slug)' <<< "$installed" >/dev/null; then
            info "${short}: not installed from this repository, nothing to import"
            [ "$DRY_RUN" = "true" ] || record_run "$short" "$(jq -nc --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{at: $at, absent: true}')"
            continue
        fi
        any=true
        if [ "$kind" = "claude" ]; then
            # The retention the imported transcripts meet. Outpost's start
            # applies claude_history_retention_days before this runs.
            claude_retention_in_force || CLAUDE_RETENTION_DAYS=""
            case "$CLAUDE_RETENTION_SOURCE" in
                default) RETENTION_FROM="Claude Code's default" ;;
                *) RETENTION_FROM="cleanupPeriodDays in ${CLAUDE_RETENTION_SOURCE}" ;;
            esac
        fi
        import_one "$kind" "$slug" "$short" \
            "$(jq -r --arg slug "$slug" '[.addons[]? | select(.slug == $slug) | .state][0] // empty' <<< "$installed")" \
            || failed=true
    done

    if [ "$failed" = "true" ]; then
        [ "$MODE" = "startup" ] && warn "the import tries again at the next start"
        exit 1
    fi
    [ "$any" = "true" ] && [ "$DRY_RUN" != "true" ] \
        && info "done. Signing in is not carried over: sign Claude Code and Codex in from T3 Code"
    exit 0
}

main
