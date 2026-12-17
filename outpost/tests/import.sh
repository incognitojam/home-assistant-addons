#!/usr/bin/env bash
# jq expressions and commands run in the add-on are single-quoted on purpose.
# shellcheck disable=SC2016
#
# Test of outpost-import, the import from the terminal add-ons, run on the
# host with Docker:
#   IMAGE=local/outpost:test outpost/tests/import.sh
#
# The add-on runs with a fake Supervisor (tests/fake_supervisor.py) on a
# private Docker network under the name "supervisor", serving backups built
# in the Supervisor's layout by tests/make_backup.py and, with the real
# securetar library, by tests/make_backup_securetar.py.
set -euo pipefail

: "${IMAGE:?Set IMAGE to the image to test}"
# The real-securetar backups are built with the host's Python and pip when it
# has them (GitHub's runners do), else in this image, pulled from Docker Hub.
PYTHON_IMAGE="${PYTHON_IMAGE:-python:3.13-slim}"
SECURETAR_VERSION="${SECURETAR_VERSION:-2026.10.0}"

here="$(cd "$(dirname "$0")" && pwd)"
run_id="outpost-import-test-$$"
network="${run_id}-net"
volume="${run_id}-data"
fake="${run_id}-supervisor"
addon="${run_id}-addon"
token="ci-supervisor-token-$$"
self_slug="1a2b3c4d_outpost"
claude_slug="1a2b3c4d_claude_terminal"
codex_slug="1a2b3c4d_codex_terminal"
# Same names, another repository: must never be touched.
foreign_claude="deadbeef_claude_terminal"
secret="CI-SECRET-MUST-NOT-BE-IMPORTED"
transcript="CI-TRANSCRIPT-TEXT-MUST-NOT-BE-LOGGED"
session=".claude/projects/-config/0b2f9c1e-1111-4222-8333-944455556666.jsonl"
work="$(mktemp -d)"
chmod 777 "${work}"
containers=()
# Short pauses between polls, for the add-on's runs.
fast_env=(--env OUTPOST_IMPORT_POLL_MAX=2)

cleanup() {
    local status=$?
    if (( status != 0 )); then
        for c in "${containers[@]}"; do
            echo "::group::Logs of ${c}"
            docker logs "${c}" 2>&1 | grep -v '^\[' | tail -60 || true
            echo "::endgroup::"
        done
        echo "::group::Fake Supervisor requests"
        tail -40 "${work}/requests.jsonl" 2>/dev/null || true
        echo "::endgroup::"
    fi
    for c in "${containers[@]}"; do
        docker rm -f "${c}" >/dev/null 2>&1 || true
    done
    docker volume rm -f "${volume}" "${volume}-2" "${volume}-3" >/dev/null 2>&1 || true
    docker network rm "${network}" >/dev/null 2>&1 || true
    rm -rf "${work}" 2>/dev/null || docker run --rm --volume "${work}:/w" --entrypoint rm "${IMAGE}" -rf /w/. 2>/dev/null || true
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

# The fake Supervisor runs as root, so replace its files rather than writing
# into them.
put() {
    rm -f "${work}/$1"
    cat > "${work}/$1"
}

# scenario '<jq expression over the base scenario>'; $self, $claude, $codex,
# $foreign and $now are jq variables.
scenario() {
    jq -n --arg self "${self_slug}" --arg token "${token}" --argjson now "$(date +%s)" \
        --arg claude "${claude_slug}" --arg codex "${codex_slug}" --arg foreign "${foreign_claude}" \
        "{self: \$self, token: \$token, installed: [\$self, \$claude, \$codex, \$foreign],
          archives: {(\$claude): \"claude.tar\", (\$codex): \"codex.tar\", (\$foreign): \"claude.tar\"}} | ${1:-.}" \
        | put scenario.json
    rm -f "${work}/refused.json"
}

backup() {
    docker run --rm --volume "${work}:/work" --volume "${here}:/tests:ro" --entrypoint python3 "${IMAGE}" \
        -I /tests/make_backup.py "/work/$1" "$2" "$3"
}

# Run outpost-import in the add-on. ${work}/raw keeps its output as is,
# ${work}/out without colours.
run_import() {
    local status=0
    docker exec --env S6_KEEP_ENV=1 "${fast_env[@]}" "${addon}" outpost-import "$@" > "${work}/raw" 2>&1 || status=$?
    sed -E 's/\x1b\[[0-9;]*m//g' "${work}/raw" > "${work}/out"
    return "${status}"
}

out_has() {
    grep -qF -e "$1" "${work}/out" || fail "expected in the output: $1"$'\n'"$(cat "${work}/out")"
}

backups_left() {
    jq 'length' "${work}/backups.json"
}

creates() {
    grep -c '"path": "/backups/new/partial"' "${work}/requests.jsonl" || true
}

# The Supervisor calls made, except run.sh's option reads (it asks the
# Supervisor only because these tests run without /data/options.json).
import_calls() {
    jq -r -s 'map(select(.path != "/addons/self/options/config") | .method + " " + .path) | join(",")' "${work}/requests.jsonl"
}

in_addon() {
    docker exec "${addon}" bash -c "$1"
}

# A checksum of everything under the agents' folders, links included.
tree_sum() {
    in_addon 'cd /data/home && find .claude .codex -printf "%y %p %l\n" 2>/dev/null | sort | md5sum; find .claude .codex -type f -exec md5sum {} + 2>/dev/null | sort | md5sum'
}

no_leftovers() {
    [[ "$(backups_left)" == "${1:-0}" ]] || fail "temporary backups left: $(cat "${work}/backups.json")"
    if in_addon 'ls -A /data/outpost' | grep -E '^import-(claude|codex)|^import-error|^import-pending'; then
        fail "staging or pending leftovers in /data/outpost"
    fi
    return 0
}

start_addon() {
    local vol="$1"
    shift
    docker rm -f "${addon}" >/dev/null 2>&1 || true
    docker run --detach --name "${addon}" --network "${network}" \
        --env "SUPERVISOR_TOKEN=${token}" "${fast_env[@]}" "$@" --volume "${vol}:/data" "${IMAGE}" >/dev/null
    wait_log 'Listening on http' 90
}

wait_log() {
    local pattern="$1" timeout="${2:-60}"
    for _ in $(seq 1 "${timeout}"); do
        grep -qE -e "${pattern}" <<< "$(docker logs "${addon}" 2>&1)" && return 0
        sleep 1
    done
    fail "the add-on did not log '${pattern}' within ${timeout}s"
}

docker network create "${network}" >/dev/null
docker volume create "${volume}" >/dev/null
cp "${here}/fake_supervisor.py" "${work}/"
backup claude.tar "${claude_slug}" claude
backup claude-v2.tar "${claude_slug}" claude-v2
backup claude-v3.tar "${claude_slug}" claude-v3
backup codex.tar "${codex_slug}" codex
backup malicious.tar "${claude_slug}" malicious
backup encrypted.tar "${claude_slug}" encrypted
backup corrupt.tar "${codex_slug}" corrupt
# The same backups written by the real securetar, as the Supervisor does.
securetar_on_host() {
    local lib="${work}/securetar-lib"
    python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null || return 1
    python3 -m pip --version >/dev/null 2>&1 || return 1
    # --target installs beside the system Python, not into it.
    python3 -m pip install --quiet --disable-pip-version-check --only-binary :all: --target "${lib}" \
        "securetar==${SECURETAR_VERSION}" >/dev/null 2>&1 \
        || python3 -m pip install --quiet --disable-pip-version-check --break-system-packages --only-binary :all: \
            --target "${lib}" "securetar==${SECURETAR_VERSION}" >/dev/null 2>&1 \
        || return 1
    PYTHONPATH="${lib}" python3 -s "${here}/make_backup_securetar.py" "${work}/claude-securetar.tar" "${claude_slug}" claude \
        && PYTHONPATH="${lib}" python3 -s "${here}/make_backup_securetar.py" "${work}/codex-securetar.tar" "${codex_slug}" codex
}
if securetar_on_host; then
    echo "note: built the securetar backups with the host's Python"
else
    docker run --rm --volume "${work}:/work" --volume "${here}:/tests:ro" --entrypoint sh "${PYTHON_IMAGE}" -c "
        pip install --quiet --disable-pip-version-check --root-user-action=ignore --only-binary :all: securetar==${SECURETAR_VERSION} \
        && python3 -I /tests/make_backup_securetar.py /work/claude-securetar.tar ${claude_slug} claude \
        && python3 -I /tests/make_backup_securetar.py /work/codex-securetar.tar ${codex_slug} codex
    " || fail "could not build backups with securetar ${SECURETAR_VERSION}"
fi
echo '[]' | put backups.json
scenario

containers+=("${fake}")
docker run --detach --name "${fake}" --network "${network}" --network-alias supervisor \
    --volume "${work}:/fake" --entrypoint python3 "${IMAGE}" -I /fake/fake_supervisor.py /fake >/dev/null

containers+=("${addon}")
start_addon "${volume}"
sleep 3
grep -q 'Import' <<< "$(docker logs "${addon}" 2>&1)" && fail "the add-on logged about importing with the option off and nothing to sweep"
grep -q '"path": "/backups/new/partial"' "${work}/requests.jsonl" && fail "a backup was made at startup with the option off"
pass "with the option off, a start only sweeps, quietly"

# 1. Neither source installed from this repository; another repository's
# claude_terminal is, and must not be backed up.
scenario '.installed = [$self, $foreign]'
run_import || fail "a run with no sources failed: $(cat "${work}/out")"
out_has "claude_terminal: not installed from this repository, nothing to import"
out_has "codex_terminal: not installed from this repository, nothing to import"
[[ "$(creates)" == "0" ]] || fail "a backup was requested with no source installed"
grep -q "${foreign_claude}" "${work}/requests.jsonl" && fail "another repository's add-on was touched"
in_addon 'rm -f /data/outpost/imports.json'
pass "absent sources are reported, and another repository's add-on is left alone"

# 2. Dry run: backups are made and deleted, nothing is written.
scenario
before="$(tree_sum)"
run_import --dry-run || fail "the dry run failed: $(cat "${work}/out")"
out_has "${claude_slug}: would import 6 new file(s), 0 updated and 0 saved alongside"
out_has "${codex_slug}: would import 5 new file(s), 0 updated and 0 saved alongside"
[[ "$(tree_sum)" == "${before}" ]] || fail "the dry run changed files"
[[ "$(creates)" == "2" ]] || fail "expected 2 backups for the dry run, got $(creates)"
no_leftovers
in_addon 'test ! -e /data/outpost/imports.json' || fail "a dry run recorded an import"
pass "a dry run reports what it would import, writes nothing and deletes its backups"

# The requests outpost-import made are the ones the Supervisor documents.
jq -e -s --arg c "${claude_slug}" '
    [.[] | select(.path == "/backups/new/partial") | .body][0]
    | .addons == [$c] and .homeassistant == false and .compressed == true and .background == true
      and (has("password") | not) and .location == null and (has("folders") | not)
      and (.name | test("^outpost-import-tmp-claude_terminal-[0-9a-f]{12}$"))' "${work}/requests.jsonl" >/dev/null \
    || fail "unexpected backup request: $(grep -m1 new/partial "${work}/requests.jsonl")"
grep -q '"path": "/jobs/' "${work}/requests.jsonl" || fail "the backup job was not followed"
jq -e -s 'all(.auth)' "${work}/requests.jsonl" >/dev/null || fail "a request lacked the Supervisor token"
pass "the backup request is for one add-on, unencrypted, local, in the background, and authenticated"

# 3. Import both, from backups written by the real securetar.
scenario '.archives[$claude] = "claude-securetar.tar" | .archives[$codex] = "codex-securetar.tar" | .job_seconds = 3
    | .states[$codex] = "stopped"'
run_import || fail "the import failed: $(cat "${work}/out")"
out_has "${claude_slug}: imported 6 new file(s), 0 updated and 0 saved alongside"
out_has "${codex_slug}: imported 5 new file(s), 0 updated and 0 saved alongside"
out_has "${claude_slug}: memory files: MEMORY.md, lights.md, token-rotation.md"
out_has "${codex_slug}: memory files: MEMORY.md, memory_summary.md, 2026-11-01.md"
out_has "${claude_slug}: left out 7 file(s) whose names look like sign-ins, keys or settings:"
out_has "${claude_slug}:   .env.local, Auth.json, auth.json.bak, credentials.json, id_rsa, server.PEM, settings.local.json"
out_has "${claude_slug}: by kind: 2 transcript(s), 3 memory file(s), 1 other (subagent and tool results)"
out_has "${codex_slug}: by kind: 2 transcript(s), 3 memory file(s), 0 other"
out_has "${claude_slug} is running and keeps running."
out_has "${codex_slug} is stopped and stays stopped."
out_has "deleted the temporary backup of ${claude_slug}"
out_has "Signing in is not carried over"
grep -qF $'\x1b[' "${work}/raw" && fail "a run whose output is not a terminal printed colour codes"
expected="$(cat <<'EOF'
.claude/projects/-config/0b2f9c1e-1111-4222-8333-944455556666.jsonl
.claude/projects/-config/0b2f9c1e-1111-4222-8333-944455556666/subagents/agent-a1.jsonl
.claude/projects/-config/0b2f9c1e-1111-4222-8333-944455556666/tool-results/toolu_01.txt
.claude/projects/-config/memory/MEMORY.md
.claude/projects/-config/memory/lights.md
.claude/projects/-config/memory/token-rotation.md
.codex/archived_sessions/rollout-2026-10-01T09-00-00-01a0aaaa-0000-7000-8000-000000000000.jsonl
.codex/memories/MEMORY.md
.codex/memories/memory_summary.md
.codex/memories/rollout_summaries/2026-11-01.md
.codex/sessions/2026/11/01/rollout-2026-11-01T10-00-00-01a1a68b-d103-79f0-99d2-6b90f815e889.jsonl
EOF
)"
got="$(in_addon 'cd /data/home && find .claude/projects .codex/sessions .codex/archived_sessions .codex/memories -type f | sort')"
[[ "${got}" == "${expected}" ]] || fail "unexpected imported files:"$'\n'"${got}"
in_addon "grep -qF '${transcript}' /data/home/${session}" || fail "an imported transcript lost its content"
in_addon "[ \"\$(stat -c %a /data/home/.claude/projects/-config/memory/MEMORY.md)\" = 600 ]" \
    || fail "imported files are not private"
in_addon "[ \$(( \$(date +%s) - \$(stat -c %Y /data/home/.claude/projects/-config/memory/MEMORY.md) )) -gt 3600 ]" \
    || fail "imported files did not keep their modification time"
pass "session history and memory of both add-ons are imported from real securetar backups"

if in_addon "grep -rlF '${secret}' /data/home /data/outpost /data/npm /data/.config /data/.local 2>/dev/null"; then
    fail "sign-in, configuration or other files were imported"
fi
in_addon 'test ! -e /data/home/.claude/.credentials.json && test ! -e /data/home/.claude.json && test ! -e /data/home/.codex/auth.json && test ! -e /data/home/.codex/config.toml' \
    || fail "a credential file exists after the import"
pass "credentials (also as auth.json.bak, Auth.json, .env.local, id_rsa, *.PEM), configuration, other projects and binaries are not imported"

for leak in "${transcript}" "${secret}" "${token}"; do
    grep -qF -e "${leak}" "${work}/raw" && fail "the output contains ${leak}"
done
no_leftovers
jq -e '.claude_terminal.first.files == 6 and .claude_terminal.latest.new == 6 and .codex_terminal.first.new == 5' \
    <<< "$(in_addon 'cat /data/outpost/imports.json')" >/dev/null || fail "the import was not recorded: $(in_addon 'cat /data/outpost/imports.json')"
pass "the output holds no contents or tokens, and backups, staging and pending files are gone"

# 4. A second run changes nothing; the backups in the test's own layout read
# the same as securetar's.
scenario
before="$(tree_sum)"
run_import || fail "the second run failed: $(cat "${work}/out")"
out_has "${claude_slug}: imported 0 new file(s), 0 updated and 0 saved alongside, 0B; 6 were already here"
out_has "${codex_slug}: imported 0 new file(s), 0 updated and 0 saved alongside, 0B; 5 were already here"
[[ "$(tree_sum)" == "${before}" ]] || fail "the second run changed files"
out_has "deleted the temporary backup of ${claude_slug}"
out_has "deleted the temporary backup of ${codex_slug}"
no_leftovers
record="$(in_addon 'cat /data/outpost/imports.json')"
jq -e '.claude_terminal.first.new == 6 and .claude_terminal.latest.new == 0 and .claude_terminal.latest.identical == 6
    and .claude_terminal.first.at <= .claude_terminal.latest.at' <<< "${record}" >/dev/null \
    || fail "a no-op run replaced the record of the import: ${record}"
pass "a second run is a no-op, says its backup was deleted, and keeps the record of the first import"

# Recovery after Claude's cleanup deleted imported files: a manual run for one
# source looks again although imports.json records it as done, and copies
# back only what is missing.
in_addon "rm /data/home/${session} /data/home/.claude/projects/-config/memory/lights.md"
run_import --only claude || fail "the recovery run failed: $(cat "${work}/out")"
out_has "${claude_slug}: imported 2 new file(s), 0 updated and 0 saved alongside"
out_has "${claude_slug}: memory files: lights.md"
[[ "$(tree_sum)" == "${before}" ]] || fail "the recovery run did not restore the deleted files exactly"
record="$(in_addon 'cat /data/outpost/imports.json')"
jq -e '.claude_terminal.first.new == 6 and .claude_terminal.latest.new == 2' <<< "${record}" >/dev/null \
    || fail "the recovery run was not recorded as latest: ${record}"
pass "outpost-import --only claude copies back imported files that are missing, though the source is recorded as done"

# A 0.1.1 record (one flat run) becomes both the first import and the latest.
in_addon 'jq -n "{claude_terminal: {at: \"2026-11-01T00:00:00Z\", files: 6, new: 6, updated: 0, renamed: 0}}" > /data/outpost/imports.json'
run_import --only claude || fail "the run over an old record failed"
record="$(in_addon 'cat /data/outpost/imports.json')"
jq -e '.claude_terminal.first.at == "2026-11-01T00:00:00Z" and .claude_terminal.first.new == 6
    and .claude_terminal.latest.new == 0 and (.claude_terminal | has("at") | not)' <<< "${record}" >/dev/null \
    || fail "a 0.1.1 record was not kept as the first import: ${record}"
pass "a 0.1.1 record is kept as the first import"

# 5. Outpost's own MEMORY.md differs: it is kept, and the incoming one is
# saved alongside. Running again adds nothing.
in_addon 'printf "Outpost memory\n" > /data/home/.claude/projects/-config/memory/MEMORY.md'
run_import --only claude || fail "the clash run failed: $(cat "${work}/out")"
out_has "${claude_slug}: imported 0 new file(s), 0 updated and 1 saved alongside"
out_has "memory files that clashed with Outpost's own were saved alongside, not merged. Ask the agent to merge them:"
out_has "${claude_slug}:   MEMORY.md.from-claude_terminal"
in_addon 'grep -qx "Outpost memory" /data/home/.claude/projects/-config/memory/MEMORY.md' \
    || fail "Outpost's MEMORY.md was overwritten"
in_addon 'grep -qF "living room scenes" /data/home/.claude/projects/-config/memory/MEMORY.md.from-claude_terminal' \
    || fail "the incoming MEMORY.md was not saved alongside"
before="$(tree_sum)"
run_import --only claude || fail "the repeated clash run failed"
out_has "${claude_slug}: imported 0 new file(s), 0 updated and 0 saved alongside"
[[ "$(tree_sum)" == "${before}" ]] || fail "a repeated clash run changed files"
pass "a clashing file is kept and the incoming one saved with a suffix, once"

# The old add-on was used further: its session grew and its MEMORY.md
# changed. The transcript here is the start of the incoming one, so it is
# updated; the suffixed MEMORY.md copy is replaced, not numbered.
scenario '.archives[$claude] = "claude-v2.tar"'
run_import --only claude || fail "the continued-session run failed: $(cat "${work}/out")"
out_has "${claude_slug}: imported 0 new file(s), 1 updated and 1 saved alongside"
out_has "1 transcript(s) here were the start of a longer one"
in_addon "grep -qF 'continued' /data/home/${session}" || fail "the continued transcript was not updated"
in_addon 'grep -qF "Heating" /data/home/.claude/projects/-config/memory/MEMORY.md.from-claude_terminal' \
    || fail "the suffixed copy was not replaced"
in_addon 'grep -qx "Outpost memory" /data/home/.claude/projects/-config/memory/MEMORY.md' \
    || fail "Outpost's MEMORY.md was overwritten by a later import"
before="$(tree_sum)"
run_import --only claude || fail "the repeated continued-session run failed"
out_has "${claude_slug}: imported 0 new file(s), 0 updated and 0 saved alongside"
[[ "$(tree_sum)" == "${before}" ]] || fail "a repeated continued-session run changed files"
scenario '.archives[$claude] = "claude-v3.tar"'
run_import --only claude || fail "the third run failed"
out_has "${claude_slug}: imported 0 new file(s), 0 updated and 1 saved alongside"
in_addon 'grep -qF "Alarm" /data/home/.claude/projects/-config/memory/MEMORY.md.from-claude_terminal' \
    || fail "the suffixed copy was not replaced again"
in_addon 'test -z "$(find /data/home/.claude -name "*.from-claude_terminal-*")"' || fail "numbered copies were made"
# Outpost continued the session itself: the transcript is no longer a
# prefix, so it is kept and the incoming one goes alongside.
in_addon "printf '{\"type\":\"user\",\"message\":\"in Outpost\"}\n' >> /data/home/${session}"
run_import --only claude || fail "the diverged-session run failed"
out_has "${claude_slug}: imported 0 new file(s), 0 updated and 1 saved alongside"
in_addon "grep -qF 'in Outpost' /data/home/${session} && grep -qF 'continued' /data/home/${session}.from-claude_terminal" \
    || fail "a diverged transcript was not kept with the incoming one alongside"
pass "a continued session is updated, one suffixed copy per source is kept current, and a diverged one is kept"

# Imported transcripts older than the retention in force are counted and
# the summary says Claude will delete them. The test backups' files are a
# day old, so a hand-set retention of 1 day applies to the session's three.
in_addon 'rm -rf /data/home/.claude/projects/-config && printf "{\"cleanupPeriodDays\": 1}\n" > /data/home/.claude/settings.json'
run_import --only claude --dry-run || fail "the short-retention dry run failed: $(cat "${work}/out")"
out_has "3 of the files it would import are older than the 1-day history retention in force (cleanupPeriodDays in /data/home/.claude/settings.json), so Claude Code would delete them the next time it starts"
run_import --only claude || fail "the short-retention run failed: $(cat "${work}/out")"
out_has "3 of the imported files are older than the 1-day history retention in force (cleanupPeriodDays in /data/home/.claude/settings.json), so Claude Code deletes them the next time it starts"
# A session folder goes with its transcript: with the transcript here newer
# than the retention, the old files coming into its folder are not counted.
session_dir="/data/home/${session%.jsonl}"
in_addon "touch /data/home/${session} && rm -rf ${session_dir}"
run_import --only claude || fail "the session-folder run failed: $(cat "${work}/out")"
out_has "${claude_slug}: imported 2 new file(s)"
grep -qF "older than the" "${work}/out" && fail "a session folder was dated by its own files, not its recent transcript: $(cat "${work}/out")"
# An integer-valued literal that Claude Code accepts (1.0) is read as 1, and
# doesn't break the import.
in_addon 'rm -rf /data/home/.claude/projects/-config && printf "{\"cleanupPeriodDays\": 1.0}\n" > /data/home/.claude/settings.json'
run_import --only claude || fail "the run with cleanupPeriodDays 1.0 failed: $(cat "${work}/out")"
out_has "3 of the imported files are older than the 1-day history retention in force"
# With a long retention, nothing that is imported is counted.
in_addon 'rm -rf /data/home/.claude/projects/-config && printf "{\"cleanupPeriodDays\": 999999}\n" > /data/home/.claude/settings.json'
run_import --only claude || fail "the long-retention run failed"
out_has "${claude_slug}: imported 6 new file(s)"
grep -qF "older than the" "${work}/out" && fail "files were reported as expiring with a long retention: $(cat "${work}/out")"
pass "the summary counts imported transcripts older than the retention in force, dating session folders by their transcript"

# 6. A malicious archive: links, devices and escaping paths are refused;
# awkward names and times don't break the import or the log.
in_addon 'rm -rf /data/home/.claude/projects/-config'
scenario '.archives[$claude] = "malicious.tar"'
run_import --only claude || fail "the malicious-archive run failed: $(cat "${work}/out")"
out_has "ignored 9 unsafe archive entr(y/ies)"
out_has "${claude_slug}: imported 9 new file(s)"
in_addon 'test ! -e /tmp/traversal-pwned && test ! -e /tmp/traversal2-pwned && test ! -e /tmp/absolute-pwned && test ! -e /tmp/outside-pwned && test ! -e /tmp/through-link.md && test ! -e /traversal-pwned' \
    || fail "a file was written outside the target folder"
in_addon 'test -z "$(find /data/home/.claude /data/home/.codex ! -type f ! -type d)"' \
    || fail "a link or special file was created"
in_addon 'test -d /data/home/.claude/projects/-config/memory/escape && test ! -L /data/home/.claude/projects/-config/memory/escape' \
    || fail "a file was written through an archive link"
in_addon 'test -d /data/home/.claude/projects/-config' || fail "a file replaced the project folder"
in_addon "! grep -rqF '${secret}' /data/home" || fail "a link target's content was imported"
in_addon 'grep -qx "Second copy of lights." /data/home/.claude/projects/-config/memory/lights.md' \
    || fail "a repeated name did not resolve to the later copy"
in_addon 'test -f /data/home/.claude/projects/-config/memory/far-future.md' || fail "a file with an absurd time was not imported"
grep -qF $'\x1b[7m' "${work}/raw" && fail "an archive name put an escape sequence into the log"
grep -qE '^(\[[0-9:]+\] )?INFO: forged' "${work}/out" && fail "an archive name forged a log line"
grep -qF 'x?[7mreverse?nINFO: forged.md' "${work}/out" || fail "the crafted name was not logged sanitised: $(cat "${work}/out")"
no_leftovers
pass "a malicious archive's links, devices, traversal and crafted names are refused or neutralised"

# 7. Failures: the backup is deleted, nothing is staged, and the reason is
# logged.
in_addon 'rm -rf /data/home/.codex/sessions /data/home/.codex/archived_sessions /data/home/.codex/memories'
scenario '.archives[$codex] = "corrupt.tar"'
run_import --only codex && fail "a corrupt backup was reported as imported"
out_has "could not import from ${codex_slug}: "
out_has "deleted the temporary backup of ${codex_slug}"
no_leftovers
in_addon 'test ! -e /data/home/.codex/sessions' || fail "files from a corrupt backup were placed"
pass "a corrupt backup is deleted and nothing from it is placed"

scenario '.archives[$claude] = "encrypted.tar"'
run_import --only claude && fail "an encrypted backup was reported as imported"
out_has "is encrypted, so it can't be read"
no_leftovers
scenario '.protected = true'
run_import --only claude && fail "a protected backup was reported as imported"
out_has "the Supervisor encrypted the backup of ${claude_slug}"
no_leftovers
pass "an encrypted backup is reported and deleted"

scenario '.fail_create = "Backup already running"'
run_import --only claude && fail "a refused backup was reported as imported"
out_has "the Supervisor did not create the backup of ${claude_slug}: Backup already running"
no_leftovers
scenario '.fail_job = "Not enough space"'
run_import --only claude && fail "a failed backup job was reported as imported"
out_has "the Supervisor could not make the backup of ${claude_slug}: Not enough space"
no_leftovers
pass "a refused or failed backup is reported, and nothing is left behind"

# Dry run predicts a blocked file: a file where a folder is needed.
scenario
in_addon 'rm -rf /data/home/.codex/memories && mkdir -p /data/home/.codex && printf x > /data/home/.codex/memories'
run_import --only codex --dry-run || fail "the blocked dry run failed: $(cat "${work}/out")"
out_has "3 file(s) could not be placed"
run_import --only codex || fail "the blocked run failed: $(cat "${work}/out")"
out_has "3 file(s) could not be placed"
in_addon 'test -f /data/home/.codex/memories && rm /data/home/.codex/memories'
no_leftovers
pass "a dry run predicts files that can't be placed"

# A leftover from an interrupted run is deleted; the owner's backups,
# including ones with similar names, stay.
jq -n '[{slug: "aaaa1111", name: "outpost-import-tmp-claude_terminal-0123456789ab", date: "2026-01-01", type: "partial", protected: false, addons: []},
        {slug: "bbbb2222", name: "Nightly", date: "2026-01-01", type: "full", protected: true, addons: []},
        {slug: "cccc3333", name: "outpost-import-tmp-claude_terminal-0123456789ab-mine", date: "2026-01-01", type: "partial", protected: false, addons: []},
        {slug: "dddd4444", name: "outpost-import-tmp-notes", date: "2026-01-01", type: "partial", protected: false, addons: []}]' \
    | put backups.json
run_import --only codex || fail "the run with a leftover failed: $(cat "${work}/out")"
out_has "deleted temporary backup aaaa1111 left by an interrupted import"
jq -e 'map(.slug) == ["bbbb2222", "cccc3333", "dddd4444"]' "${work}/backups.json" >/dev/null \
    || fail "unexpected backups: $(cat "${work}/backups.json")"
echo '[]' | put backups.json
pass "a leftover temporary backup is deleted and the owner's backups are kept"

# Not enough space: checked before any backup is made.
count="$(creates)"
status=0
docker exec --env S6_KEEP_ENV=1 --env OUTPOST_IMPORT_RESERVE_BYTES=999999999999999 "${addon}" outpost-import > "${work}/out" 2>&1 || status=$?
(( status != 0 )) || fail "a run without free space succeeded: $(cat "${work}/out")"
grep -qF "free in /data; at least" "${work}/out" || fail "no free-space message: $(cat "${work}/out")"
[[ "$(creates)" == "${count}" ]] || fail "a backup was made without free space"
status=0
docker run --rm -i --entrypoint python3 "${IMAGE}" -I /opt/outpost/import-archive.py \
    --kind codex --app "${codex_slug}" --label codex_terminal --home /tmp --stage /tmp \
    --reserve 999999999999999 < "${work}/codex.tar" > /dev/null 2>&1 || status=$?
(( status == 4 )) || fail "the archive reader did not stop for space, exit ${status}"
pass "too little free space is reported before a backup is made, and while reading"

# The Supervisor can't be reached.
docker stop -t 1 "${fake}" >/dev/null
run_import && fail "a run without the Supervisor succeeded"
out_has "the Supervisor is unreachable or refused the request"
docker start "${fake}" >/dev/null
sleep 2
pass "an unreachable Supervisor is reported"

# 8. The add-on is killed while its backup is being made: the next start's
# sweep waits for the backup to finish and deletes it.
scenario '.job_seconds = 12'
docker exec --detach --env S6_KEEP_ENV=1 "${fast_env[@]}" "${addon}" outpost-import --only claude
for _ in $(seq 1 30); do
    grep -q '"path": "/jobs/' <(tail -n 3 "${work}/requests.jsonl") && break
    sleep 1
done
docker kill --signal KILL "${addon}" >/dev/null
docker start "${addon}" >/dev/null
for _ in $(seq 1 60); do
    grep -q 'left by an interrupted import' <<< "$(docker logs "${addon}" 2>&1)" && break
    sleep 1
done
grep -q 'left by an interrupted import' <<< "$(docker logs "${addon}" 2>&1)" \
    || fail "the backup of a killed import was not deleted at the next start"
[[ "$(backups_left)" == "0" ]] || fail "the killed import's backup is still there: $(cat "${work}/backups.json")"
in_addon 'test ! -e /data/outpost/import-pending.json' || fail "the pending record was not cleared"
pass "a backup still being made when the add-on is killed is deleted by the next start"

# The add-on was killed before the Supervisor answered: only the name was
# recorded, and the backup is listed only 30 seconds later. One restart is
# enough, and the add-on starts without waiting for it.
name="outpost-import-tmp-claude_terminal-0123456789ab"
jq -n --arg name "${name}" --argjson at "$(date +%s)" '{($name): {job: "", slug: "", at: $at}}' \
    | docker exec -i "${addon}" bash -c 'cat > /data/outpost/import-pending.json'
jq -n --arg name "${name}" --argjson due "$(( $(date +%s) + 30 ))" '{"0000000000000000000000000000abcd": {done: false, finish_at: $due,
    backup: {slug: "eeee5555", name: $name, date: "2026-01-01", type: "partial", protected: false, addons: []}}}' | put jobs.json
docker kill --signal KILL "${addon}" >/dev/null
docker start "${addon}" >/dev/null
started="$(date +%s)"
wait_log 'Listening on http' 90
(( $(date +%s) - started < 25 )) || fail "the add-on start waited for the sweep"
[[ "$(backups_left)" == "0" ]] || fail "the backup was listed early: $(cat "${work}/backups.json")"
for _ in $(seq 1 90); do
    grep -q 'deleted temporary backup eeee5555' <<< "$(docker logs "${addon}" 2>&1)" && break
    sleep 1
done
grep -q 'deleted temporary backup eeee5555' <<< "$(docker logs "${addon}" 2>&1)" \
    || fail "a backup recorded only by name was not deleted after one restart"
[[ "$(backups_left)" == "0" ]] || fail "the backup recorded by name is still there: $(cat "${work}/backups.json")"
for _ in $(seq 1 10); do
    in_addon 'test ! -e /data/outpost/import-pending.json' && break
    sleep 1
done
in_addon 'test ! -e /data/outpost/import-pending.json' || fail "the name-only record was not cleared"
pass "a backup recorded only by name, listed later, is deleted after one restart without delaying the start"

# 9. At startup with the option on, while Home Assistant is still starting
# (and one more refusal after): it waits, imports once, and a restart repeats
# nothing and asks the Supervisor nothing but the sweep's list.
docker volume create "${volume}-2" >/dev/null
echo '[]' | put backups.json
rm -f "${work}/requests.jsonl"
scenario '.starting_until = ($now + 15) | .refuse_posts = 1'
start_addon "${volume}-2" --env IMPORT_TERMINAL_ADDONS=true
wait_log 'Import: done' 150
logs="$(docker logs "${addon}" 2>&1)"
grep -qF "waiting for Home Assistant to finish starting" <<< "${logs}" || fail "the startup import did not wait for the Supervisor"
grep -qF "${codex_slug}: imported 5 new file(s)" <<< "${logs}" || fail "the startup import did not import Codex"
grep -qF "${claude_slug}: imported 6 new file(s)" <<< "${logs}" || fail "the startup import did not import Claude"
grep -q 'system is not running' <<< "${logs}" && fail "a retryable refusal was logged as an error"
[[ "$(backups_left)" == "0" ]] || fail "the startup import left backups"
made="$(creates)"
# docker logs --since counts whole seconds, so start a fresh one.
sleep 2
rm -f "${work}/requests.jsonl"
since="$(date +%s)"
docker restart -t 5 "${addon}" >/dev/null
sleep 2
wait_log 'Listening on http' 90
sleep 5
[[ "$(docker logs --since "${since}" "${addon}" 2>&1 | grep -c 'Import')" == "0" ]] \
    || fail "a restart logged about the import: $(docker logs --since "${since}" "${addon}" 2>&1 | grep Import)"
calls="$(import_calls)"
[[ "${calls}" == "GET /backups" ]] || fail "a restart asked the Supervisor more than the sweep: ${calls}"
in_addon 'test -z "$(find /data/outpost -name "*.lock")"' || fail "a lock file was left in /data/outpost"
pass "with the option on, the startup import waits for the Supervisor, runs once (${made} backups), and later starts are quiet"

# 10. Absent at the first start: recorded, and not looked for again.
docker volume create "${volume}-3" >/dev/null
rm -f "${work}/requests.jsonl"
scenario '.installed = [$self]'
start_addon "${volume}-3" --env IMPORT_TERMINAL_ADDONS=true
for _ in $(seq 1 30); do
    [[ "$(docker logs "${addon}" 2>&1 | grep -c 'not installed from this repository')" == "2" ]] && break
    sleep 1
done
rm -f "${work}/requests.jsonl"
docker restart -t 5 "${addon}" >/dev/null
wait_log 'Listening on http' 90
sleep 5
calls="$(import_calls)"
[[ "${calls}" == "GET /backups" ]] || fail "a restart looked for absent sources again: ${calls}"
pass "a source absent at the first start is recorded, and later starts don't look again"

echo "All import checks passed"
