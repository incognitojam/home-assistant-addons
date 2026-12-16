#!/usr/bin/env bash
# jq filters and commands run in the add-on are single-quoted on purpose.
# shellcheck disable=SC2016
#
# Test of the Claude history retention option, run on the host with Docker:
#   IMAGE=local/outpost:test outpost/tests/retention.sh
#
# Part 1 runs run.sh's own configure_claude_retention (without the server)
# against settings files in many states. Part 2 installs the real Claude Code
# the way T3 Code's Set up button does (Anthropic's installer, into
# /data/home/.local), starts the add-on and runs Claude in it without a
# network or sign-in, against a /config project holding a transcript whose
# modification time is 60 days old: with a retention of 30 days Claude's
# cleanup deletes it, with the default it stays. Part 2 needs the internet to
# install Claude (CLAUDE_VERSION picks a version; default the latest) and is
# skipped with SKIP_REAL_CLAUDE=1.
set -euo pipefail

: "${IMAGE:?Set IMAGE to the image to test}"

run_id="outpost-retention-test-$$"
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

data="" config="" claude_home=""
new_volume data data
new_volume config config
settings=/data/home/.claude/settings.json

# Run a command in a throwaway container on the test's volumes.
in_volumes() {
    docker run --rm --volume "${data}:/data" --volume "${config}:/config" --entrypoint bash "${IMAGE}" -c "$1"
}

# Run run.sh's init_environment and configure_claude_retention, as at the
# add-on's start, with any extra docker arguments (option overrides). Output
# without colours goes to ${out}.
out=""
apply() {
    out="$(docker run --rm --volume "${data}:/data" --volume "${config}:/config" "$@" --entrypoint bash "${IMAGE}" -c '
        sed "s/^main \"\$@\"\$/init_environment >\/dev\/null; configure_claude_retention/" /run.sh > /tmp/retention.sh
        exec bashio /tmp/retention.sh' 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g')"
}

out_has() {
    grep -qF -e "$1" <<< "${out}" || fail "expected in the output: $1"$'\n'"${out}"
}

settings_json() {
    in_volumes "cat ${settings}"
}

checksum() {
    in_volumes "sha256sum ${settings} | cut -d ' ' -f1"
}

# --- Part 1: writing the option --------------------------------------------

# 1. No settings file: it is created with the default, and recorded.
apply
out_has "Claude history: transcripts are kept for 999999 days (effectively forever), from claude_history_retention_days"
[[ "$(settings_json | jq -c .)" == '{"cleanupPeriodDays":999999}' ]] || fail "unexpected settings: $(settings_json)"
[[ "$(in_volumes 'jq -c . /data/outpost/claude-retention.json')" == '{"written":999999}' ]] || fail "the value written was not recorded"
pass "without a settings file, the default 999999 is written and recorded"

# 2. Other settings are kept, in order, with the file's permissions; the
# option's new value replaces the add-on's old one.
in_volumes "printf '%s\n' '{' '  \"permissions\": {\"defaultMode\": \"auto\", \"allow\": [\"Bash(ha core check)\"]},' '  \"cleanupPeriodDays\": 999999,' '  \"env\": {\"A\": \"1\"},' '  \"model\": \"opus\"' '}' > ${settings} && chmod 600 ${settings}"
apply --env CLAUDE_HISTORY_RETENTION_DAYS=45
out_has "Claude history: transcripts are kept for 45 days, from claude_history_retention_days"
[[ "$(settings_json | jq -c .)" == '{"permissions":{"defaultMode":"auto","allow":["Bash(ha core check)"]},"cleanupPeriodDays":45,"env":{"A":"1"},"model":"opus"}' ]] \
    || fail "other settings were not kept as they were: $(settings_json)"
[[ "$(in_volumes "stat -c %a ${settings}")" == "600" ]] || fail "the settings file lost its permissions"
in_volumes 'test -z "$(find /data/home/.claude -maxdepth 1 -name "settings.json.*")"' || fail "a temporary file was left beside the settings"
before="$(checksum)"
apply --env CLAUDE_HISTORY_RETENTION_DAYS=45
[[ "$(checksum)" == "${before}" ]] || fail "an unchanged option rewrote the settings file"
pass "a changed option replaces the add-on's value, keeps other settings and permissions, and an unchanged one writes nothing"

# 3. A value set by hand is kept, with a line saying which is in force.
in_volumes "jq '.cleanupPeriodDays = 120' ${settings} > /tmp/s && cat /tmp/s > ${settings}"
before="$(checksum)"
apply
out_has "Claude history: transcripts are kept for 120 days, from the cleanupPeriodDays set by hand in ${settings}; claude_history_retention_days (999999) is not applied"
[[ "$(checksum)" == "${before}" ]] || fail "a hand-set value was overwritten"
[[ "$(grep -c 'Claude history:' <<< "${out}")" == "1" ]] || fail "expected one retention line: ${out}"
# Removing it lets the option apply again.
in_volumes "jq 'del(.cleanupPeriodDays)' ${settings} > /tmp/s && cat /tmp/s > ${settings}"
apply
[[ "$(settings_json | jq .cleanupPeriodDays)" == "999999" ]] || fail "the option did not apply after the hand-set value was removed"
pass "a hand-set cleanupPeriodDays is kept and named in the log; removing it lets the option apply"

# 4. A malformed settings file, and a value Claude rejects, are left as they
# are; the log says Claude's cleanup is paused.
in_volumes "printf '{\"model\": \"opus\",\n' > ${settings}"
before="$(checksum)"
apply
out_has "Claude history: ${settings} can't be read as JSON, so Claude Code skips deleting old transcripts until that is fixed, and the add-on leaves the file untouched"
[[ "$(checksum)" == "${before}" ]] || fail "a malformed settings file was changed"
in_volumes "printf '{\"cleanupPeriodDays\": 0}\n' > ${settings}"
before="$(checksum)"
apply
out_has "cleanupPeriodDays in ${settings} is 0, which Claude Code rejects"
[[ "$(checksum)" == "${before}" ]] || fail "a rejected hand-set value was changed"
pass "a malformed settings file and a rejected value are left untouched, with a clear line"

# 5. A project setting in /config takes precedence, and the log says so.
in_volumes "printf '{}\n' > ${settings} && mkdir -p /config/.claude && printf '{\"cleanupPeriodDays\": 14}\n' > /config/.claude/settings.json"
apply
out_has "Claude history: transcripts are kept for 14 days, from cleanupPeriodDays in /config/.claude/settings.json, which takes precedence over claude_history_retention_days (999999)"
[[ "$(settings_json | jq .cleanupPeriodDays)" == "999999" ]] || fail "the option was not written under a project setting"
in_volumes 'rm -rf /config/.claude'
pass "a cleanupPeriodDays in /config's project settings is reported as the one in force"

# 6. A symbolic link is not replaced.
in_volumes "printf '{}\n' > /data/home/elsewhere.json && rm ${settings} && ln -s /data/home/elsewhere.json ${settings}"
apply
out_has "is a symbolic link, so the add-on leaves it alone"
in_volumes "test -L ${settings} && [ \"\$(cat /data/home/elsewhere.json)\" = '{}' ]" || fail "a linked settings file was replaced or changed"
in_volumes "rm ${settings} /data/home/elsewhere.json"
pass "a settings file that is a symbolic link is left alone"

# --- Part 2: the real Claude Code ------------------------------------------

if [[ "${SKIP_REAL_CLAUDE:-}" == "1" ]]; then
    echo "skipped: the real Claude Code part (SKIP_REAL_CLAUDE=1)"
    echo "All retention checks passed"
    exit 0
fi

# Install Claude Code once, as T3 Code's Set up button does.
new_volume claude_home claude
installed=false
for attempt in 1 2 3; do
    if docker run --rm --volume "${claude_home}:/data" --entrypoint bash "${IMAGE}" -c "
        export HOME=/data/home
        mkdir -p \$HOME
        curl -fsSL https://claude.ai/install.sh | bash -s ${CLAUDE_VERSION:-} >/dev/null
        \$HOME/.local/bin/claude --version"; then
        installed=true
        break
    fi
    echo "Claude Code install attempt ${attempt} failed" >&2
    sleep 10
done
[[ "${installed}" == "true" ]] || fail "could not install Claude Code with https://claude.ai/install.sh"

old_session=0b2f9c1e-1111-4222-8333-944455556666
new_session=7c1d2e3f-2222-4333-8444-a55566667777
project=/data/home/.claude/projects/-config

# Start the add-on, without a network, on a fresh /data holding the installed
# Claude Code and a /config project with an old and a recent session, then
# run Claude in /config. $1 is a label, the rest extra docker arguments.
addon=""
run_claude_scenario() {
    local label="$1" vol cfg
    shift
    new_volume vol "data-${label}"
    new_volume cfg "config-${label}"
    docker run --rm --volume "${claude_home}:/src:ro" --volume "${vol}:/data" --entrypoint bash "${IMAGE}" -c "
        set -e
        mkdir -p /data/home ${project}/memory ${project}/${old_session}/subagents ${project}/${old_session}/tool-results
        cp -a /src/home/.local /data/home/
        line() { printf '{\"type\":\"user\",\"sessionId\":\"%s\",\"cwd\":\"/config\",\"message\":{\"role\":\"user\",\"content\":\"hello\"},\"timestamp\":\"%s\"}\n' \"\$1\" \"\$2\"; }
        line ${old_session} 2026-01-01T00:00:00Z > ${project}/${old_session}.jsonl
        line ${old_session} 2026-01-01T00:00:00Z > ${project}/${old_session}/subagents/agent-a1.jsonl
        echo 'tool output' > ${project}/${old_session}/tool-results/toolu_01.txt
        line ${new_session} 2026-01-01T00:00:00Z > ${project}/${new_session}.jsonl
        echo '- [Lights](lights.md)' > ${project}/memory/MEMORY.md
        echo 'Living room scenes' > ${project}/memory/lights.md
        old=\$(date -d '60 days ago' +%Y%m%d%H%M)
        find ${project} -exec touch -h -t \"\$old\" {} +
        touch ${project}/${new_session}.jsonl
    "
    addon="${run_id}-${label}"
    containers+=("${addon}")
    docker run --detach --name "${addon}" --network none \
        --volume "${vol}:/data" --volume "${cfg}:/config" "$@" "${IMAGE}" >/dev/null
    for _ in $(seq 1 90); do
        grep -q 'Listening on http' <<< "$(docker logs "${addon}" 2>&1)" && break
        sleep 1
    done
    grep -q 'Listening on http' <<< "$(docker logs "${addon}" 2>&1)" || fail "${label}: the add-on did not start"
    local log
    log="$(docker logs "${addon}" 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g')"
    local retention_line server_line
    retention_line="$(grep -n 'Claude history:' <<< "${log}" | head -n 1 | cut -d: -f1)"
    server_line="$(grep -n 'Starting T3 Code' <<< "${log}" | head -n 1 | cut -d: -f1)"
    [[ -n "${retention_line}" && -n "${server_line}" && "${retention_line}" -lt "${server_line}" ]] \
        || fail "${label}: the retention was not applied before the server started"
    grep -q 'Agents: Claude Code' <<< "${log}" && fail "${label}: an installed Claude Code was reported as missing"
    grep -qF 'Agents: Codex is not installed yet' <<< "${log}" || fail "${label}: a missing Codex was not reported"
    # Whether T3 Code's own start of Claude (its provider probe) already ran
    # the cleanup, for the record.
    sleep 5
    if docker exec "${addon}" test -e /data/home/.claude/.last-cleanup; then
        echo "note: ${label}: Claude's cleanup had already run when the server started"
    fi
    # No network and a made-up API key: Claude can't reach Anthropic, but it
    # runs its start-up cleanup before that.
    docker exec --workdir /config --env HOME=/data/home --env ANTHROPIC_API_KEY=sk-ant-api03-ci-not-a-real-key \
        "${addon}" bash -c 'PATH="$PATH:/data/home/.local/bin"; claude --version; timeout 60 claude -p "Say hello" >/dev/null 2>&1 || true'
    for _ in $(seq 1 30); do
        docker exec "${addon}" test -e /data/home/.claude/.last-cleanup && break
        sleep 1
    done
    docker exec "${addon}" test -e /data/home/.claude/.last-cleanup || fail "${label}: Claude did not run its cleanup (no .last-cleanup)"
    echo "${log}" | grep 'Claude history:'
}

exists() {
    docker exec "${addon}" test -e "$1"
}

run_claude_scenario short --env CLAUDE_HISTORY_RETENTION_DAYS=30
exists "${project}/${old_session}.jsonl" && fail "with a 30-day retention, the 60-day-old transcript was not deleted"
exists "${project}/${old_session}/subagents/agent-a1.jsonl" && fail "with a 30-day retention, the old session's subagent transcript was not deleted"
exists "${project}/${new_session}.jsonl" || fail "with a 30-day retention, the recent transcript was deleted"
exists "${project}/memory/lights.md" || fail "an old memory file was deleted"
pass "with a 30-day retention, the real Claude Code deletes the 60-day-old transcript and its session folder, and keeps memory"

run_claude_scenario default
exists "${project}/${old_session}.jsonl" || fail "with the default retention, the 60-day-old transcript was deleted"
exists "${project}/${old_session}/subagents/agent-a1.jsonl" || fail "with the default retention, the old subagent transcript was deleted"
exists "${project}/${old_session}/tool-results/toolu_01.txt" || fail "with the default retention, the old tool result was deleted"
exists "${project}/memory/lights.md" || fail "with the default retention, an old memory file was deleted"
pass "with the default retention, the real Claude Code ran its cleanup and kept the 60-day-old transcript"

echo "All retention checks passed"
