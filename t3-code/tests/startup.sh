#!/usr/bin/env bash
# Startup test for the T3 Code add-on image, run on the host with Docker:
#   IMAGE=local/t3-code:test t3-code/tests/startup.sh
#
# Needs no Supervisor, credentials or T3 account. It checks that the server
# becomes ready from an empty /data, keeps its identity and /config project
# when the container is replaced, answers nothing outside the container with
# LAN access off, rejects unauthenticated requests with it on, and exports
# the Claude token option without logging it.
set -euo pipefail

: "${IMAGE:?Set IMAGE to the image to test}"

run_id="t3-code-test-$$"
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
    docker volume rm -f "${volume}" "${config_volume}" >/dev/null 2>&1 || true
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

docker volume create "${volume}" >/dev/null
docker volume create "${config_volume}" >/dev/null

# 1. Fresh /data, LAN access off, a Claude token set.
start "${run_id}-a" --env "CLAUDE_CODE_OAUTH_TOKEN=${pasted_token}"
wait_for_log "${run_id}-a" 'Listening on http://127\.0\.0\.1:3773'
pass "server is ready from an empty /data"

wait_for_log "${run_id}-a" 'Naming: /config project is now' 90
first="$(identity "${run_id}-a")"
jq -e '.projects | length == 1 and .[0].workspaceRoot == "/config"' <<< "${first}" >/dev/null \
    || fail "expected one /config project, got ${first}"
pass "/config is registered as the only project"

port="$(host_port "${run_id}-a")"
if curl -sS --max-time 5 -o /dev/null "http://127.0.0.1:${port}/" 2>/dev/null; then
    fail "with LAN access off, the published port answered"
fi
ip="$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "${run_id}-a")"
if docker run --rm --entrypoint curl "${IMAGE}" \
        -sS --max-time 5 -o /dev/null "http://${ip}:3773/" >/dev/null 2>&1; then
    fail "with LAN access off, the container address answered"
fi
pass "with LAN access off, nothing answers from outside the container"

docker exec "${run_id}-a" bash -c '
    pid=$(pgrep -f "/opt/t3/t3 --mode web" | head -n 1)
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

# 2. Replace the container on the same /data.
docker rm -f "${run_id}-a" >/dev/null
start "${run_id}-b"
wait_for_log "${run_id}-b" 'Listening on http://127\.0\.0\.1:3773'
wait_for_log "${run_id}-b" 'Naming: using' 90
second="$(identity "${run_id}-b")"
[[ "${second}" == "${first}" ]] || fail "identity or project changed: ${first} -> ${second}"
pass "a replaced container keeps its environment id and /config project"

# 3. LAN access on: the server answers, but not without authentication.
docker rm -f "${run_id}-b" >/dev/null
start "${run_id}-c" --env LAN_ACCESS=true
wait_for_log "${run_id}-c" 'Listening on http://0\.0\.0\.0:3773'
port="$(host_port "${run_id}-c")"
code="$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${port}/api/projects")"
[[ "${code}" == "401" ]] || fail "an unauthenticated API request returned ${code}, expected 401"
code="$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "http://127.0.0.1:${port}/")"
[[ "${code}" == "200" ]] || fail "the web client returned ${code}, expected 200"
pass "with LAN access on, the server answers and rejects unauthenticated API requests"

echo "All startup checks passed"
