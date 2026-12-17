#!/usr/bin/env bash
# jq filters and commands run in the add-on are single-quoted on purpose.
# shellcheck disable=SC2016
#
# Test of the Claude history retention option and of the settings writes at
# start, run on the host with Docker, without a network:
#   IMAGE=local/claude-terminal:test claude-terminal/tests/retention.sh
#
# Part 1 runs run.sh's own start-up functions against settings files in many
# states, reading the option from an environment override or, through
# bashio::config, from a fake Supervisor. Part 2 starts the add-on and runs
# the Claude Code baked into the image, offline with a made-up API key,
# against a /config project holding a transcript whose modification time is
# 60 days old: Claude's start-up cleanup deletes it or keeps it, or doesn't
# run, as the add-on's log line says.
set -euo pipefail

: "${IMAGE:?Set IMAGE to the image to test}"

tests_dir=$(cd "$(dirname "$0")" && pwd)
run_id="claude-retention-test-$$"
containers=()
volumes=()

cleanup() {
    local status=$?
    if (( status != 0 )); then
        for c in "${containers[@]}"; do
            echo "::group::Logs of ${c}"
            docker logs "${c}" 2>&1 | tail -60 || true
            echo "::endgroup::"
        done
    fi
    for c in "${containers[@]}"; do
        docker rm -f "${c}" >/dev/null 2>&1 || true
    done
    for v in "${volumes[@]}"; do
        docker volume rm -f "${v}" >/dev/null 2>&1 || true
    done
    [[ -n "${stub_dir:-}" ]] && rm -rf "${stub_dir}"
    exit "${status}"
}
trap cleanup EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

pass() {
    echo "ok: $*"
}

# new_volume <variable> <suffix>: create a volume, removed at the end, and
# put its name in the variable.
new_volume() {
    local name="${run_id}-$2"
    docker volume create "${name}" >/dev/null
    volumes+=("${name}")
    printf -v "$1" '%s' "${name}"
}

data="" config=""
new_volume data data
new_volume config config
settings=/data/home/.claude/settings.json

# Run a command in a throwaway container on the test's volumes.
in_volumes() {
    docker run --rm --network none --volume "${data}:/data" --volume "${config}:/config" \
        --entrypoint bash "${IMAGE}" -c "$1"
}

# Run run.sh up to init_environment (which applies the retention), then the
# functions in $1, as at the add-on's start, with any extra docker arguments
# (option overrides). PRE runs first in the same container; SUPERVISOR, a
# JSON object of options, starts a fake Supervisor that bashio::config reads
# them from. Output without colours goes to ${out}.
out=""
PRE=":"
SUPERVISOR=""
run_fns() {
    local fns="$1"
    shift
    out="$(docker run --rm --network none --volume "${data}:/data" --volume "${config}:/config" \
        --volume "${tests_dir}:/tests:ro" \
        --env "FNS=${fns}" --env "PRE=${PRE}" --env "FAKE_OPTIONS=${SUPERVISOR}" \
        --env AUTO_UPDATE_CLAUDE=false "$@" \
        --entrypoint bash "${IMAGE}" -c '
        eval "$PRE"
        if [ -n "$FAKE_OPTIONS" ]; then
            python3 -I /tests/fake-supervisor.py 8099 "$FAKE_OPTIONS" &
            export SUPERVISOR_API=http://127.0.0.1:8099 SUPERVISOR_TOKEN=test-token
            for _ in $(seq 1 50); do
                curl -fs "$SUPERVISOR_API/addons/self/options/config" >/dev/null && break
                sleep 0.1
            done
        fi
        sed "\$d" /run.sh > /tmp/run-part.sh
        printf "init_environment\n%s\n" "$FNS" >> /tmp/run-part.sh
        exec bashio /tmp/run-part.sh' 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g')" \
        || fail "the add-on's start-up functions failed: ${out}"
    PRE=":"
    SUPERVISOR=""
}
apply() {
    run_fns "" "$@"
}
apply_both() {
    run_fns configure_permission_mode "$@"
}

out_has() {
    grep -qF -e "$1" <<< "${out}" || fail "expected in the output: $1"$'\n'"${out}"
}

one_line() {
    [[ "$(grep -c 'Claude history:' <<< "${out}")" == "1" ]] || fail "expected exactly one retention line: ${out}"
}

settings_json() {
    in_volumes "cat ${settings}"
}

checksum() {
    in_volumes "sha256sum ${settings} | cut -d ' ' -f1"
}

# --- Part 1: writing the option --------------------------------------------

# 1. No settings file: it is created with the default, and recorded, before
# the add-on first runs Claude (its launcher check).
apply
out_has "Claude history: transcripts are kept for at least 999999 days (effectively forever), from claude_history_retention_days"
one_line
retention_at="$(grep -n 'Claude history:' <<< "${out}" | head -n 1 | cut -d: -f1)"
launcher_at="$(grep -n 'native Claude launcher' <<< "${out}" | head -n 1 | cut -d: -f1)"
[[ -n "${launcher_at}" && "${retention_at}" -lt "${launcher_at}" ]] || fail "the retention was not applied before the launcher check: ${out}"
[[ "$(settings_json | jq -c .)" == '{"cleanupPeriodDays":999999}' ]] || fail "unexpected settings: $(settings_json)"
[[ "$(in_volumes "stat -c %a ${settings}")" == "644" ]] || fail "a new settings file is not 644"
[[ "$(in_volumes 'jq -c . /data/claude-retention.json')" == '{"written":999999}' ]] || fail "the value written was not recorded"
pass "without a settings file, the default 999999 is written and recorded before Claude first runs"

# The option as the Supervisor delivers it, through bashio::config.
SUPERVISOR='{"claude_history_retention_days": 77, "permission_mode": "plan"}'
apply_both
out_has "Claude history: transcripts are kept for at least 77 days, from claude_history_retention_days"
out_has "Setting default permission mode: plan"
[[ "$(settings_json | jq -c .)" == '{"cleanupPeriodDays":77,"permissions":{"defaultMode":"plan"}}' ]] \
    || fail "the options from the Supervisor were not applied: $(settings_json)"
# Supervisor unreachable: the default replaces the add-on's earlier value.
apply
out_has "Claude history: transcripts are kept for at least 999999 days (effectively forever), from claude_history_retention_days"
[[ "$(settings_json | jq .cleanupPeriodDays)" == "999999" ]] || fail "the default did not replace the add-on's earlier value"
# A value outside the range is never written.
SUPERVISOR='{"claude_history_retention_days": 0}'
apply
out_has "ERROR: Claude history: claude_history_retention_days must be a whole number from 1 to 999999; using 999999"
[[ "$(settings_json | jq .cleanupPeriodDays)" == "999999" ]] || fail "an out-of-range option was written"
apply --env CLAUDE_HISTORY_RETENTION_DAYS=1000000
out_has "must be a whole number from 1 to 999999"
apply --env CLAUDE_HISTORY_RETENTION_DAYS=00030
out_has "must be a whole number from 1 to 999999"
[[ "$(settings_json | jq .cleanupPeriodDays)" == "999999" ]] || fail "an invalid option was written"
pass "the option is read through bashio::config from the Supervisor, a changed value replaces the add-on's own, and an unreadable or out-of-range value means the default"

# 2. Other settings are kept, in order, with the file's permissions; the
# option's new value replaces the add-on's old one.
in_volumes "printf '%s\n' '{' '  \"permissions\": {\"defaultMode\": \"auto\", \"allow\": [\"Bash(ha core check)\"]},' '  \"cleanupPeriodDays\": 999999,' '  \"env\": {\"A\": \"1\"},' '  \"model\": \"opus\"' '}' > ${settings} && chmod 640 ${settings}"
apply_both --env CLAUDE_HISTORY_RETENTION_DAYS=45 --env PERMISSION_MODE=auto
out_has "Claude history: transcripts are kept for at least 45 days, from claude_history_retention_days"
[[ "$(settings_json | jq -c .)" == '{"permissions":{"defaultMode":"auto","allow":["Bash(ha core check)"]},"cleanupPeriodDays":45,"env":{"A":"1"},"model":"opus"}' ]] \
    || fail "other settings were not kept as they were: $(settings_json)"
[[ "$(in_volumes "stat -c %a ${settings}")" == "640" ]] || fail "the settings file lost its permissions"
in_volumes 'test -z "$(find /data/home/.claude -maxdepth 1 -name "settings.json.*")"' || fail "a temporary file was left beside the settings"
before="$(checksum)"
apply_both --env CLAUDE_HISTORY_RETENTION_DAYS=45 --env PERMISSION_MODE=auto
[[ "$(checksum)" == "${before}" ]] || fail "unchanged options rewrote the settings file"
# A new permission mode changes only its key, keeping the retention.
apply_both --env CLAUDE_HISTORY_RETENTION_DAYS=45 --env PERMISSION_MODE=acceptEdits
[[ "$(settings_json | jq -c '[.permissions.defaultMode, .cleanupPeriodDays, .permissions.allow[0], .model]')" == '["acceptEdits",45,"Bash(ha core check)","opus"]' ]] \
    || fail "the permission mode write lost another setting: $(settings_json)"
[[ "$(in_volumes "stat -c %a ${settings}")" == "640" ]] || fail "the permission mode write changed the file's permissions"
pass "both writers change only their own key, keep other settings and permissions, and unchanged options write nothing"

# 3. A value set by hand is kept, with a line saying which is in force.
in_volumes "jq '.cleanupPeriodDays = 120' ${settings} > /tmp/s && cat /tmp/s > ${settings}"
before="$(checksum)"
apply_both
out_has "Claude history: transcripts are kept for at least 120 days, from the cleanupPeriodDays set by hand in ${settings}; claude_history_retention_days (999999) is not applied"
one_line
[[ "$(settings_json | jq .cleanupPeriodDays)" == "120" ]] || fail "a hand-set value was overwritten"
# Removing it lets the option apply again.
in_volumes "jq 'del(.cleanupPeriodDays)' ${settings} > /tmp/s && cat /tmp/s > ${settings}"
apply
[[ "$(settings_json | jq .cleanupPeriodDays)" == "999999" ]] || fail "the option did not apply after the hand-set value was removed"
pass "a hand-set cleanupPeriodDays is kept and named in the log; removing it lets the option apply"

# Integer-valued literals, which Claude Code accepts, read as whole numbers.
in_volumes "printf '{\"cleanupPeriodDays\": 30.0}\n' > ${settings}"
before="$(checksum)"
apply --env CLAUDE_HISTORY_RETENTION_DAYS=30
out_has "Claude history: transcripts are kept for at least 30 days, from claude_history_retention_days"
[[ "$(checksum)" == "${before}" ]] || fail "30.0 with the option at 30 was rewritten"
in_volumes "printf '{\"cleanupPeriodDays\": 1e3}\n' > ${settings}"
apply
out_has "Claude history: transcripts are kept for at least 1000 days, from the cleanupPeriodDays set by hand"
pass "integer-valued literals such as 30.0 and 1e3 are read as 30 and 1000"

# 4. Files Claude Code can't read are left as they are, by both writers;
# part 2 shows the real Claude Code pausing its cleanup for these.
untouched() {
    local label="$1" content="$2" expect="$3"
    in_volumes "printf '${content}' > ${settings}"
    before="$(checksum)"
    apply_both
    out_has "${expect}"
    out_has "Claude Code skips deleting old transcripts until that is fixed. The add-on leaves that file as it is"
    out_has "the add-on leaves it as it is, so the permission mode is not applied"
    one_line
    [[ "$(checksum)" == "${before}" ]] || fail "${label}: the file was changed"
}
untouched malformed '{"model": "opus",\n' "Claude history: ${settings} isn't valid JSON"
untouched two-documents '{}\n{}\n' "Claude history: ${settings} isn't valid JSON"
untouched leading-zeros '{"cleanupPeriodDays": 00030}\n' "Claude history: ${settings} isn't valid JSON"
untouched leading-zeros-elsewhere '{"model": "opus", "x": 007}\n' "Claude history: ${settings} isn't valid JSON"
untouched nbsp-around-json '\302\240{"model": "opus"}\n' "Claude history: ${settings} isn't valid JSON"
untouched array '[]\n' "Claude history: ${settings} doesn't hold one JSON object"
in_volumes "printf '{\"cleanupPeriodDays\": 0}\n' > ${settings}"
before="$(checksum)"
apply
out_has "cleanupPeriodDays in ${settings} is 0, which Claude Code rejects"
[[ "$(checksum)" == "${before}" ]] || fail "a rejected hand-set value was changed"
pass "malformed JSON, leading zeros, two documents, non-breaking spaces around JSON and a rejected value are left untouched by both writers"

# Blank files (only whitespace, a byte-order mark or Unicode spaces), which
# Claude reads as no settings, or 0 bytes: the option is written, keeping
# the file's permissions.
blank() {
    local label="$1" content="$2"
    in_volumes "printf '${content}' > ${settings} && chmod 600 ${settings}"
    apply
    out_has "Claude history: transcripts are kept for at least 999999 days (effectively forever), from claude_history_retention_days"
    [[ "$(settings_json | jq -c .)" == '{"cleanupPeriodDays":999999}' ]] || fail "${label}: the option was not written: $(settings_json)"
    [[ "$(in_volumes "stat -c %a ${settings}")" == "600" ]] || fail "${label}: the file lost its permissions"
}
blank whitespace '\n  \n'
blank empty ''
blank bom '\357\273\277'
blank nbsp '\302\240\n'
blank bom-nbsp-ideographic '\357\273\277\302\240\343\200\200 \n'
# A byte-order mark before JSON: Claude reads the JSON, and so does the add-on.
in_volumes "printf '\357\273\277{\"model\": \"opus\"}\n' > ${settings}"
apply_both
[[ "$(settings_json | jq -c .)" == '{"model":"opus","cleanupPeriodDays":999999,"permissions":{"defaultMode":"auto"}}' ]] \
    || fail "a settings file starting with a byte-order mark was not updated: $(settings_json)"
pass "blank files (whitespace, byte-order mark, non-breaking spaces) and empty files get the option with their permissions kept, and a byte-order mark before JSON is read"

# 5. A project setting in /config takes precedence, and the log says so; a
# broken project file is named as the one in the way; an empty one is
# ignored, as Claude ignores it.
in_volumes "printf '{}\n' > ${settings} && mkdir -p /config/.claude && printf '{\"cleanupPeriodDays\": 14}\n' > /config/.claude/settings.json"
apply
out_has "Claude history: transcripts are kept for at least 14 days, from cleanupPeriodDays in /config/.claude/settings.json, which takes precedence over claude_history_retention_days (999999, set in ${settings})"
[[ "$(settings_json | jq .cleanupPeriodDays)" == "999999" ]] || fail "the option was not written under a project setting"
in_volumes "printf '{\"cleanupPeriodDays\": 7}\n' > /config/.claude/settings.local.json"
apply
out_has "from cleanupPeriodDays in /config/.claude/settings.local.json, which takes precedence"
in_volumes "rm /config/.claude/settings.local.json && printf '{\"x\":\n' > /config/.claude/settings.json"
apply
out_has "Claude history: /config/.claude/settings.json isn't valid JSON, so Claude Code skips deleting old transcripts until that file is fixed. claude_history_retention_days (999999) is set in ${settings} and applies once it is"
in_volumes ": > /config/.claude/settings.json"
apply
out_has "Claude history: transcripts are kept for at least 999999 days (effectively forever), from claude_history_retention_days"
in_volumes 'rm -rf /config/.claude'
pass "project settings are reported as the ones in force, a broken project file as the one in the way, and an empty one is ignored"

# 6. A symbolic link to a file: the option is written into that file and
# the link stays, also for a file directly under /.
in_volumes "printf '{\"model\": \"opus\"}\n' > /data/home/elsewhere.json && chmod 600 /data/home/elsewhere.json && rm ${settings} && ln -s /data/home/elsewhere.json ${settings}"
apply_both
out_has "Claude history: transcripts are kept for at least 999999 days (effectively forever), from claude_history_retention_days"
in_volumes "test -L ${settings} && jq -e '.cleanupPeriodDays == 999999 and .model == \"opus\" and .permissions.defaultMode == \"auto\"' /data/home/elsewhere.json >/dev/null && [ \"\$(stat -c %a /data/home/elsewhere.json)\" = 600 ]" \
    || fail "the option was not written through the link, or the link or the file's permissions were changed"
in_volumes "rm ${settings} /data/home/elsewhere.json"
PRE="printf '{\"model\": \"opus\"}\n' > /settings.json && mkdir -p /data/home/.claude && ln -s /settings.json ${settings}"
run_fns 'cat /settings.json; test -L /data/home/.claude/settings.json && echo still-a-link'
if ! grep -q '"cleanupPeriodDays": 999999' <<< "${out}" || ! grep -q still-a-link <<< "${out}"; then
    fail "the option was not written through a link to a file directly under /: ${out}"
fi
in_volumes "rm ${settings}"
pass "a linked settings file gets the option in the file it points at, also directly under /, and the link stays"

# 7. A link to nothing: Claude Code reads it as no settings and applies its
# default of 30 days; nothing is created through it, and the log says so with
# the link's control characters replaced.
in_volumes "ln -s \"\$(printf '/data/home/no\033[31mwhere\n.json')\" ${settings}"
apply_both
out_has "ERROR: Claude history: Claude Code applies its default retention of 30 days and deletes transcripts older than that, because ${settings} is a symbolic link to /data/home/no?[31mwhere?.json, which doesn't exist"
out_has "${settings} is a symbolic link to /data/home/no?[31mwhere?.json, which doesn't exist; the add-on leaves it as it is, so the permission mode is not applied"
in_volumes "test -L ${settings} && [ -z \"\$(find /data/home -name 'no*where*')\" ]" || fail "a file was created through a dangling link"
in_volumes "rm ${settings}"
pass "a dangling link is left alone, and the log says Claude's default of 30 days is in force, without control characters"

# 8. A link to itself is not a missing file: Claude Code can't read it.
in_volumes "ln -s ${settings} ${settings}"
apply_both
out_has "Claude history: ${settings} is a symbolic link loop, so Claude Code skips deleting old transcripts until that is fixed"
in_volumes "test -L ${settings} && [ \"\$(readlink ${settings})\" = ${settings} ]" || fail "a self-referencing link was changed"
in_volumes "rm ${settings}"
pass "a self-referencing link is reported as a loop and left alone"

# 9. CLAUDE_CONFIG_DIR moves the user settings, for both writers.
apply_both --env CLAUDE_CONFIG_DIR=/data/claude-config
out_has "Claude history: transcripts are kept for at least 999999 days (effectively forever), from claude_history_retention_days"
[[ "$(in_volumes 'jq -c . /data/claude-config/settings.json')" == '{"cleanupPeriodDays":999999,"permissions":{"defaultMode":"auto"}}' ]] \
    || fail "CLAUDE_CONFIG_DIR was not used"
pass "the settings under CLAUDE_CONFIG_DIR are used when it is set"

# 10. Valid JSON that fails Claude's own settings checks (a setting of the
# wrong type) also stops Claude's cleanup (part 2); the add-on doesn't check
# Claude's schema, so its line promises no deletion.
in_volumes "rm -rf /data/claude-config && printf '{\"model\": 5}\n' > ${settings}"
apply
out_has "Claude history: transcripts are kept for at least 999999 days (effectively forever), from claude_history_retention_days, set as cleanupPeriodDays in ${settings}. Claude Code deletes nothing at all while one of its settings files has an error"
pass "the log line says Claude Code deletes nothing while a settings file has an error, which the add-on doesn't fully check"

# 11. A file the classifier accepts but jq rejects: one clear line from each
# writer, without jq's own message.
in_volumes "printf '{\"k\": \"\\\\ud800\"}\n' > ${settings}"
before="$(checksum)"
apply_both
out_has "because jq couldn't process ${settings}, so the add-on left it as it is"
out_has "jq couldn't process ${settings}; the add-on leaves it as it is, so the permission mode is not applied"
grep -q 'jq: ' <<< "${out}" && fail "jq's own message reached the log: ${out}"
[[ "$(checksum)" == "${before}" ]] || fail "a file jq rejects was changed"
pass "a file jq can't process is left alone with one clear line per writer and no raw jq output"

# 12. The record of the value written can't be saved: nothing lands inside a
# directory in its place.
in_volumes "rm ${settings} /data/claude-retention.json && mkdir /data/claude-retention.json"
apply
out_has "/data/claude-retention.json isn't a regular file, so the add-on can't record the value it wrote"
apply --env CLAUDE_HISTORY_RETENTION_DAYS=45
in_volumes '[ -z "$(ls -A /data/claude-retention.json)" ] && [ -z "$(find /data -maxdepth 1 -name "claude-retention.json.*")" ]' \
    || fail "files were left in or beside /data/claude-retention.json"
in_volumes "rmdir /data/claude-retention.json && rm ${settings}"
pass "a directory in place of the record is reported and left empty"

# 13. The classifier itself fails (python3 broken): the writers fall back to
# jq, so a missing, empty or valid file still gets both settings, and the log
# says the check failed without claiming a pause or a hand-set value.
broken_python="printf '#!/bin/sh\nexit 1\n' > /usr/local/bin/python3 && chmod +x /usr/local/bin/python3"
PRE="${broken_python}"
apply_both
out_has "Claude history: the add-on couldn't check Claude's settings files (its python3 check failed), so it can't tell which retention Claude Code applies. claude_history_retention_days (999999) is set as cleanupPeriodDays in ${settings}"
out_has "Setting default permission mode: auto"
one_line
for claim in "skips deleting" "set by hand" "couldn't be checked by the add-on" "the permission mode is not applied"; do
    grep -qF "${claim}" <<< "${out}" && fail "with python3 broken, the log claims: ${claim}"$'\n'"${out}"
done
[[ "$(settings_json | jq -c .)" == '{"cleanupPeriodDays":999999,"permissions":{"defaultMode":"auto"}}' ]] \
    || fail "with python3 broken, a missing settings file did not get both settings: $(settings_json)"
in_volumes "printf '{\"model\": \"opus\", \"cleanupPeriodDays\": 999999}\n' > ${settings}"
PRE="${broken_python}"
apply_both --env CLAUDE_HISTORY_RETENTION_DAYS=45
[[ "$(settings_json | jq -c .)" == '{"model":"opus","cleanupPeriodDays":45,"permissions":{"defaultMode":"auto"}}' ]] \
    || fail "with python3 broken, the add-on's own value was not replaced in a valid file: $(settings_json)"
in_volumes "jq '.cleanupPeriodDays = 120' ${settings} > /tmp/s && cat /tmp/s > ${settings}"
PRE="${broken_python}"
apply
out_has "claude_history_retention_days (999999) is not applied: ${settings} has cleanupPeriodDays 120, which the add-on didn't write"
[[ "$(settings_json | jq .cleanupPeriodDays)" == "120" ]] || fail "with python3 broken, a value the add-on didn't write was replaced"
in_volumes "printf '{\"model\": \"opus\",\n' > ${settings}"
before="$(checksum)"
PRE="${broken_python}"
apply_both
out_has "is not applied: the add-on leaves ${settings} as it is, because jq can't read it as one JSON object either"
out_has "${settings} couldn't be checked (the add-on's python3 check failed) and isn't one JSON object jq can read; the add-on leaves it as it is, so the permission mode is not applied"
grep -qF "skips deleting" <<< "${out}" && fail "with python3 broken, the log claims a pause: ${out}"
[[ "$(checksum)" == "${before}" ]] || fail "with python3 broken, a malformed file was changed"
in_volumes "rm ${settings}"
pass "with the classifier broken, both settings are still written to a missing or valid file, other values and malformed files are kept, and the log says the check failed"

# --- Part 2: the Claude Code in the image ----------------------------------

old_session=0b2f9c1e-1111-4222-8333-944455556666
new_session=7c1d2e3f-2222-4333-8444-a55566667777
project=/data/home/.claude/projects/-config

# start_scenario <label> <seed commands> [docker args]: start the add-on on
# a fresh /data and /config holding an old and a recent session and memory,
# after running the seed commands (settings files).
start_scenario() {
    local label="$1" seed="$2" vol cfg name
    shift 2
    new_volume vol "data-${label}"
    new_volume cfg "config-${label}"
    docker run --rm --network none --volume "${vol}:/data" --volume "${cfg}:/config" \
        --entrypoint bash "${IMAGE}" -c "
        set -e
        mkdir -p /data/home/.claude ${project}/memory ${project}/${old_session}/subagents ${project}/${old_session}/tool-results
        line() { printf '{\"type\":\"user\",\"sessionId\":\"%s\",\"cwd\":\"/config\",\"message\":{\"role\":\"user\",\"content\":\"hello\"},\"timestamp\":\"%s\"}\n' \"\$1\" \"\$2\"; }
        line ${old_session} 2026-01-01T00:00:00Z > ${project}/${old_session}.jsonl
        line ${old_session} 2026-01-01T00:00:00Z > ${project}/${old_session}/subagents/agent-a1.jsonl
        echo 'tool output' > ${project}/${old_session}/tool-results/toolu_01.txt
        line ${new_session} 2026-01-01T00:00:00Z > ${project}/${new_session}.jsonl
        echo '- [Lights](lights.md)' > ${project}/memory/MEMORY.md
        echo 'Living room scenes' > ${project}/memory/lights.md
        old=\$(date -d @\$(( \$(date +%s) - 60 * 86400 )) +%Y%m%d%H%M)
        find ${project} -exec touch -h -t \"\$old\" {} +
        touch ${project}/${new_session}.jsonl
        ${seed}
    "
    name="${run_id}-${label}"
    containers+=("${name}")
    docker run --detach --name "${name}" --network none \
        --env INGRESS_ONLY=false --env AUTO_UPDATE_CLAUDE=false \
        --volume "${vol}:/data" --volume "${cfg}:/config" "$@" "${IMAGE}" >/dev/null
}

addon() {
    printf '%s-%s\n' "${run_id}" "$1"
}

scenario_log() {
    docker logs "$(addon "$1")" 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g'
}

# Wait for the add-on to serve its terminal, check the retention was applied
# before anything ran Claude, then start Claude in /config through the
# add-on's launcher, offline with a made-up key. It can't reach Anthropic,
# but it runs its start-up cleanup first.
run_claude() {
    local label="$1" name log retention_at launcher_at terminal_at
    name="$(addon "${label}")"
    for _ in $(seq 1 90); do
        grep -q 'Starting web terminal' <<< "$(scenario_log "${label}")" && break
        sleep 1
    done
    log="$(scenario_log "${label}")"
    grep -q 'Starting web terminal' <<< "${log}" || fail "${label}: the add-on did not start"
    retention_at="$(grep -n 'Claude history:' <<< "${log}" | head -n 1 | cut -d: -f1)"
    launcher_at="$(grep -n 'native Claude launcher' <<< "${log}" | head -n 1 | cut -d: -f1)"
    terminal_at="$(grep -n 'Starting web terminal' <<< "${log}" | head -n 1 | cut -d: -f1)"
    [[ -n "${retention_at}" && -n "${launcher_at}" && "${retention_at}" -lt "${launcher_at}" && "${retention_at}" -lt "${terminal_at}" ]] \
        || fail "${label}: the retention was not applied before Claude could start"
    has_marker "${label}" && fail "${label}: Claude's cleanup ran before the test started Claude"
    docker exec --detach --workdir /config --env HOME=/data/home --env ANTHROPIC_API_KEY=sk-ant-api03-ci-not-a-real-key \
        "${name}" bash -c '/data/home/.local/bin/claude -p "Say hello" >/dev/null 2>&1'
}

has_marker() {
    docker exec "$(addon "$1")" test -e /data/home/.claude/.last-cleanup
}

# Wait until Claude has run its cleanup (its marker) everywhere it should,
# then long enough that it would have run where the log says it is paused.
# Offline, Claude has run it about 40 seconds after starting.
wait_cleanups() {
    local started=$SECONDS s label expect waiting
    while (( SECONDS - started < 150 )); do
        waiting=false
        for s in "${scenarios[@]}"; do
            IFS='|' read -r label _ expect _ <<< "${s}"
            if [[ "${expect}" == "yes" ]] && ! has_marker "${label}"; then
                waiting=true
            fi
        done
        [[ "${waiting}" == "false" ]] && (( SECONDS - started >= 75 )) && break
        sleep 2
    done
    sleep 3
    for s in "${scenarios[@]}"; do
        IFS='|' read -r label _ expect _ <<< "${s}"
        if [[ "${expect}" == "yes" ]]; then
            has_marker "${label}" || fail "${label}: Claude did not run its cleanup (no .last-cleanup)"
        else
            has_marker "${label}" && fail "${label}: Claude ran its cleanup, though the log says it is paused"
        fi
    done
    return 0
}

log_has() {
    local log
    log="$(scenario_log "$1")"
    grep -qF -e "$2" <<< "${log}" || fail "$1: expected in the add-on's log: $2"$'\n'"$(grep 'Claude history:' <<< "${log}")"
}

exists() {
    docker exec "$(addon "$1")" test -e "$2"
}

old_gone() {
    exists "$1" "${project}/${old_session}.jsonl" && fail "$1: the 60-day-old transcript was not deleted"
    exists "$1" "${project}/${old_session}/subagents/agent-a1.jsonl" && fail "$1: the old session's subagent transcript was not deleted"
    exists "$1" "${project}/${new_session}.jsonl" || fail "$1: the recent transcript was deleted"
    exists "$1" "${project}/memory/lights.md" || fail "$1: an old memory file was deleted"
    return 0
}

old_kept() {
    exists "$1" "${project}/${old_session}.jsonl" || fail "$1: the 60-day-old transcript was deleted"
    exists "$1" "${project}/${old_session}/subagents/agent-a1.jsonl" || fail "$1: the old subagent transcript was deleted"
    exists "$1" "${project}/${old_session}/tool-results/toolu_01.txt" || fail "$1: the old tool result was deleted"
    exists "$1" "${project}/memory/lights.md" || fail "$1: an old memory file was deleted"
    return 0
}

claude_version="$(docker run --rm --network none --entrypoint bash "${IMAGE}" -c '/root/.local/bin/claude --version')"
echo "Claude Code in the image: ${claude_version}"

# A python3 that always fails, to stand in for a broken classifier.
stub_dir="$(mktemp -d)"
printf '#!/bin/sh\nexit 1\n' > "${stub_dir}/python3"
chmod 755 "${stub_dir}/python3"

# label|seed|expect cleanup|docker args. Run side by side: Claude's offline
# cleanup takes a while to start.
scenarios=(
    "short|:|yes|--env CLAUDE_HISTORY_RETENTION_DAYS=30"
    "default|:|yes|"
    "handset|printf '{\"cleanupPeriodDays\": 30}\\n' > ${settings}|yes|"
    "bom|printf '\\357\\273\\277\\302\\240\\n' > ${settings}|yes|"
    "dangling|ln -s /data/home/nowhere.json ${settings}|yes|"
    "malformed|printf '{\"model\": \"opus\",\\n' > ${settings}|no|--env CLAUDE_HISTORY_RETENTION_DAYS=30"
    "zeros|printf '{\"cleanupPeriodDays\": 00030}\\n' > ${settings}|no|"
    "loop|ln -s ${settings} ${settings}|no|"
    "project|mkdir -p /config/.claude && printf '{\"x\":\\n' > /config/.claude/settings.json|no|--env CLAUDE_HISTORY_RETENTION_DAYS=30"
    "schema|mkdir -p /config/.claude && printf '{\"model\": 5}\\n' > /config/.claude/settings.json|no|--env CLAUDE_HISTORY_RETENTION_DAYS=30"
    "nopython|:|yes|--mount type=bind,src=${stub_dir}/python3,dst=/usr/local/bin/python3,readonly"
)
for s in "${scenarios[@]}"; do
    IFS='|' read -r label seed _ args <<< "${s}"
    # shellcheck disable=SC2086 # args holds separate docker arguments
    start_scenario "${label}" "${seed}" ${args}
done
for s in "${scenarios[@]}"; do
    IFS='|' read -r label _ _ _ <<< "${s}"
    run_claude "${label}"
done
malformed_sum="$(docker exec "$(addon malformed)" sha256sum "${settings}")"
wait_cleanups

log_has short "Claude history: transcripts are kept for at least 30 days, from claude_history_retention_days"
old_gone short
pass "with a 30-day retention, Claude deletes the 60-day-old transcript and its session folder, and keeps memory"

log_has default "Claude history: transcripts are kept for at least 999999 days (effectively forever), from claude_history_retention_days"
old_kept default
pass "with the default retention, Claude ran its cleanup and kept the 60-day-old transcript"

log_has handset "Claude history: transcripts are kept for at least 30 days, from the cleanupPeriodDays set by hand in ${settings}"
old_gone handset
pass "a hand-set 30 days is kept by the add-on, and Claude applies it"

log_has bom "Claude history: transcripts are kept for at least 999999 days (effectively forever), from claude_history_retention_days"
old_kept bom
pass "a settings file of only a byte-order mark and a non-breaking space gets the option, and Claude keeps the old transcript"

log_has dangling "Claude Code applies its default retention of 30 days and deletes transcripts older than that"
old_gone dangling
pass "with a dangling settings link, the log says 30 days, and Claude deletes at 30 days"

log_has malformed "Claude history: ${settings} isn't valid JSON, so Claude Code skips deleting old transcripts until that is fixed"
old_kept malformed
[[ "$(docker exec "$(addon malformed)" sha256sum "${settings}")" == "${malformed_sum}" ]] || fail "malformed: the settings file was changed"
pass "with a malformed user settings file, the log says the cleanup is paused, Claude skips it, and the file is untouched"

log_has zeros "Claude history: ${settings} isn't valid JSON, so Claude Code skips deleting old transcripts"
old_kept zeros
pass "with cleanupPeriodDays 00030, the log says the cleanup is paused, and Claude skips it"

log_has loop "Claude history: ${settings} is a symbolic link loop, so Claude Code skips deleting old transcripts"
old_kept loop
pass "with a self-referencing settings link, the log says the cleanup is paused, and Claude skips it"

log_has project "Claude history: /config/.claude/settings.json isn't valid JSON, so Claude Code skips deleting old transcripts until that file is fixed"
old_kept project
pass "with a malformed project settings file, the log says the cleanup is paused, and Claude skips it"

log_has schema "Claude Code deletes nothing at all while one of its settings files has an error"
old_kept schema
pass "with a valid JSON project file holding a setting of the wrong type, Claude skips its cleanup, and the log promises no deletion"

log_has nopython "Claude history: the add-on couldn't check Claude's settings files (its python3 check failed)"
old_kept nopython
pass "with the classifier broken, the option is still written, and Claude ran its cleanup and kept the old transcript"

echo "All retention checks passed (${claude_version})"
