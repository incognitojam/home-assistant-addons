#!/usr/bin/env bash
# jq expressions and commands run in the add-on are single-quoted on purpose.
# shellcheck disable=SC2016
# Test of outpost-import, the import from the terminal add-ons, run on the
# host with Docker:
#   IMAGE=local/outpost:test outpost/tests/import.sh
#
# The add-on runs with a fake Supervisor (tests/fake_supervisor.py) on a
# private Docker network under the name "supervisor", serving backups built
# in the Supervisor's layout by tests/make_backup.py.
set -euo pipefail

: "${IMAGE:?Set IMAGE to the image to test}"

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
work="$(mktemp -d)"
chmod 777 "${work}"
containers=()

cleanup() {
    local status=$?
    if (( status != 0 )); then
        for c in "${containers[@]}"; do
            echo "::group::Logs of ${c}"
            docker logs "${c}" 2>&1 | tail -60 || true
            echo "::endgroup::"
        done
        echo "::group::Fake Supervisor requests"
        tail -40 "${work}/requests.jsonl" 2>/dev/null || true
        echo "::endgroup::"
    fi
    for c in "${containers[@]}"; do
        docker rm -f "${c}" >/dev/null 2>&1 || true
    done
    docker volume rm -f "${volume}" "${volume}-2" >/dev/null 2>&1 || true
    docker network rm "${network}" >/dev/null 2>&1 || true
    rm -rf "${work}"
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

# scenario '<jq expression over the base scenario>'; $self, $claude, $codex
# and $foreign are jq variables.
scenario() {
    rm -f "${work}/scenario.json"
    jq -n --arg self "${self_slug}" --arg token "${token}" \
        --arg claude "${claude_slug}" --arg codex "${codex_slug}" --arg foreign "${foreign_claude}" \
        "{self: \$self, token: \$token, installed: [\$self, \$claude, \$codex, \$foreign],
          archives: {(\$claude): \"claude.tar\", (\$codex): \"codex.tar\", (\$foreign): \"claude.tar\"}} | ${1:-.}" \
        > "${work}/scenario.json"
}

backup() {
    docker run --rm --volume "${work}:/work" --volume "${here}:/tests:ro" --entrypoint python3 "${IMAGE}" \
        -I /tests/make_backup.py "/work/$1" "$2" "$3"
}

# Run outpost-import in the add-on; its output goes to ${work}/out.
run_import() {
    local status=0
    docker exec "${addon}" outpost-import "$@" > "${work}/out" 2>&1 || status=$?
    # Strip bashio's colours and timestamps for matching.
    sed -i -E 's/\x1b\[[0-9;]*m//g' "${work}/out"
    return "${status}"
}

out_has() {
    grep -qF -e "$1" "${work}/out" || fail "expected in the output: $1"$'\n'"$(cat "${work}/out")"
}

# The fake Supervisor runs as root, so replace its files rather than
# writing into them.
set_backups() {
    rm -f "${work}/backups.json"
    cat > "${work}/backups.json"
}

backups_left() {
    jq 'length' "${work}/backups.json"
}

creates() {
    grep -c '"path": "/backups/new/partial"' "${work}/requests.jsonl" || true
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
    in_addon 'ls -A /data/outpost' | grep -E '^import-(claude|codex)|^import-error' \
        && fail "staging leftovers in /data/outpost"
    return 0
}

docker network create "${network}" >/dev/null
docker volume create "${volume}" >/dev/null
cp "${here}/fake_supervisor.py" "${work}/"
backup claude.tar "${claude_slug}" claude
backup codex.tar "${codex_slug}" codex
backup malicious.tar "${claude_slug}" malicious
backup encrypted.tar "${claude_slug}" encrypted
backup corrupt.tar "${codex_slug}" corrupt
set_backups <<< '[]'
scenario

containers+=("${fake}")
docker run --detach --name "${fake}" --network "${network}" --network-alias supervisor \
    --volume "${work}:/fake" --entrypoint python3 "${IMAGE}" -I /fake/fake_supervisor.py /fake >/dev/null

containers+=("${addon}")
docker run --detach --name "${addon}" --network "${network}" \
    --env "SUPERVISOR_TOKEN=${token}" --volume "${volume}:/data" "${IMAGE}" >/dev/null
for _ in $(seq 1 90); do
    grep -q 'Listening on http' <<< "$(docker logs "${addon}" 2>&1)" && break
    sleep 1
done
grep -q 'Listening on http' <<< "$(docker logs "${addon}" 2>&1)" || fail "the add-on did not start"
grep -q 'Import' <<< "$(docker logs "${addon}" 2>&1)" && fail "the import ran at startup with the option off"
pass "with the option off, nothing is imported at startup"

# 1. Neither source installed from this repository; another repository's
# claude_terminal is, and must not be backed up.
scenario '.installed = [$self, $foreign]'
run_import || fail "a run with no sources failed: $(cat "${work}/out")"
out_has "claude_terminal: not installed from this repository, nothing to import"
out_has "codex_terminal: not installed from this repository, nothing to import"
[[ "$(creates)" == "0" ]] || fail "a backup was requested with no source installed"
grep -q "${foreign_claude}" "${work}/requests.jsonl" && fail "another repository's add-on was touched"
pass "absent sources are reported, and another repository's add-on is left alone"

# 2. Dry run: backups are made and deleted, nothing is written.
scenario
before="$(tree_sum)"
run_import --dry-run || fail "the dry run failed: $(cat "${work}/out")"
out_has "${claude_slug}: would import 5 new file(s) and 0 renamed copie(s)"
out_has "${codex_slug}: would import 5 new file(s) and 0 renamed copie(s)"
[[ "$(tree_sum)" == "${before}" ]] || fail "the dry run changed files"
[[ "$(creates)" == "2" ]] || fail "expected 2 backups for the dry run, got $(creates)"
no_leftovers
in_addon 'test ! -e /data/outpost/imports.json' || fail "a dry run recorded an import"
pass "a dry run reports what it would import, writes nothing and deletes its backups"

# The requests outpost-import made are the ones the Supervisor documents.
jq -e -s --arg c "${claude_slug}" '
    [.[] | select(.path == "/backups/new/partial") | .body][0]
    | .addons == [$c] and .homeassistant == false and .compressed == true
      and (has("password") | not) and .location == null and (has("folders") | not)
      and (.name | startswith("outpost-import-tmp-claude_terminal-"))' "${work}/requests.jsonl" >/dev/null \
    || fail "unexpected backup request: $(grep -m1 new/partial "${work}/requests.jsonl")"
jq -e -s 'all(.auth)' "${work}/requests.jsonl" >/dev/null || fail "a request lacked the Supervisor token"
pass "the backup request is for one add-on, unencrypted, local, and authenticated"

# 3. Import both.
run_import || fail "the import failed: $(cat "${work}/out")"
out_has "${claude_slug}: imported 5 new file(s) and 0 renamed copie(s)"
out_has "${codex_slug}: imported 5 new file(s) and 0 renamed copie(s)"
out_has "${claude_slug}: memory files: MEMORY.md, lights.md"
out_has "${codex_slug}: memory files: MEMORY.md, memory_summary.md, 2026-11-01.md"
out_has "${claude_slug}: left out 1 sign-in or configuration file(s)"
out_has "Signing in is not carried over"
expected="$(cat <<'EOF'
.claude/projects/-config/0b2f9c1e-1111-4222-8333-944455556666.jsonl
.claude/projects/-config/0b2f9c1e-1111-4222-8333-944455556666/subagents/agent-a1.jsonl
.claude/projects/-config/0b2f9c1e-1111-4222-8333-944455556666/tool-results/toolu_01.txt
.claude/projects/-config/memory/MEMORY.md
.claude/projects/-config/memory/lights.md
.codex/archived_sessions/rollout-2026-10-01T09-00-00-01a0aaaa-0000-7000-8000-000000000000.jsonl
.codex/memories/MEMORY.md
.codex/memories/memory_summary.md
.codex/memories/rollout_summaries/2026-11-01.md
.codex/sessions/2026/11/01/rollout-2026-11-01T10-00-00-01a1a68b-d103-79f0-99d2-6b90f815e889.jsonl
EOF
)"
got="$(in_addon 'cd /data/home && find .claude/projects .codex/sessions .codex/archived_sessions .codex/memories -type f | sort')"
[[ "${got}" == "${expected}" ]] || fail "unexpected imported files:"$'\n'"${got}"
in_addon "grep -qF '${transcript}' /data/home/.claude/projects/-config/0b2f9c1e-1111-4222-8333-944455556666.jsonl" \
    || fail "an imported transcript lost its content"
in_addon "[ \"\$(stat -c %a /data/home/.claude/projects/-config/memory/MEMORY.md)\" = 600 ]" \
    || fail "imported files are not private"
in_addon "[ \$(( \$(date +%s) - \$(stat -c %Y /data/home/.claude/projects/-config/memory/MEMORY.md) )) -gt 3600 ]" \
    || fail "imported files did not keep their modification time"
pass "session history and memory of both add-ons are imported"

if in_addon "grep -rlF '${secret}' /data/home /data/outpost /data/npm /data/.config /data/.local 2>/dev/null"; then
    fail "sign-in, configuration or other files were imported"
fi
in_addon 'test ! -e /data/home/.claude/.credentials.json && test ! -e /data/home/.claude.json && test ! -e /data/home/.codex/auth.json && test ! -e /data/home/.codex/config.toml' \
    || fail "a credential file exists after the import"
pass "credentials, configuration, other projects and binaries in the backup are not imported"

for leak in "${transcript}" "${secret}" "${token}"; do
    grep -qF -e "${leak}" "${work}/out" && fail "the output contains ${leak}"
done
no_leftovers
jq -e --arg c claude_terminal --arg x codex_terminal '.[$c].files == 5 and .[$x].files == 5' \
    <<< "$(in_addon 'cat /data/outpost/imports.json')" >/dev/null || fail "the import was not recorded"
pass "the output holds no contents or tokens, and backups and staging files are gone"

# 4. A second run changes nothing.
before="$(tree_sum)"
run_import || fail "the second run failed: $(cat "${work}/out")"
out_has "${claude_slug}: imported 0 new file(s) and 0 renamed copie(s), 0B; 5 were already here"
out_has "${codex_slug}: imported 0 new file(s) and 0 renamed copie(s), 0B; 5 were already here"
[[ "$(tree_sum)" == "${before}" ]] || fail "the second run changed files"
no_leftovers
pass "a second run is a no-op"

# 5. Outpost's own MEMORY.md differs: it is kept, and the incoming one is
# saved alongside. Running again adds nothing.
in_addon 'printf "Outpost memory\n" > /data/home/.claude/projects/-config/memory/MEMORY.md'
run_import --only claude || fail "the clash run failed: $(cat "${work}/out")"
out_has "${claude_slug}: imported 0 new file(s) and 1 renamed copie(s)"
out_has "saved alongside, not merged: MEMORY.md.from-claude_terminal"
in_addon 'grep -qx "Outpost memory" /data/home/.claude/projects/-config/memory/MEMORY.md' \
    || fail "Outpost's MEMORY.md was overwritten"
in_addon 'grep -qF "living room scenes" /data/home/.claude/projects/-config/memory/MEMORY.md.from-claude_terminal' \
    || fail "the incoming MEMORY.md was not saved alongside"
before="$(tree_sum)"
run_import --only claude || fail "the repeated clash run failed"
out_has "${claude_slug}: imported 0 new file(s) and 0 renamed copie(s)"
[[ "$(tree_sum)" == "${before}" ]] || fail "a repeated clash run changed files"
grep -q '"path": "/backups/new/partial", "body": {[^}]*codex' <(tail -n 6 "${work}/requests.jsonl") \
    && fail "--only claude backed up codex_terminal"
pass "a clashing file is kept and the incoming one saved with a suffix, once"

# 6. A malicious archive: links, devices and escaping paths are refused.
in_addon 'rm -rf /data/home/.claude/projects/-config'
scenario '.archives[$claude] = "malicious.tar"'
run_import --only claude || fail "the malicious-archive run failed: $(cat "${work}/out")"
out_has "ignored 7 unsafe archive entr(y/ies)"
out_has "${claude_slug}: imported 6 new file(s)"
in_addon 'test ! -e /tmp/traversal-pwned && test ! -e /tmp/traversal2-pwned && test ! -e /tmp/absolute-pwned && test ! -e /tmp/through-link.md && test ! -e /traversal-pwned' \
    || fail "a file was written outside the target folder"
in_addon 'test -z "$(find /data/home/.claude /data/home/.codex ! -type f ! -type d)"' \
    || fail "a link or special file was created"
in_addon 'test -d /data/home/.claude/projects/-config/memory/escape && test ! -L /data/home/.claude/projects/-config/memory/escape' \
    || fail "a file was written through an archive link"
in_addon "! grep -rqF '${secret}' /data/home" || fail "a link target's content was imported"
no_leftovers
pass "a malicious archive's links, devices and path traversal are refused"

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
pass "a refused backup is reported"

# A leftover from an interrupted run is deleted; the owner's backups stay.
scenario
jq -n '[{slug: "aaaa1111", name: "outpost-import-tmp-claude_terminal-0123456789ab", date: "2026-01-01", type: "partial", protected: false, addons: []},
        {slug: "bbbb2222", name: "Nightly", date: "2026-01-01", type: "full", protected: true, addons: []}]' | set_backups
run_import --only codex || fail "the run with a leftover failed: $(cat "${work}/out")"
out_has "deleted temporary backup aaaa1111"
jq -e 'map(.slug) == ["bbbb2222"]' "${work}/backups.json" >/dev/null || fail "unexpected backups: $(cat "${work}/backups.json")"
set_backups <<< '[]'
pass "a leftover temporary backup is deleted and the owner's backups are kept"

# Not enough space: checked before any backup is made. (with-contenv empties
# the environment unless S6_KEEP_ENV is set.)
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
pass "an unreachable Supervisor is reported"

# 8. At startup with the option on: imports once, and a restart repeats
# nothing.
docker rm -f "${addon}" >/dev/null
docker volume create "${volume}-2" >/dev/null
set_backups <<< '[]'
rm -f "${work}/requests.jsonl"
scenario
docker run --detach --name "${addon}" --network "${network}" \
    --env "SUPERVISOR_TOKEN=${token}" --env IMPORT_TERMINAL_ADDONS=true \
    --volume "${volume}-2:/data" "${IMAGE}" >/dev/null
for _ in $(seq 1 120); do
    grep -q 'Import: done' <<< "$(docker logs "${addon}" 2>&1)" && break
    sleep 1
done
logs="$(docker logs "${addon}" 2>&1)"
grep -qF "${codex_slug}: imported 5 new file(s)" <<< "${logs}" || fail "the startup import did not run"
grep -qF "${claude_slug}: imported 5 new file(s)" <<< "${logs}" || fail "the startup import did not import Claude"
[[ "$(backups_left)" == "0" ]] || fail "the startup import left backups"
docker restart -t 5 "${addon}" >/dev/null
for _ in $(seq 1 90); do
    [[ "$(docker logs "${addon}" 2>&1 | grep -c 'already imported')" == "2" ]] && break
    sleep 1
done
[[ "$(docker logs "${addon}" 2>&1 | grep -c 'already imported')" == "2" ]] || fail "a restart did not skip the done imports"
[[ "$(creates)" == "2" ]] || fail "a restart made new backups ($(creates) in total)"
pass "with the option on, the import runs once at startup and not again after a restart"

echo "All import checks passed"
