#!/usr/bin/env bash
# Self-update test for the Outpost image, run on the host with Docker:
#   IMAGE=local/outpost:test TARGET=0.1.19 outpost/tests/self-update.sh
#
# Starts the image on an empty /data, asks its T3 Code server to update
# itself to TARGET as the T3 Code app does, and checks that the update
# commits, that the server then runs TARGET and still offers self-update, and
# that it keeps both across a container restart. It downloads TARGET from
# T3 Code's GitHub releases and pulls a Node.js image from Docker Hub for the
# websocket client, so it needs the internet. It exits 0 with a message,
# testing nothing, when the image's seed already is TARGET.
set -euo pipefail

: "${IMAGE:?Set IMAGE to the image to test}"
: "${TARGET:?Set TARGET to the T3 Code version to update to, for example 0.1.19}"
TARGET="${TARGET#v}"
NODE_IMAGE="${NODE_IMAGE:-node:22-alpine}"
here="$(cd "$(dirname "$0")" && pwd)"

run_id="outpost-self-update-$$"
volume="${run_id}-data"
container="${run_id}"

cleanup() {
    local status=$?
    if (( status != 0 )); then
        echo "::group::Logs of ${container}"
        docker logs "${container}" 2>&1 | tail -120 || true
        echo "::endgroup::"
    fi
    docker rm -f "${container}" >/dev/null 2>&1 || true
    docker volume rm -f "${volume}" >/dev/null 2>&1 || true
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

seed="$(docker run --rm --entrypoint printenv "${IMAGE}" OUTPOST_T3_SEED_VERSION)"
if [[ "${seed}" == "${TARGET}" ]]; then
    echo "SKIP: the image's T3 Code (${seed}) already is ${TARGET}, so there is nothing to update to"
    exit 0
fi
echo "Updating T3 Code ${seed} -> ${TARGET}"

# The environment document, read on the container's loopback.
environment() {
    docker exec "${container}" curl -fsS --max-time 10 http://127.0.0.1:3773/.well-known/t3/environment
}

state() {
    docker exec "${container}" cat /data/t3/runtime/service-state.json
}

wait_ready() {
    local version="$1"
    for _ in $(seq 1 120); do
        if [[ "$(environment 2>/dev/null | jq -r '.serverVersion // empty' 2>/dev/null)" == "${version}" ]]; then
            return 0
        fi
        [[ "$(docker inspect --format '{{.State.Running}}' "${container}")" == "true" ]] \
            || fail "the add-on stopped while waiting for T3 Code ${version}"
        sleep 1
    done
    fail "T3 Code ${version} did not answer within 120s (environment: $(environment 2>&1 | head -c 300))"
}

check_running() {
    local version="$1" got
    got="$(environment)"
    jq -e --arg v "${version}" '.serverVersion == $v' <<< "${got}" >/dev/null \
        || fail "expected serverVersion ${version}, got $(jq -c '.serverVersion' <<< "${got}")"
    jq -e '.capabilities.serverSelfUpdate == "boot-service"' <<< "${got}" >/dev/null \
        || fail "self-update is not advertised: $(jq -c '.capabilities' <<< "${got}")"
    jq -e --arg v "${version}" '.activeVersion == $v' <<< "$(state)" >/dev/null \
        || fail "service-state.json does not select ${version}: $(state)"
}

docker volume create "${volume}" >/dev/null
docker run --detach --name "${container}" --volume "${volume}:/data" "${IMAGE}" >/dev/null
wait_ready "${seed}"
check_running "${seed}"
pass "the seed ${seed} runs and advertises self-update"

# The request, from a Node.js container on the add-on's network namespace (the
# image's Node.js 20 has no WebSocket client). The token goes through a pipe.
docker exec "${container}" bash -c \
    't3 auth session issue --scope environment:maintain --ttl 15m --label "Outpost self-update test" --json | jq -r .token' \
    | docker run --rm -i --network "container:${container}" \
        --volume "${here}/self-update-client.mjs:/client.mjs:ro" \
        "${NODE_IMAGE}" node /client.mjs "${TARGET}" \
    || fail "the update request failed"

# The health check answers 200 throughout, also while the update is pending.
health_failures=0
for _ in $(seq 1 300); do
    got="$(state 2>/dev/null || true)"
    if jq -e --arg v "${TARGET}" '.activeVersion == $v and .update.status == "committed"' <<< "${got}" >/dev/null 2>&1; then
        break
    fi
    if jq -e '.update.status == "rolled-back" or .update.status == "failed"' <<< "${got}" >/dev/null 2>&1; then
        fail "the update did not commit: ${got}"
    fi
    code="$(docker exec "${container}" curl -s --max-time 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:3774/ || true)"
    [[ "${code}" == "200" ]] || health_failures=$((health_failures + 1))
    sleep 1
done
jq -e --arg v "${TARGET}" '.activeVersion == $v and .update.status == "committed"' <<< "$(state)" >/dev/null \
    || fail "the update to ${TARGET} did not commit within 5 minutes: $(state)"
(( health_failures == 0 )) || fail "the watchdog health check failed ${health_failures} time(s) during the update"
pass "the update to ${TARGET} committed, and the health check stayed healthy"

wait_ready "${TARGET}"
check_running "${TARGET}"
pass "T3 Code ${TARGET} runs and still advertises self-update"

docker restart -t 30 "${container}" >/dev/null
wait_ready "${TARGET}"
check_running "${TARGET}"
pass "after a restart, T3 Code ${TARGET} runs and still advertises self-update"

echo "All self-update checks passed (${seed} -> ${TARGET})"
