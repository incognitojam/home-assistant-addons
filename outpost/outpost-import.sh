#!/usr/bin/with-contenv bashio
# shellcheck shell=bash
#
# outpost-import: bring agent memory and session history over from this
# repository's Claude Code (claude_terminal) and Codex (codex_terminal)
# terminal add-ons, without touching them.
#
# For each source add-on installed from the same repository as Outpost, it
# asks the Supervisor for an unencrypted partial backup of just that add-on,
# in local storage, streams the backup's download through
# /opt/outpost/import-archive.py, which keeps only an allowlist, and deletes
# the backup again on every path. Nothing passes through /config, /share or
# /backup inside this add-on, and the archive is never stored here.
#
#   outpost-import [--dry-run] [--only claude|codex]
#   outpost-import --startup     (run by the add-on when the option is on)
#
# --dry-run still makes (and deletes) the backup, since that is the only way
# to read the source, but writes nothing and reports what it would import.
# --startup skips sources already imported, as recorded in
# /data/outpost/imports.json; a manual run always looks again (merging is
# idempotent) and records its result too.

set -o pipefail

readonly SUPERVISOR="${SUPERVISOR_URL:-http://supervisor}"
readonly STATE_DIR=/data/outpost
readonly RECORD="${STATE_DIR}/imports.json"
readonly HOME_DIR=/data/home
readonly ARCHIVE_READER=/opt/outpost/import-archive.py
# Temporary backups are named with this prefix, so leftovers from an
# interrupted run (the add-on stopped mid-import) are recognised and deleted.
readonly BACKUP_PREFIX="outpost-import-tmp-"
# Keep this much free in /data while writing imported files (the override is
# for tests).
readonly RESERVE_BYTES="${OUTPOST_IMPORT_RESERVE_BYTES:-$((256 * 1024 * 1024))}"

DRY_RUN=false
STARTUP=false
ONLY=""

usage() {
    echo "Usage: outpost-import [--dry-run] [--only claude|codex]" >&2
}

while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN=true ;;
        --startup) STARTUP=true ;;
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
info() { bashio::log.info "${log_prefix}: $*"; }
warn() { bashio::log.warning "${log_prefix}: $*"; }
error() { bashio::log.error "${log_prefix}: $*"; }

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
        return 1
    fi
    API_DATA=$(jq -c '.data // {}' <<< "$response")
}

# Delete temporary backups this command made, by name. With an argument,
# only that one; without, every leftover.
delete_backups_named() {
    local name="${1:-}" backups slug
    api GET /backups || { warn "could not list backups to clean up: ${API_ERROR}"; return 1; }
    backups="$API_DATA"
    while IFS= read -r slug; do
        [ -n "$slug" ] || continue
        if api DELETE "/backups/${slug}"; then
            info "deleted temporary backup ${slug}"
        else
            warn "could not delete temporary backup ${slug}: ${API_ERROR}. Delete it in Settings → System → Backups"
        fi
    done < <(jq -r --arg prefix "$BACKUP_PREFIX" --arg name "$name" \
        '.backups[] | select(if $name == "" then (.name | startswith($prefix)) else .name == $name end) | .slug' <<< "$backups")
}

record_import() {
    local source="$1" summary="$2" tmp
    [ "$DRY_RUN" = "true" ] && return 0
    tmp=$(mktemp "${RECORD}.XXXXXX") || return 0
    if ! jq --arg source "$source" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson summary "$summary" \
        '.[$source] = {at: $at, files: $summary.files, new: $summary.new, renamed: $summary.renamed}' \
        "$RECORD" > "$tmp" 2>/dev/null; then
        jq -n --arg source "$source" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson summary "$summary" \
            '{($source): {at: $at, files: $summary.files, new: $summary.new, renamed: $summary.renamed}}' > "$tmp"
    fi
    mv "$tmp" "$RECORD" || rm -f "$tmp"
}

human_size() {
    numfmt --to=iec --suffix=B "${1:-0}" 2>/dev/null || echo "${1:-0} bytes"
}

# Import from one source add-on. Runs in a subshell, so its EXIT trap deletes
# the backup and the staging directory however it ends.
import_one() (
    local kind="$1" slug="$2" short="$3"
    local name stage="" backup="" created backup_info protected size status summary errfile
    name="${BACKUP_PREFIX}${short}-$(head -c 6 /dev/urandom | od -An -tx1 | tr -d ' \n')"

    # shellcheck disable=SC2329 # run by the EXIT trap
    cleanup() {
        if [ -n "$backup" ]; then
            if api DELETE "/backups/${backup}"; then
                info "deleted the temporary backup of ${slug}"
            else
                warn "could not delete the temporary backup ${backup} of ${slug}: ${API_ERROR}. It is deleted at the next import, or delete it in Settings → System → Backups"
            fi
        elif [ -n "$name" ]; then
            # The request may have created a backup after all (a timeout).
            delete_backups_named "$name" >/dev/null 2>&1 || true
        fi
        [ -n "$stage" ] && rm -rf "$stage"
        [ -n "${errfile:-}" ] && rm -f "$errfile"
    }
    trap cleanup EXIT
    trap 'exit 130' INT TERM

    local free
    free=$(df -B1 --output=avail /data | tail -n 1 | tr -d ' ')
    if [ "${free:-0}" -lt "$RESERVE_BYTES" ]; then
        error "only $(human_size "$free") free in /data; at least $(human_size "$RESERVE_BYTES") is needed. Nothing was backed up"
        exit 4
    fi

    info "asking the Supervisor for a partial backup of ${slug} only (unencrypted, local storage). The add-on keeps running; this can take a few minutes"
    if ! api POST /backups/new/partial \
        "$(jq -nc --arg name "$name" --arg slug "$slug" \
            '{name: $name, addons: [$slug], homeassistant: false, compressed: true, location: null}')" 3600; then
        error "the Supervisor did not create the backup of ${slug}: ${API_ERROR}"
        exit 1
    fi
    created="$API_DATA"
    backup=$(jq -r '.slug // empty' <<< "$created")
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

    status=0
    summary=$(curl -sS -f -m 3600 -H @- "${SUPERVISOR}/backups/${backup}/download" \
        2>/dev/null <<< "Authorization: Bearer ${SUPERVISOR_TOKEN:-}" \
        | python3 -I "$ARCHIVE_READER" "${reader_args[@]}" 2>"$errfile") || status=$?
    if [ "$status" -ne 0 ]; then
        case "$status" in
            3) error "the backup of ${slug} is encrypted, so it can't be read; nothing was imported" ;;
            4) error "not enough free space in /data to import from ${slug} (keeping $(human_size "$RESERVE_BYTES") free); the files read so far were discarded" ;;
            *) error "could not import from ${slug}: $(head -c 200 "$errfile" | tr -d '\n')" ;;
        esac
        exit "$status"
    fi

    report "$kind" "$slug" "$summary"
    record_import "$short" "$summary"
)

report() {
    local kind="$1" slug="$2" summary="$3" files new identical renamed blocked rejected withheld bytes memory renamed_memory
    files=$(jq -r .files <<< "$summary")
    new=$(jq -r .new <<< "$summary")
    identical=$(jq -r .identical <<< "$summary")
    renamed=$(jq -r .renamed <<< "$summary")
    blocked=$(jq -r .blocked <<< "$summary")
    rejected=$(jq -r .rejected <<< "$summary")
    withheld=$(jq -r .withheld <<< "$summary")
    bytes=$(jq -r .bytes <<< "$summary")
    memory=$(jq -r '.memory | join(", ")' <<< "$summary")
    renamed_memory=$(jq -r '.renamed_memory | join(", ")' <<< "$summary")

    local suffix=".from-${slug#*_}" verb="imported" were="were"
    [ "$DRY_RUN" = "true" ] && verb="would import" && were="would be"
    if [ "$files" -eq 0 ]; then
        info "${slug}: nothing to import (no session history or memory for /config)"
    else
        info "${slug}: ${verb} ${new} new file(s) and ${renamed} renamed copie(s), $(human_size "$bytes"); ${identical} ${were} already here"
    fi
    if [ "$renamed" -gt 0 ]; then
        info "${slug}: ${renamed} file(s) ${were} saved alongside a different file of the same name, with the suffix ${suffix}"
    fi
    [ -n "$memory" ] && info "${slug}: memory files: ${memory}"
    if [ -n "$renamed_memory" ]; then
        warn "${slug}: memory files that clashed with Outpost's own were saved alongside, not merged: ${renamed_memory}. Ask the agent to merge them"
    fi
    [ "$blocked" -gt 0 ] && warn "${slug}: ${blocked} file(s) could not be placed (a file or link is in the way, or too many copies)"
    [ "$rejected" -gt 0 ] && warn "${slug}: ignored ${rejected} unsafe archive entr(y/ies) (links, devices or paths leaving the folder)"
    [ "$withheld" -gt 0 ] && info "${slug}: left out ${withheld} sign-in or configuration file(s)"
    return 0
}

main() {
    local self prefix installed any=false failed=false
    if ! mkdir -p "$STATE_DIR" || ! chmod 700 "$STATE_DIR"; then
        error "cannot use ${STATE_DIR}"
        exit 1
    fi
    exec 9> "${STATE_DIR}/import.lock"
    if ! flock -n 9; then
        error "another import is running"
        exit 1
    fi
    # Staging directories of an interrupted run.
    rm -rf "${STATE_DIR}"/import-claude_terminal.* "${STATE_DIR}"/import-codex_terminal.* "${STATE_DIR}"/import-error.*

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

    # Leftover temporary backups from an interrupted run.
    delete_backups_named || true

    local kind short slug
    for kind in claude codex; do
        [ -n "$ONLY" ] && [ "$ONLY" != "$kind" ] && continue
        short="${kind}_terminal"
        slug="${prefix}_${short}"
        if ! jq -e --arg slug "$slug" '[.addons[]?.slug] | index($slug)' <<< "$installed" >/dev/null; then
            info "${short}: not installed from this repository, nothing to import"
            continue
        fi
        if [ "$STARTUP" = "true" ] && jq -e --arg s "$short" 'has($s)' "$RECORD" >/dev/null 2>&1; then
            info "${slug}: already imported on $(jq -r --arg s "$short" '.[$s].at' "$RECORD"); run outpost-import to look again"
            continue
        fi
        any=true
        import_one "$kind" "$slug" "$short" || failed=true
    done

    if [ "$failed" = "true" ]; then
        [ "$STARTUP" = "true" ] && warn "the import tries again at the next start"
        exit 1
    fi
    [ "$any" = "true" ] && [ "$DRY_RUN" != "true" ] \
        && info "done. Signing in is not carried over: sign Claude Code and Codex in from T3 Code"
    exit 0
}

main
