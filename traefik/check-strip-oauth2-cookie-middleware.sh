#!/bin/bash
# After Traefik starts, confirm strip-oauth2-cookie@file loaded.
# A plugin load failure disables every plugin, and every HTTP app router
# names this middleware, so a missing or disabled middleware takes the
# apps down.
#
# The file provider defines strip-oauth2-cookie-probe on the localhost-only
# traefik entrypoint. That router references the middleware, so Traefik
# evaluates it even before any app is reinstalled. HTTP 200 from
# /strip-oauth2-cookie-probe means the middleware loaded. This does not
# use the Traefik API, api.insecure, or the dashboard.
#
# The Traefik image includes curl, the same client the container
# healthcheck uses for /ping. The probe is requested from inside the
# Traefik container at the traefik entrypoint's configured address.
#
# Usage: ./check-strip-oauth2-cookie-middleware.sh

set -euo pipefail

CONFIG_FILE="/data/config/traefik.yml"
PROBE_PATH="/strip-oauth2-cookie-probe"
ATTEMPTS="${TRAEFIK_STRIP_CHECK_ATTEMPTS:-15}"
SLEEP_SECS="${TRAEFIK_STRIP_CHECK_SLEEP:-2}"

fail() {
    echo "ERROR: $*" >&2
    echo "Every HTTP app router references strip-oauth2-cookie@file." >&2
    echo "If a Traefik plugin failed to load, Traefik disables all plugins and those routers break." >&2
    echo "Fix the plugin error, or set TRAEFIK_PLUGINS=false and reinstall Traefik." >&2
    if [[ -n "${container:-}" ]]; then
        echo "Recent Traefik logs:" >&2
        docker logs --tail 40 "${container}" >&2 || true
    fi
    exit 1
}

skip() {
    echo "Skipping Traefik strip-oauth2-cookie@file runtime check: $*"
    exit 0
}

if ! command -v docker >/dev/null 2>&1; then
    skip "docker is not on PATH"
fi

if ! docker info >/dev/null 2>&1; then
    skip "docker daemon is not reachable"
fi

container=$(docker ps -aq \
    --filter label=com.docker.compose.project=traefik \
    --filter label=com.docker.compose.service=traefik \
    | head -n 1)

if [[ -z "${container}" ]]; then
    container=$(docker ps -aq --filter name=traefik-traefik | head -n 1)
fi

if [[ -z "${container}" ]]; then
    skip "no Traefik container on this Docker context"
fi

running=$(docker inspect -f '{{.State.Running}}' "${container}" 2>/dev/null || true)
if [[ "${running}" != "true" ]]; then
    fail "Traefik container ${container} is present but not running"
fi

static=$(docker exec "${container}" cat "${CONFIG_FILE}" 2>/dev/null || true)
if [[ -z "${static}" ]]; then
    fail "could not read ${CONFIG_FILE} from Traefik container ${container}"
fi

if ! printf '%s\n' "${static}" | grep -q '^ping:'; then
    fail "Traefik ping is not enabled in ${CONFIG_FILE}. The cookie-strip probe uses ping@internal"
fi

entrypoint_addr=$(printf '%s\n' "${static}" | awk '
    $1 == "traefik:" { in_traefik=1; next }
    in_traefik && $1 == "address:" {
        addr=$2
        gsub(/"/, "", addr)
        print addr
        exit
    }
    in_traefik && $1 ~ /^[a-z]/ && $1 != "address:" && $1 != "http:" { exit }
')
if [[ -z "${entrypoint_addr}" ]]; then
    fail "Traefik entrypoint address is missing from ${CONFIG_FILE}"
fi

entrypoint_host=""
entrypoint_port=""
if [[ "${entrypoint_addr}" =~ ^\[([^]]+)\]:([0-9]+)$ ]]; then
    entrypoint_host="${BASH_REMATCH[1]}"
    entrypoint_port="${BASH_REMATCH[2]}"
elif [[ "${entrypoint_addr}" =~ ^([^:]+):([0-9]+)$ ]]; then
    entrypoint_host="${BASH_REMATCH[1]}"
    entrypoint_port="${BASH_REMATCH[2]}"
else
    fail "could not parse Traefik entrypoint address '${entrypoint_addr}'"
fi

if [[ "${entrypoint_host}" == *:* ]]; then
    probe_url="http://[${entrypoint_host}]:${entrypoint_port}${PROBE_PATH}"
else
    probe_url="http://${entrypoint_host}:${entrypoint_port}${PROBE_PATH}"
fi

if ! docker exec "${container}" curl --version >/dev/null 2>&1; then
    fail "Traefik container ${container} has no curl, so ${PROBE_PATH} cannot be requested"
fi

errfile=$(mktemp)
trap 'rm -f "${errfile}"' EXIT

status=""
last_error=""
for _ in $(seq 1 "${ATTEMPTS}"); do
    if status=$(docker exec "${container}" curl -sS --max-time 5 -o /dev/null -w '%{http_code}' \
        "${probe_url}" 2>"${errfile}"); then
        if [[ "${status}" == "200" ]]; then
            echo "Traefik middleware strip-oauth2-cookie@file is enabled"
            exit 0
        fi
        last_error="HTTP ${status}"
    else
        last_error=$(tr '\n' ' ' < "${errfile}")
        status=""
    fi
    sleep "${SLEEP_SECS}"
done

fail "Traefik probe ${probe_url} did not return HTTP 200 after startup (${last_error:-no response})"
