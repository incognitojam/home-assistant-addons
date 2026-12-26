#!/usr/bin/env bash
# Startup test for the Outpost image, run on the host with Docker:
#   IMAGE=local/outpost:test outpost/tests/startup.sh
#
# Needs no Supervisor, credentials or T3 account. It checks that the image's
# T3 Code is copied into /data and started through T3 Code's launcher, which
# offers self-update, that a version already in /data wins over the image's,
# that a killed server stops the container non-zero and a stop is clean, that
# the server keeps its identity and /config project when the container is
# replaced, answers nothing outside the container with
# LAN access off, rejects unauthenticated requests with it on, and exports
# the Claude token option without logging it.
set -euo pipefail

: "${IMAGE:?Set IMAGE to the image to test}"

run_id="outpost-test-$$"
volume="${run_id}-data"
config_volume="${run_id}-config"
containers=()
# A synthetic token, pasted with spaces as if it wrapped in a terminal.
token="sk-ant-oat01-ci-synthetic-token"
pasted_token="  ${token:0:12} ${token:12} "

cleanup() {
    local status=$?
    if (( status != 0 )); then
        for c in "${containers[@]}"; do
            echo "::group::Logs of ${c}"
            docker logs "${c}" 2>&1 | sed -E "s/${token}/<TOKEN>/g" | tail -80 || true
            echo "::endgroup::"
        done
    fi
    for c in "${containers[@]}"; do
        docker rm -f "${c}" >/dev/null 2>&1 || true
    done
    docker volume rm -f "${run_id}-data" "${run_id}-data2" "${run_id}-data3" "${run_id}-data4" "${config_volume}" >/dev/null 2>&1 || true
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

# Start the add-on with its port published on a random loopback host port.
start() {
    local name="$1"
    shift
    containers+=("${name}")
    docker run --detach --name "${name}" \
        --publish 127.0.0.1::3773 \
        --volume "${volume}:/data" --volume "${config_volume}:/config" \
        "$@" "${IMAGE}" >/dev/null
}

wait_for_log() {
    local name="$1" pattern="$2" timeout="${3:-90}"
    for _ in $(seq 1 "${timeout}"); do
        if grep -qE -e "${pattern}" <<< "$(docker logs "${name}" 2>&1)"; then
            return 0
        fi
        if [[ "$(docker inspect --format '{{.State.Running}}' "${name}")" != "true" ]]; then
            fail "${name} exited while waiting for: ${pattern}"
        fi
        sleep 1
    done
    fail "${name} did not log '${pattern}' within ${timeout}s"
}

host_port() {
    docker port "$1" 3773/tcp | head -n 1 | sed 's/.*://'
}

# The environment id and the projects, read inside the container through the
# server's API with a short-lived read-only session.
identity() {
    docker exec "$1" bash -c '
        session=$(t3 auth session issue --scope orchestration:read --ttl 2m --json)
        bearer=$(jq -r .token <<< "$session")
        projects=$(curl -fsS -H "Authorization: Bearer ${bearer}" http://127.0.0.1:3773/api/projects)
        t3 auth session revoke "$(jq -r .sessionId <<< "$session")" >/dev/null
        jq -c --arg env "$(cat /data/t3/userdata/environment-id)" \
            "{environment: \$env, projects: [.projects[] | select(.deletedAt == null) | {id, workspaceRoot}]}" <<< "$projects"
    '
}

# The environment name and the /config project's title, as JSON.
names() {
    docker exec "$1" bash -c '
        session=$(t3 auth session issue --scope orchestration:read --ttl 2m --json)
        bearer=$(jq -r .token <<< "$session")
        projects=$(curl -fsS -H "Authorization: Bearer ${bearer}" http://127.0.0.1:3773/api/projects)
        t3 auth session revoke "$(jq -r .sessionId <<< "$session")" >/dev/null
        jq -c --arg env "$(jq -r ".environmentName // empty" /data/t3/userdata/settings.json)" \
            "{environment: \$env, project: ([.projects[] | select(.workspaceRoot == \"/config\" and .deletedAt == null)][0].title)}" <<< "$projects"
    '
}

# HTTP status of the web client (or, with a second argument, of the health
# check on that port) at the container's own address, from a sibling
# container: 000 when nothing answers.
sibling_probe() {
    local ip
    ip="$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$1")"
    [[ -n "${ip}" ]] || fail "could not read the address of $1"
    docker run --rm --entrypoint curl "${IMAGE}" \
        -s --max-time 10 -o /dev/null -w '%{http_code}' "http://${ip}:${2:-3773}/" 2>/dev/null || true
}

docker volume create "${volume}" >/dev/null
docker volume create "${config_volume}" >/dev/null

# 1. Fresh /data, no access route, a Claude token from the environment.
start "${run_id}-a" --env "CLAUDE_CODE_OAUTH_TOKEN=${pasted_token}"
wait_for_log "${run_id}-a" 'Listening on http://127\.0\.0\.1:3773'
pass "server is ready from an empty /data"

# The image's T3 Code is the seed: copied, complete, into the launcher's
# versions directory, which the launcher selects and runs from.
seed="$(docker exec "${run_id}-a" printenv OUTPOST_T3_SEED_VERSION)"
docker exec "${run_id}-a" bash -c '
    v="$1"
    [ "$(cat "/data/t3/runtime/versions/${v}/.install-complete")" = "$v" ] \
        && [ -x "/data/t3/runtime/versions/${v}/t3" ] \
        && [ "$(jq -r .activeVersion /data/t3/runtime/service-state.json)" = "$v" ] \
        && [ -z "$(ls -A /data/t3/runtime/versions | grep -vx "$v")" ] \
        && pgrep -fx "/data/t3/runtime/versions/${v}/t3 __service-launcher" >/dev/null \
        && pgrep -fx "/data/t3/runtime/versions/${v}/t3 serve" >/dev/null
' _ "${seed}" || fail "the image's T3 Code ${seed} was not copied into /data and started through the launcher"
pass "the image's T3 Code ${seed} is copied into /data and runs under T3 Code's launcher"

# What the T3 Code app reads to offer a server update.
capability() {
    docker exec "$1" curl -fsS --max-time 10 http://127.0.0.1:3773/.well-known/t3/environment \
        | jq -r '.capabilities.serverSelfUpdate // "none"'
}
got="$(capability "${run_id}-a")"
[[ "${got}" == "boot-service" ]] || fail "the server does not advertise self-update: ${got}"
pass "the server advertises self-update"

wait_for_log "${run_id}-a" 'Naming: /config project is now' 90
first="$(identity "${run_id}-a")"
jq -e '.projects | length == 1 and .[0].workspaceRoot == "/config"' <<< "${first}" >/dev/null \
    || fail "expected one /config project, got ${first}"
pass "/config is registered as the only project"

port="$(host_port "${run_id}-a")"
if curl -sS --max-time 5 -o /dev/null "http://127.0.0.1:${port}/" 2>/dev/null; then
    fail "with LAN access off, the published port answered"
fi
code="$(sibling_probe "${run_id}-a")"
[[ "${code}" == "000" ]] || fail "with LAN access off, the container address answered ${code}"
pass "with LAN access off, nothing answers from outside the container"

code="$(sibling_probe "${run_id}-a" 3774)"
[[ "${code}" == "200" ]] || fail "with LAN access off, the watchdog health check answered ${code}"
pass "with LAN access off, the watchdog health check reports healthy"

docker exec "${run_id}-a" bash -c '
    pid=$(pgrep -f "/t3 serve\$" | head -n 1)
    tr "\0" "\n" < "/proc/${pid}/environ" | grep -qx "CLAUDE_CODE_OAUTH_TOKEN='"${token}"'"
' || fail "the T3 server's environment lacks the whitespace-stripped token"
logs="$(docker logs "${run_id}-a" 2>&1)"
grep -qF -e 'Claude authentication: long-lived token' <<< "${logs}" \
    || fail "the log does not report token authentication"
# Check for the part after the space the token was pasted with, so a
# whitespace-stripped copy and the pasted halves are both caught.
if grep -qF -e "${token:12}" <<< "${logs}"; then
    fail "the token appears in the add-on log"
fi
cmdlines="$(docker exec "${run_id}-a" bash -c 'for f in /proc/[0-9]*/cmdline; do tr "\0" " " < "$f"; echo; done' 2>/dev/null)"
if grep -qF -e "${token:12}" <<< "${cmdlines}"; then
    fail "the token appears on a process command line"
fi
pass "the Claude token is exported to T3 Code and not logged"

grep -qF -e 'No access route is configured' <<< "${logs}" \
    || fail "with no access route, the log does not say so"
if grep -qF -e 'Pairing code' <<< "${logs}"; then
    fail "a pairing code was created with no access route"
fi
if grep -q -e 'token=' <<< "${logs}"; then
    fail "a pairing URL with a token appears in the log"
fi
pass "with no access route, no pairing code is created and T3's pairing URL is masked"

# The add-on leaves T3 Code's default access mode to T3 Code.
mode="$(docker exec "${run_id}-a" jq -r '.defaultRuntimeMode // "unset"' /data/t3/userdata/settings.json)"
[[ "${mode}" == "unset" ]] || fail "a fresh install has defaultRuntimeMode '${mode}', expected it unset"
docker exec "${run_id}-a" test ! -e /data/outpost/runtime-mode-set \
    || fail "a fresh install has the old access-mode marker"
wait_for_log "${run_id}-a" 'Naming: /config project icon set' 60
sessions="$(docker exec "${run_id}-a" t3 auth session list --json \
    | jq '[(if type == "array" then .[] else .sessions[] end) | select(.client.label? == "Outpost naming")] | length')"
[[ "${sessions}" == "0" ]] || fail "${sessions} naming session(s) left active"
pass "the default access mode is left to T3 Code, and the naming sessions are revoked"

got="$(names "${run_id}-a")"
[[ "${got}" == '{"environment":"Home Assistant","project":"Home Assistant"}' ]] \
    || fail "expected the default name for the environment and project, got ${got}"
pass "the environment and project get the default name"

git_setup="$(docker exec "${run_id}-a" bash -c 'export HOME=/data/home; printf "%s|%s|%s" "$(git config --global user.name)" "$(git config --global user.email)" "$(git config --global --get-all safe.directory | tr "\n" " ")"')"
[[ "${git_setup}" == "Outpost|outpost@local|/config " ]] \
    || fail "expected git's default identity and safe.directory /config, got ${git_setup}"
# An identity set by the owner or an agent survives the next start.
docker exec "${run_id}-a" bash -c 'export HOME=/data/home; git config --global user.name "Owner Name"'
pass "git gets a default identity and trusts /config"

for args in "update" "--base-dir /tmp/elsewhere update" "up" "service install" "install" "uninstall"; do
    # shellcheck disable=SC2086 # split the argument list on purpose
    if docker exec "${run_id}-a" t3 ${args} >/dev/null 2>&1; then
        fail "the t3 wrapper allowed: t3 ${args}"
    fi
done
docker exec "${run_id}-a" t3 --version >/dev/null || fail "the t3 wrapper refused t3 --version"
pass "the t3 wrapper refuses update, install, uninstall, up and service, also after global flags"

docker exec "${run_id}-a" bash -c '
    grep -qF "Home Assistant add-on environment" /data/home/.claude/rules/home-assistant.md \
        && grep -qF "Home Assistant add-on environment" /data/home/.codex/AGENTS.md
' || fail "the agent guidance is not installed for Claude Code and Codex"
pass "the agent guidance is installed for Claude Code and Codex"

# A global npm install lands in /data/npm, and its command is on the PATH the
# server gives agents, after the system directories. The package is local, so
# no network is needed.
docker exec "${run_id}-a" bash -c '
    mkdir -p /tmp/outpost-npm-test/bin
    printf "{\"name\":\"outpost-npm-test\",\"version\":\"1.0.0\",\"bin\":{\"outpost-npm-test\":\"bin/cli.js\"}}" > /tmp/outpost-npm-test/package.json
    printf "#!/usr/bin/env node\nconsole.log(\"npm-ok\")\n" > /tmp/outpost-npm-test/bin/cli.js
    NPM_CONFIG_PREFIX=/data/npm npm install -g --no-audit --no-fund /tmp/outpost-npm-test >/dev/null 2>&1
    pid=$(pgrep -f "/t3 serve\$" | head -n 1)
    agent_path=$(tr "\0" "\n" < "/proc/${pid}/environ" | sed -n "s/^PATH=//p")
    [ "$(PATH="$agent_path" outpost-npm-test)" = "npm-ok" ] \
        && [ "$(PATH="$agent_path" command -v outpost-npm-test)" = "/data/npm/bin/outpost-npm-test" ]
' || fail "a global npm install did not land in /data/npm on the agents' PATH"
pass "global npm installs land in /data/npm and are on the agents' PATH"

# The owner renames both in T3 Code; the add-on must keep those names.
docker exec "${run_id}-a" bash -c 't3 environment name -- "Owner Env" && t3 project rename -- /config "Owner Project"' >/dev/null

# Before the next start, the owner:
# - keeps their git identity in an included file only,
# - has their own Codex AGENTS.md,
# - and executables that would shadow the image's tools are planted in both
#   user-writable PATH directories. Each records that it ran, then fails.
docker exec "${run_id}-a" bash -c '
    printf "[include]\n\tpath = /data/home/.gitconfig-owner\n[safe]\n\tdirectory = /config\n" > /data/home/.gitconfig
    printf "[user]\n\tname = Owner Name\n\temail = owner@example.invalid\n" > /data/home/.gitconfig-owner
    printf "# The owner'"'"'s own Codex instructions\n" > /data/home/.codex/AGENTS.md
    for dir in /data/npm/bin /data/home/.local/bin; do
        for tool in t3 git jq curl node npm ha timeout; do
            printf "#!/bin/sh\necho %s >> /data/shadowed-tools-ran\nexit 1\n" "${dir}/${tool}" > "${dir}/${tool}"
            chmod +x "${dir}/${tool}"
        done
    done
'

# The server dies: the launcher exits, and the container exits with it,
# non-zero, for Home Assistant's Watchdog to start it again.
docker exec "${run_id}-a" pkill -KILL -f '/t3 serve$'
for _ in $(seq 1 30); do
    [[ "$(docker inspect --format '{{.State.Running}}' "${run_id}-a")" == "false" ]] && break
    sleep 1
done
got="$(docker inspect --format '{{.State.Running}} {{.State.ExitCode}}' "${run_id}-a")"
[[ "${got}" == false* && "${got}" != "false 0" ]] \
    || fail "after the server was killed, expected the container to exit non-zero, got: ${got}"
grep -qE 'T3 Code stopped \(exit code [1-9]' <<< "$(docker logs "${run_id}-a" 2>&1)" \
    || fail "the log does not say T3 Code stopped with its exit code"
pass "a killed server stops the container with a non-zero exit code"

# 2. Replace the container on the same /data. The token now comes from
# /data/options.json, the file the Supervisor writes, not the environment.
docker rm -f "${run_id}-a" >/dev/null
docker run --rm --volume "${volume}:/data" --entrypoint bash "${IMAGE}" -c \
    "jq -n --arg t '${pasted_token}' '{t3_connect_email: \"\", lan_access: false, claude_code_oauth_token: \$t}' > /data/options.json" \
    >/dev/null 2>&1
start "${run_id}-b"
wait_for_log "${run_id}-b" 'Listening on http://127\.0\.0\.1:3773'
wait_for_log "${run_id}-b" 'Naming: keeping the /config project title' 90
second="$(identity "${run_id}-b")"
[[ "${second}" == "${first}" ]] || fail "identity or project changed: ${first} -> ${second}"
pass "a replaced container keeps its environment id and /config project"

docker exec "${run_id}-b" bash -c '
    pid=$(pgrep -f "/t3 serve\$" | head -n 1)
    tr "\0" "\n" < "/proc/${pid}/environ" | grep -qx "CLAUDE_CODE_OAUTH_TOKEN='"${token}"'"
' || fail "the token from /data/options.json did not reach T3 Code"
logs="$(docker logs "${run_id}-b" 2>&1)"
if grep -qF -e "${token:12}" <<< "${logs}"; then
    fail "the token from /data/options.json appears in the add-on log"
fi
pass "the Claude token is read from /data/options.json"

grep -qF -e 'Naming: keeping the environment name set in T3 Code' <<< "${logs}" \
    || fail "the add-on did not keep the owner's environment name"
got="$(names "${run_id}-b")"
[[ "${got}" == '{"environment":"Owner Env","project":"Owner Project"}' ]] \
    || fail "expected the owner's names to survive a restart, got ${got}"
pass "names the owner set in T3 Code survive a restart while the option is unchanged"

git_setup="$(docker exec "${run_id}-b" bash -c 'export HOME=/data/home; printf "%s|%s|%s" "$(git config --global --includes user.name)" "$(git config --global --includes --get-all safe.directory | wc -l)" "$(git config --global --get-all user.name | wc -l)"')"
[[ "${git_setup}" == "Owner Name|1|0" ]] \
    || fail "expected the owner's included git identity kept, one safe.directory and no identity added, got ${git_setup}"
pass "a git identity held in an included file is kept, and safe.directory isn't duplicated"

docker exec "${run_id}-b" grep -qx "# The owner's own Codex instructions" /data/home/.codex/AGENTS.md \
    || fail "the owner's Codex AGENTS.md was overwritten"
pass "the owner's own Codex AGENTS.md is kept"

if docker exec "${run_id}-b" test -e /data/shadowed-tools-ran; then
    fail "the add-on ran planted executables: $(docker exec "${run_id}-b" cat /data/shadowed-tools-ran | tr '\n' ' ')"
fi
resolved="$(docker exec "${run_id}-b" bash -c '
    pid=$(pgrep -f "/t3 serve\$" | head -n 1)
    agent_path=$(tr "\0" "\n" < "/proc/${pid}/environ" | sed -n "s/^PATH=//p")
    for tool in t3 git jq curl node npm ha; do printf "%s " "$(PATH="$agent_path" command -v "$tool")"; done
')"
[[ "${resolved}" == "/usr/local/bin/t3 /usr/bin/git /usr/bin/jq /usr/bin/curl /usr/bin/node /usr/bin/npm /usr/bin/ha " ]] \
    || fail "with shadowing executables in /data, agents would run: ${resolved}"
pass "executables planted in /data don't shadow the image's tools, for the add-on or its agents"

# 3. LAN access on, and environment_name changed to an awkward value (spaces
# around it, a leading "-", quotes): the option wins over the owner's
# renames, trimmed.
docker rm -f "${run_id}-b" >/dev/null
start "${run_id}-c" --env LAN_ACCESS=true --env 'ENVIRONMENT_NAME=  -Test "Outpost"  '
wait_for_log "${run_id}-c" 'Listening on http://0\.0\.0\.0:3773'
wait_for_log "${run_id}-c" 'Naming: /config project is now' 90
got="$(names "${run_id}-c")"
[[ "${got}" == '{"environment":"-Test \"Outpost\"","project":"-Test \"Outpost\""}' ]] \
    || fail "expected a changed environment_name to rename both, got ${got}"
pass "changing environment_name renames the environment and project"

port="$(host_port "${run_id}-c")"
code="$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${port}/api/projects")"
[[ "${code}" == "401" ]] || fail "an unauthenticated API request returned ${code}, expected 401"
code="$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${port}/")"
[[ "${code}" == "200" ]] || fail "the web client returned ${code}, expected 200"
# Positive control for the probe used with LAN access off.
code="$(sibling_probe "${run_id}-c")"
[[ "${code}" == "200" ]] || fail "with LAN access on, the container address answered ${code}, expected 200"
pass "with LAN access on, the server answers and rejects unauthenticated API requests"

# The health check: healthy with LAN access on, unhealthy while the server is
# stopped (the container keeps running), healthy again once it continues.
code="$(sibling_probe "${run_id}-c" 3774)"
[[ "${code}" == "200" ]] || fail "with LAN access on, the watchdog health check answered ${code}"
docker exec "${run_id}-c" pkill -STOP -f '/t3 serve$'
code="$(sibling_probe "${run_id}-c" 3774)"
docker exec "${run_id}-c" pkill -CONT -f '/t3 serve$'
[[ "${code}" == "503" ]] || fail "with the server stopped, the watchdog health check answered ${code}, expected 503"
code="$(sibling_probe "${run_id}-c" 3774)"
[[ "${code}" == "200" ]] || fail "after the server continued, the watchdog health check answered ${code}"
pass "the watchdog health check follows the server"

# T3 Code holds a sleep lock with systemd-inhibit while agents work; the
# stand-in runs its command, which prints one line once the lock is held.
got="$(docker exec "${run_id}-c" systemd-inhibit --what=sleep "--who=T3 Code" --mode=block sh -c 'echo held-$0' 1)"
[[ "${got}" == "held-1" ]] || fail "the systemd-inhibit stand-in printed '${got}'"
pass "the systemd-inhibit stand-in runs T3 Code's command"

wait_for_log "${run_id}-c" 'Pairing code \(single use' 60
pass "with LAN access on, a pairing code is logged"

# 4. A second, fresh /data as an early trial install left it: an environment
# named by the add-on's old instance-name scheme, no naming state yet, and
# the owner's own choice of Full access as the default mode. The option is
# too long to use.
docker rm -f "${run_id}-c" >/dev/null
volume="${run_id}-data2"
docker volume create "${volume}" >/dev/null
docker run --rm --volume "${volume}:/data" --entrypoint bash "${IMAGE}" -c '
    mkdir -p /data/t3/userdata
    printf "{\"environmentName\":\"1 Example Street (Home Assistant)\",\"defaultRuntimeMode\":\"full-access\"}" > /data/t3/userdata/settings.json
' >/dev/null 2>&1
start "${run_id}-d" --env "ENVIRONMENT_NAME=$(printf 'x%.0s' $(seq 1 70))"
wait_for_log "${run_id}-d" 'Listening on http://127\.0\.0\.1:3773'
wait_for_log "${run_id}-d" 'Naming: /config project is now' 90
logs="$(docker logs "${run_id}-d" 2>&1)"
grep -qF -e 'environment_name is longer than 64 characters' <<< "${logs}" \
    || fail "an over-long environment_name was not reported"
got="$(names "${run_id}-d")"
[[ "${got}" == '{"environment":"Home Assistant","project":"Home Assistant"}' ]] \
    || fail "expected an over-long name to fall back and the legacy name to be replaced, got ${got}"
pass "an over-long environment_name falls back to the default, and a legacy trial name is replaced"

mode="$(docker exec "${run_id}-d" jq -r '.defaultRuntimeMode // empty' /data/t3/userdata/settings.json)"
[[ "${mode}" == "full-access" ]] || fail "the owner's default mode was changed to '${mode}'"
pass "an access mode the owner already chose is not changed"

# 5. State from earlier trial builds, kept as /data/t3-code-* files: each is
# moved to /data/outpost and still honoured, and a second start moves nothing.
# - the access-mode marker, with the "auto" default a trial build once saved:
#   the marker is only moved, and the saved "auto" is left alone;
# - names.json: environment_name was "Applied Before" and now is the default,
#   so the add-on must rename;
# - options-seen.json: a token was set last time and isn't now, so the log
#   must warn;
# - connect.json: just moved.
docker rm -f "${run_id}-d" >/dev/null
volume="${run_id}-data3"
docker volume create "${volume}" >/dev/null
docker run --rm --volume "${volume}:/data" --entrypoint bash "${IMAGE}" -c '
    mkdir -p /data/t3/userdata
    printf "{\"environmentName\":\"Applied Before\",\"defaultRuntimeMode\":\"auto\"}" > /data/t3/userdata/settings.json
    printf "{\"environment\":\"Applied Before\",\"project\":\"\",\"icon\":true,\"option\":\"Applied Before\"}" > /data/t3-code-names.json
    printf "{\"claude_code_oauth_token\":true}" > /data/t3-code-options-seen.json
    printf "{\"requested\":\"0000\"}" > /data/t3-code-connect.json
    touch /data/t3-code-runtime-mode-set
' >/dev/null 2>&1
start "${run_id}-e"
wait_for_log "${run_id}-e" 'Listening on http://127\.0\.0\.1:3773'
wait_for_log "${run_id}-e" 'Naming: environment is now' 90
logs="$(docker logs "${run_id}-e" 2>&1)"
grep -qF -e 'Moved 4 state file(s) from an earlier build into /data/outpost' <<< "${logs}" \
    || fail "the old state files were not reported as moved"
state="$(docker exec "${run_id}-e" bash -c '
    ls /data/t3-code-* 2>/dev/null | wc -l
    ls /data/outpost | tr "\n" " "
    echo
    jq -r ".defaultRuntimeMode // \"unset\"" /data/t3/userdata/settings.json
')"
# claude-retention.json is the add-on's own record of the Claude history
# retention it applied, written at every start.
[[ "${state}" == $'0\nclaude-retention.json connect.json names.json options-seen.json runtime-mode-set \nauto' ]] \
    || fail "unexpected state after migration: ${state}"
grep -qF -e 'claude_code_oauth_token was set at the last start and is empty now' <<< "${logs}" \
    || fail "the moved options-seen.json was not honoured"
got="$(docker exec "${run_id}-e" jq -r .environmentName /data/t3/userdata/settings.json)"
[[ "${got}" == "Home Assistant" ]] || fail "the moved names.json was not honoured: environment is '${got}'"
pass "state files from earlier builds move to /data/outpost and are still honoured"

# A second start: nothing moves, even with an old file present again next to
# its new counterpart, which stays as it was.
docker exec "${run_id}-e" bash -c 'printf "{\"requested\":\"stale\"}" > /data/t3-code-connect.json'
before="$(docker exec "${run_id}-e" bash -c 'cat /data/outpost/connect.json; md5sum /data/outpost/* | cut -c1-32')"
docker restart -t 5 "${run_id}-e" >/dev/null
wait_for_log "${run_id}-e" 'Naming: using' 90
after="$(docker exec "${run_id}-e" bash -c 'cat /data/outpost/connect.json; md5sum /data/outpost/* | cut -c1-32')"
moves="$(docker logs "${run_id}-e" 2>&1 | grep -c 'from an earlier build')"
[[ "${moves}" == "1" ]] || fail "a later start moved state again (${moves} moves logged)"
docker exec "${run_id}-e" test -e /data/t3-code-connect.json \
    || fail "an old file next to its new counterpart was removed"
[[ "$(head -n 1 <<< "${after}")" == "$(head -n 1 <<< "${before}")" ]] \
    || fail "the moved connect.json was overwritten by an old file"
pass "a second start moves nothing"

mode="$(docker exec "${run_id}-e" jq -r '.defaultRuntimeMode // "unset"' /data/t3/userdata/settings.json)"
[[ "${mode}" == "auto" ]] || fail "a saved defaultRuntimeMode 'auto' became '${mode}' across a restart"
pass "a saved default access mode, including auto, is untouched across a restart"

# Stopping the container stops the running server cleanly and quickly.
for _ in $(seq 1 90); do
    [[ "$(docker logs "${run_id}-e" 2>&1 | grep -c 'Listening on http://127\.0\.0\.1:3773')" -ge 2 ]] && break
    sleep 1
done
# Exit code 0 means it stopped by itself, before Docker's SIGKILL after 30s.
# Usually that takes about 5s; just after a start it can take 20s, as in 0.2.0.
started=$(date +%s)
docker stop -t 30 "${run_id}-e" >/dev/null
took=$(( $(date +%s) - started ))
got="$(docker inspect --format '{{.State.ExitCode}}' "${run_id}-e")"
[[ "${got}" == "0" ]] || fail "stopping the container exited with code ${got} after ${took}s, expected 0"
pass "stopping the container stops the server cleanly (exit 0 in ${took}s)"

# 6. A version in /data wins over the image's, here an older one: a stand-in
# for 0.0.1 that records how it was run, then runs the image's T3 Code.
docker rm -f "${run_id}-e" >/dev/null
volume="${run_id}-data4"
docker volume create "${volume}" >/dev/null
docker run --rm --volume "${volume}:/data" --entrypoint bash "${IMAGE}" -c '
    d=/data/t3/runtime/versions/0.0.1
    mkdir -p "$d"
    cat > "$d/t3" <<"STUB"
#!/bin/sh
echo "$*" >> /data/stand-in-ran
exec /opt/t3/t3 "$@"
STUB
    chmod +x "$d/t3"
    printf 0.0.1 > "$d/.install-complete"
    printf "{\"protocol\":4,\"activeVersion\":\"0.0.1\"}" > /data/t3/runtime/service-state.json
' >/dev/null 2>&1
start "${run_id}-f"
wait_for_log "${run_id}-f" 'Starting T3 Code 0\.0\.1 on port' 60
# The stand-in reports the image's version, so T3 Code's launcher refuses it
# and exits, and the app exits with it. Wait for that, then read /data from a
# new container, so nothing races the exit.
for _ in $(seq 1 60); do
    [[ "$(docker inspect --format '{{.State.Running}}' "${run_id}-f")" == "false" ]] && break
    sleep 1
done
[[ "$(docker inspect --format '{{.State.Running}}' "${run_id}-f")" == "false" ]] \
    || fail "the launcher of a stand-in version kept running"
in_data() {
    docker run --rm --volume "${volume}:/data" --entrypoint "$1" "${IMAGE}" "${@:2}"
}
in_data t3 --version >/dev/null
got="$(in_data bash -c 'cat /data/stand-in-ran; ls /data/t3/runtime/versions')"
grep -qx -e '__service-launcher' <<< "${got}" || fail "the launcher was not started from the version in /data: ${got}"
grep -qx -e '--version' <<< "${got}" || fail "the t3 wrapper did not run the version in /data: ${got}"
if grep -qx -e "${seed}" <<< "${got}"; then
    fail "the image's T3 Code was copied in although /data has a version: ${got}"
fi
got="$(in_data jq -c . /data/t3/runtime/service-state.json)"
[[ "${got}" == '{"protocol":4,"activeVersion":"0.0.1"}' ]] \
    || fail "service-state.json was changed: ${got}"
pass "the version in /data wins over the image's, for the server and the t3 wrapper"

echo "All startup checks passed"
