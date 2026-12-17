#!/usr/bin/env bash
# The claude_history_retention_days option, run on the host without a network:
#   IMAGE=local/claude-terminal:test claude-terminal/tests/retention.sh
# First run.sh's configure_claude_retention against a settings file, then the
# Claude Code in the image, with a made-up key, against a 60-day-old transcript.
set -euo pipefail
: "${IMAGE:?Set IMAGE to the image to test}"

run_id="claude-retention-test-$$"
trap 'docker rm -f "${run_id}-c" >/dev/null 2>&1 || true; docker volume rm -f "${run_id}" >/dev/null 2>&1 || true' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
settings=/data/home/.claude/settings.json

# in_data <commands> [docker args]: run commands on the test's /data volume.
in_data() {
    local cmd="$1"; shift
    docker run --rm --network none --volume "${run_id}:/data" "$@" --entrypoint bash "${IMAGE}" -c "$cmd"
}
# Run run.sh's own configure_claude_retention, with HOME as at the add-on's start.
apply() {
    in_data 'export HOME=/data/home; sed "\$d" /run.sh > /tmp/r.sh; echo configure_claude_retention >> /tmp/r.sh; bashio /tmp/r.sh' "$@" 2>&1
}
json() { in_data "jq -c . ${settings}"; }

out=$(apply)
grep -q "cleanupPeriodDays set to 999999 in ${settings}" <<< "$out" || fail "no info line: $out"
[[ "$(json)" == '{"cleanupPeriodDays":999999}' ]] || fail "missing file: $(json)"

in_data "printf '{\"model\":\"opus\",\"cleanupPeriodDays\":7}\n' > ${settings} && chmod 600 ${settings}"
apply --env CLAUDE_HISTORY_RETENTION_DAYS=45 >/dev/null
[[ "$(json)" == '{"model":"opus","cleanupPeriodDays":45}' ]] || fail "existing file: $(json)"
[[ "$(in_data "stat -c %a ${settings}")" == 600 ]] || fail "the file's mode was not kept"
before=$(in_data "stat -c %i:%Y ${settings}")
apply --env CLAUDE_HISTORY_RETENTION_DAYS=45 >/dev/null
[[ "$(in_data "stat -c %i:%Y ${settings}")" == "$before" ]] || fail "an unchanged value rewrote the file"
apply --env CLAUDE_HISTORY_RETENTION_DAYS=0 >/dev/null
[[ "$(json)" == '{"model":"opus","cleanupPeriodDays":999999}' ]] || fail "out-of-range override: $(json)"
echo "ok: the option is written, keeps other keys and the mode, is not rewritten unchanged, and falls back to 999999"

# Real Claude, offline: start the add-on, then Claude in /config; it runs its
# start-up cleanup (about 40 seconds in) before failing to reach Anthropic.
claude_scenario() {
    local days="$1" p=/data/home/.claude/projects/-config
    docker rm -f "${run_id}-c" >/dev/null 2>&1 || true
    docker volume rm -f "${run_id}" >/dev/null
    in_data "mkdir -p $p/memory && echo '{\"type\":\"user\"}' > $p/old.jsonl && echo note > $p/memory/m.md
        touch -t \$(date -d @\$(( \$(date +%s) - 60 * 86400 )) +%Y%m%d%H%M) $p/old.jsonl $p/memory/m.md"
    docker run --detach --name "${run_id}-c" --network none --volume "${run_id}:/data" \
        --env INGRESS_ONLY=false --env AUTO_UPDATE_CLAUDE=false ${days:+--env CLAUDE_HISTORY_RETENTION_DAYS=$days} "${IMAGE}" >/dev/null
    for _ in $(seq 60); do grep -q 'Starting web terminal' <<< "$(docker logs "${run_id}-c" 2>&1)" && break; sleep 1; done
    docker exec --detach --workdir /config --env HOME=/data/home --env ANTHROPIC_API_KEY=sk-ant-api03-ci-not-a-real-key \
        "${run_id}-c" /data/home/.local/bin/claude -p hello
    for _ in $(seq 120); do docker exec "${run_id}-c" test -e /data/home/.claude/.last-cleanup && break; sleep 1; done
    sleep 3
    docker exec "${run_id}-c" test -e /data/home/.claude/.last-cleanup || fail "Claude did not run its cleanup"
    docker exec "${run_id}-c" test -e $p/memory/m.md || fail "a memory file was deleted"
    docker exec "${run_id}-c" test -e $p/old.jsonl
}
claude_scenario "" || fail "with the default, Claude deleted the 60-day-old transcript"
echo "ok: with the default, Claude kept the 60-day-old transcript"
claude_scenario 30 && fail "with 30 days, Claude kept the 60-day-old transcript"
echo "ok: with 30 days, Claude deleted it"
echo "All retention checks passed ($(docker run --rm --entrypoint /root/.local/bin/claude "${IMAGE}" --version))"
