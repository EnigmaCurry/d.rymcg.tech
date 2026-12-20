#!/bin/bash
# After Traefik starts, confirm strip-oauth2-cookie@file is enabled.
# A plugin load failure disables every plugin, and every HTTP app router
# names this middleware, so a missing or disabled middleware takes the
# apps down.
#
# The Traefik image includes curl, the same client the container
# healthcheck uses for /ping. The API is queried from inside the
# Traefik container on the localhost-only traefik entrypoint. This does
# not enable api.insecure or publish the API.
#
# Usage: ./check-strip-oauth2-cookie-middleware.sh

set -euo pipefail

CONFIG_FILE="/data/config/traefik.yml"
API_PATH="/api/http/middlewares/strip-oauth2-cookie@file"
ATTEMPTS="${TRAEFIK_STRIP_CHECK_ATTEMPTS:-15}"
SLEEP_SECS="${TRAEFIK_STRIP_CHECK_SLEEP:-2}"

fail() {
    echo "ERROR: $*" >&2
    echo "Every HTTP app router references strip-oauth2-cookie@file." >&2
    echo "If a Traefik plugin failed to load, Traefik disables all plugins and those routers break." >&2
    echo "Fix the plugin error, or set TRAEFIK_PLUGINS=false and reinstall Traefik." >&2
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

if ! printf '%s\n' "${static}" | grep -q '^api:'; then
    fail "Traefik API is not enabled in ${CONFIG_FILE}. Reinstall Traefik so the localhost API can report middleware status"
fi

api_port=8080
port_line=$(printf '%s\n' "${static}" | awk '
    $1 == "traefik:" { in_traefik=1; next }
    in_traefik && $1 == "address:" {
        addr=$2
        gsub(/"/, "", addr)
        sub(/.*:/, "", addr)
        print addr
        exit
    }
    in_traefik && $1 ~ /^[a-z]/ && $1 != "address:" && $1 != "http:" { exit }
')
if [[ -n "${port_line}" ]]; then
    api_port="${port_line}"
fi

auth_header=""
if printf '%s\n' "${static}" | grep -q 'dashboard: true'; then
    pw_json="passwords.json"
    if [[ -n "${DRT_ENV_DIR:-}" && -f "${DRT_ENV_DIR}/traefik/passwords.json" ]]; then
        pw_json="${DRT_ENV_DIR}/traefik/passwords.json"
    fi
    if [[ -f "${pw_json}" ]] && command -v jq >/dev/null 2>&1; then
        context=$(docker context show 2>/dev/null || true)
        user=$(jq -r --arg c "${context}_default" '.[$c][0].username // empty' "${pw_json}" 2>/dev/null || true)
        pass=$(jq -r --arg c "${context}_default" '.[$c][0].password // empty' "${pw_json}" 2>/dev/null || true)
        if [[ -n "${user}" && -n "${pass}" ]]; then
            auth_header="Authorization: Basic $(printf '%s' "${user}:${pass}" | base64 | tr -d '\n')"
        fi
    fi
fi

fetch_middleware() {
    if ! docker exec "${container}" command -v curl >/dev/null 2>&1; then
        fail "Traefik container ${container} has no curl, so middleware status cannot be read from the localhost API"
    fi
    if [[ -n "${auth_header}" ]]; then
        docker exec "${container}" curl -fsS --max-time 5 -H "${auth_header}" \
            "http://127.0.0.1:${api_port}${API_PATH}"
    else
        docker exec "${container}" curl -fsS --max-time 5 \
            "http://127.0.0.1:${api_port}${API_PATH}"
    fi
}

body=""
last_error=""
for _ in $(seq 1 "${ATTEMPTS}"); do
    if body=$(fetch_middleware 2>/tmp/traefik-strip-api.err); then
        break
    fi
    last_error=$(cat /tmp/traefik-strip-api.err 2>/dev/null || true)
    body=""
    sleep "${SLEEP_SECS}"
done
rm -f /tmp/traefik-strip-api.err

if [[ -z "${body}" ]]; then
    if printf '%s\n' "${static}" | grep -q 'dashboard: true' && [[ -z "${auth_header}" ]]; then
        fail "Traefik dashboard auth is enabled, and the saved dashboard password is not available, so the API check could not read middleware status. ${last_error}"
    fi
    fail "Traefik API did not return strip-oauth2-cookie@file after startup. ${last_error}"
fi

status=$(printf '%s\n' "${body}" | sed -n 's/.*"status"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
if [[ "${status}" != "enabled" ]]; then
    fail "strip-oauth2-cookie@file status is '${status:-missing}': ${body}"
fi

echo "Traefik middleware strip-oauth2-cookie@file is enabled"
