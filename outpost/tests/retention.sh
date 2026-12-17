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

# Run run.sh's init_environment and then the functions in $1, as at the
# add-on's start, with any extra docker arguments (option overrides). Output
# without colours goes to ${out}.
out=""
run_fns() {
    local fns="$1"
    shift
    out="$(docker run --rm --volume "${data}:/data" --volume "${config}:/config" --env "FNS=${fns}" "$@" \
        --entrypoint bash "${IMAGE}" -c '
        sed "s/^main \"\$@\"\$/init_environment >\/dev\/null; ${FNS}/" /run.sh > /tmp/run-part.sh
        exec bashio /tmp/run-part.sh' 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g')"
}
apply() {
    run_fns configure_claude_retention "$@"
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

# 1. No settings file: it is created with the default, and recorded.
apply
out_has "Claude history: transcripts are kept for 999999 days (effectively forever), from claude_history_retention_days"
one_line
[[ "$(settings_json | jq -c .)" == '{"cleanupPeriodDays":999999}' ]] || fail "unexpected settings: $(settings_json)"
[[ "$(in_volumes 'jq -c . /data/outpost/claude-retention.json')" == '{"written":999999}' ]] || fail "the value written was not recorded"
pass "without a settings file, the default 999999 is written and recorded"

# The option as the Supervisor delivers it, in /data/options.json.
in_volumes "printf '{\"claude_history_retention_days\": 77}\n' > /data/options.json"
apply
out_has "Claude history: transcripts are kept for 77 days, from claude_history_retention_days"
[[ "$(settings_json | jq .cleanupPeriodDays)" == "77" ]] || fail "the option in /data/options.json was not applied: $(settings_json)"
in_volumes 'rm /data/options.json'
apply
[[ "$(settings_json | jq .cleanupPeriodDays)" == "999999" ]] || fail "the default did not replace the add-on's earlier value"
pass "the option is read from /data/options.json, and a changed value replaces the add-on's own"

# 2. Other settings are kept, in order, with the file's permissions; the
# option's new value replaces the add-on's old one.
in_volumes "printf '%s\n' '{' '  \"permissions\": {\"defaultMode\": \"auto\", \"allow\": [\"Bash(ha core check)\"]},' '  \"cleanupPeriodDays\": 999999,' '  \"env\": {\"A\": \"1\"},' '  \"model\": \"opus\"' '}' > ${settings} && chmod 640 ${settings}"
apply --env CLAUDE_HISTORY_RETENTION_DAYS=45
out_has "Claude history: transcripts are kept for 45 days, from claude_history_retention_days"
[[ "$(settings_json | jq -c .)" == '{"permissions":{"defaultMode":"auto","allow":["Bash(ha core check)"]},"cleanupPeriodDays":45,"env":{"A":"1"},"model":"opus"}' ]] \
    || fail "other settings were not kept as they were: $(settings_json)"
[[ "$(in_volumes "stat -c %a ${settings}")" == "640" ]] || fail "the settings file lost its permissions"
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
one_line
[[ "$(checksum)" == "${before}" ]] || fail "a hand-set value was overwritten"
# Removing it lets the option apply again.
in_volumes "jq 'del(.cleanupPeriodDays)' ${settings} > /tmp/s && cat /tmp/s > ${settings}"
apply
[[ "$(settings_json | jq .cleanupPeriodDays)" == "999999" ]] || fail "the option did not apply after the hand-set value was removed"
pass "a hand-set cleanupPeriodDays is kept and named in the log; removing it lets the option apply"

# Integer-valued literals, which Claude Code accepts, read as whole numbers.
in_volumes "printf '{\"cleanupPeriodDays\": 30.0}\n' > ${settings}"
before="$(checksum)"
apply --env CLAUDE_HISTORY_RETENTION_DAYS=30
out_has "Claude history: transcripts are kept for 30 days, from claude_history_retention_days"
[[ "$(checksum)" == "${before}" ]] || fail "30.0 with the option at 30 was rewritten"
in_volumes "printf '{\"cleanupPeriodDays\": 1e3}\n' > ${settings}"
apply
out_has "Claude history: transcripts are kept for 1000 days, from the cleanupPeriodDays set by hand"
pass "integer-valued literals such as 30.0 and 1e3 are read as 30 and 1000"

# 4. Files Claude Code can't use are left as they are; the log says the
# cleanup is paused only for states real Claude Code pauses on (part 2 and
# the header of claude-retention.sh).
in_volumes "printf '{\"model\": \"opus\",\n' > ${settings}"
before="$(checksum)"
apply
out_has "Claude history: ${settings} isn't a file holding one JSON object, so Claude Code skips deleting old transcripts until that is fixed. The add-on leaves that file as it is"
[[ "$(checksum)" == "${before}" ]] || fail "a malformed settings file was changed"
in_volumes "printf '{}\n{}\n' > ${settings}"
before="$(checksum)"
apply
out_has "${settings} isn't a file holding one JSON object"
one_line
[[ "$(checksum)" == "${before}" ]] || fail "a file with two JSON documents was changed"
in_volumes "printf '{\"cleanupPeriodDays\": 0}\n' > ${settings}"
before="$(checksum)"
apply
out_has "cleanupPeriodDays in ${settings} is 0, which Claude Code rejects"
[[ "$(checksum)" == "${before}" ]] || fail "a rejected hand-set value was changed"
pass "a malformed file, two JSON documents and a rejected value are left untouched, with one clear line"

# Only whitespace, or nothing: Claude reads no settings (or, at 0 bytes,
# pauses), so the option is written, keeping the file's permissions.
in_volumes "printf '\n  \n' > ${settings} && chmod 640 ${settings}"
apply
out_has "Claude history: transcripts are kept for 999999 days (effectively forever), from claude_history_retention_days"
[[ "$(settings_json | jq -c .)" == '{"cleanupPeriodDays":999999}' ]] || fail "a whitespace-only settings file was not written"
[[ "$(in_volumes "stat -c %a ${settings}")" == "640" ]] || fail "a whitespace-only settings file lost its permissions"
in_volumes ": > ${settings} && chmod 600 ${settings}"
apply
[[ "$(settings_json | jq -c .)" == '{"cleanupPeriodDays":999999}' ]] || fail "an empty settings file was not written"
[[ "$(in_volumes "stat -c %a ${settings}")" == "600" ]] || fail "an empty settings file lost its permissions"
in_volumes "printf '\\357\\273\\277\\302\\240\\n' > ${settings}"
apply
[[ "$(settings_json | jq -c .)" == '{"cleanupPeriodDays":999999}' ]] || fail "a settings file of a byte-order mark and a non-breaking space was not written"
pass "a whitespace-only, BOM-only or empty settings file gets the option, with its permissions kept"

# 5. A project setting in /config takes precedence, and the log says so; a
# broken project file is named as the one in the way.
in_volumes "printf '{}\n' > ${settings} && mkdir -p /config/.claude && printf '{\"cleanupPeriodDays\": 14}\n' > /config/.claude/settings.json"
apply
out_has "Claude history: transcripts are kept for 14 days, from cleanupPeriodDays in /config/.claude/settings.json, which takes precedence over claude_history_retention_days (999999, set in ${settings})"
[[ "$(settings_json | jq .cleanupPeriodDays)" == "999999" ]] || fail "the option was not written under a project setting"
in_volumes "printf '{\"x\":\n' > /config/.claude/settings.json"
apply
out_has "Claude history: /config/.claude/settings.json isn't a file holding one JSON object, so Claude Code skips deleting old transcripts until that file is fixed. claude_history_retention_days (999999) is set in ${settings} and applies once it is"
in_volumes 'rm -rf /config/.claude'
pass "a project setting is reported as the one in force, and a broken project file as the one in the way"

# 6. A symbolic link to a file: the option is written into that file and
# the link stays, so removing a hand-set value lets the option apply.
in_volumes "printf '{\"model\": \"opus\"}\n' > /data/home/elsewhere.json && rm ${settings} && ln -s /data/home/elsewhere.json ${settings}"
apply
out_has "Claude history: transcripts are kept for 999999 days (effectively forever), from claude_history_retention_days"
in_volumes "test -L ${settings} && jq -e '.cleanupPeriodDays == 999999 and .model == \"opus\"' /data/home/elsewhere.json >/dev/null" \
    || fail "the option was not written through the link, or the link was replaced"
in_volumes "jq '.cleanupPeriodDays = 120' /data/home/elsewhere.json > /tmp/s && cat /tmp/s > /data/home/elsewhere.json"
apply
out_has "Remove cleanupPeriodDays from that file to use the option"
in_volumes "jq 'del(.cleanupPeriodDays)' /data/home/elsewhere.json > /tmp/s && cat /tmp/s > /data/home/elsewhere.json"
apply
in_volumes "test -L ${settings} && jq -e '.cleanupPeriodDays == 999999' /data/home/elsewhere.json >/dev/null" \
    || fail "after the hand-set value was removed, the option did not apply through the link"
pass "a linked settings file gets the option in the file it points at, and the link stays"

# 7. A link to nothing: Claude Code reads it as no settings and applies its
# default of 30 days; the add-on doesn't create files through it, and says so.
in_volumes "rm ${settings} /data/home/elsewhere.json && ln -s /data/home/nowhere.json ${settings}"
apply
out_has "ERROR: Claude history: Claude Code applies its default retention of 30 days and deletes transcripts older than that, because ${settings} is a symbolic link to /data/home/nowhere.json, which doesn't exist"
in_volumes "test -L ${settings} && test ! -e /data/home/nowhere.json" || fail "a file was created through a dangling link"
in_volumes "rm ${settings}"
pass "a dangling link is left alone, and the log says Claude's default of 30 days is in force"

# 8. The agents check, without a network: missing agents, and one that is
# installed but doesn't run.
run_fns check_agents
out_has "Agents: Claude Code is not installed yet, so a Claude Code thread fails (\"process exited with code 127\")"
out_has "Agents: Codex is not installed yet"
in_volumes "mkdir -p /data/home/.local/bin && printf '#!/bin/sh\nexit 1\n' > /data/home/.local/bin/claude && chmod +x /data/home/.local/bin/claude"
run_fns check_agents
out_has "Agents: Claude Code at /data/home/.local/bin/claude does not run (claude --version failed)"
in_volumes "rm /data/home/.local/bin/claude"
pass "a missing or broken Claude Code or Codex is reported at start"

# --- Part 2: the real Claude Code ------------------------------------------

if [[ "${SKIP_REAL_CLAUDE:-}" == "1" ]]; then
    echo "skipped: the real Claude Code part (SKIP_REAL_CLAUDE=1)"
    echo "All retention checks passed"
    exit 0
fi

# Install Claude Code once, as T3 Code's Set up button does.
new_volume claude_home claude
installed=false
# A missing version argument installs the latest; CI pins CLAUDE_VERSION.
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
[[ "${installed}" == "true" ]] \
    || fail "INSTALL: could not download or install Claude Code ${CLAUDE_VERSION:-latest} with https://claude.ai/install.sh. This is a download or installer problem, not a retention failure"

old_session=0b2f9c1e-1111-4222-8333-944455556666
new_session=7c1d2e3f-2222-4333-8444-a55566667777
project=/data/home/.claude/projects/-config

# Start the add-on, without a network, on a fresh /data holding the installed
# Claude Code and a /config project with an old and a recent session, then
# run Claude in /config. $1 is a label, $2 shell commands run after seeding
# (to set up settings files), $3 whether Claude's cleanup should run (yes, or
# no when it is paused), the rest extra docker arguments.
addon=""
log=""
run_claude_scenario() {
    local label="$1" seed="$2" expect_cleanup="$3" vol cfg
    shift 3
    new_volume vol "data-${label}"
    new_volume cfg "config-${label}"
    docker run --rm --volume "${claude_home}:/src:ro" --volume "${vol}:/data" --volume "${cfg}:/config" \
        --entrypoint bash "${IMAGE}" -c "
        set -e
        mkdir -p /data/home/.claude ${project}/memory ${project}/${old_session}/subagents ${project}/${old_session}/tool-results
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
        ${seed}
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
    log="$(docker logs "${addon}" 2>&1 | sed -E 's/\x1b\[[0-9;]*m//g')"
    local retention_line server_line
    retention_line="$(grep -n 'Claude history:' <<< "${log}" | head -n 1 | cut -d: -f1)"
    server_line="$(grep -n 'Starting T3 Code' <<< "${log}" | head -n 1 | cut -d: -f1)"
    [[ -n "${retention_line}" && -n "${server_line}" && "${retention_line}" -lt "${server_line}" ]] \
        || fail "${label}: the retention was not applied before the server started"
    grep -q 'Agents: Claude Code' <<< "${log}" && fail "${label}: an installed Claude Code was reported as missing"
    # Whether T3 Code's own start of Claude (its provider probe) already ran
    # the cleanup, for the record.
    sleep 5
    if docker exec "${addon}" test -e /data/home/.claude/.last-cleanup; then
        echo "note: ${label}: Claude's cleanup had already run when the server started"
    fi
    # No network and a made-up API key: Claude can't reach Anthropic, but it
    # runs its start-up cleanup before that.
    docker exec --workdir /config --env HOME=/data/home --env ANTHROPIC_API_KEY=sk-ant-api03-ci-not-a-real-key \
        "${addon}" bash -c 'PATH="$PATH:/data/home/.local/bin"; timeout 60 claude -p "Say hello" >/dev/null 2>&1 || true'
    if [[ "${expect_cleanup}" == "yes" ]]; then
        for _ in $(seq 1 30); do
            docker exec "${addon}" test -e /data/home/.claude/.last-cleanup && break
            sleep 1
        done
        docker exec "${addon}" test -e /data/home/.claude/.last-cleanup || fail "${label}: Claude did not run its cleanup (no .last-cleanup)"
    else
        sleep 10
        docker exec "${addon}" test -e /data/home/.claude/.last-cleanup && fail "${label}: Claude ran its cleanup, though the log says it is paused"
    fi
    grep 'Claude history:' <<< "${log}"
}

log_has() {
    grep -qF -e "$1" <<< "${log}" || fail "expected in the add-on's log: $1"$'\n'"$(grep 'Claude history:' <<< "${log}")"
}

exists() {
    docker exec "${addon}" test -e "$1"
}

old_gone() {
    exists "${project}/${old_session}.jsonl" && fail "$1: the 60-day-old transcript was not deleted"
    exists "${project}/${old_session}/subagents/agent-a1.jsonl" && fail "$1: the old session's subagent transcript was not deleted"
    exists "${project}/${new_session}.jsonl" || fail "$1: the recent transcript was deleted"
    exists "${project}/memory/lights.md" || fail "$1: an old memory file was deleted"
    return 0
}

old_kept() {
    exists "${project}/${old_session}.jsonl" || fail "$1: the 60-day-old transcript was deleted"
    exists "${project}/${old_session}/subagents/agent-a1.jsonl" || fail "$1: the old subagent transcript was deleted"
    exists "${project}/${old_session}/tool-results/toolu_01.txt" || fail "$1: the old tool result was deleted"
    exists "${project}/memory/lights.md" || fail "$1: an old memory file was deleted"
    return 0
}

run_claude_scenario short ":" yes --env CLAUDE_HISTORY_RETENTION_DAYS=30
log_has "Claude history: transcripts are kept for 30 days, from claude_history_retention_days"
old_gone "with a 30-day retention"
pass "with a 30-day retention, the real Claude Code deletes the 60-day-old transcript and its session folder, and keeps memory"

run_claude_scenario default ":" yes
log_has "Claude history: transcripts are kept for 999999 days (effectively forever), from claude_history_retention_days"
old_kept "with the default retention"
pass "with the default retention, the real Claude Code ran its cleanup and kept the 60-day-old transcript"

# A whitespace-only settings file, which Claude reads as no settings, is
# given the option.
run_claude_scenario whitespace "printf '\\n  \\n' > ${settings}" yes
log_has "Claude history: transcripts are kept for 999999 days (effectively forever), from claude_history_retention_days"
old_kept "with a whitespace-only settings file"
pass "a whitespace-only settings file gets the option, and the real Claude Code keeps the old transcript"

# A dangling link: the log's claim that Claude's default of 30 days is in
# force is what the real Claude Code does.
run_claude_scenario dangling "ln -s /data/home/nowhere.json ${settings}" yes
log_has "Claude Code applies its default retention of 30 days and deletes transcripts older than that"
old_gone "with a dangling settings link"
pass "with a dangling settings link, the log says 30 days, and the real Claude Code deletes at 30 days"

# A malformed project file: the log's claim that the cleanup is paused is
# what the real Claude Code does.
run_claude_scenario paused "mkdir -p /config/.claude && printf '{\"x\":\\n' > /config/.claude/settings.json" no \
    --env CLAUDE_HISTORY_RETENTION_DAYS=30
log_has "Claude history: /config/.claude/settings.json isn't a file holding one JSON object, so Claude Code skips deleting old transcripts until that file is fixed"
old_kept "with a malformed project settings file"
pass "with a malformed project settings file, the log says the cleanup is paused, and the real Claude Code skips it"

echo "All retention checks passed"
