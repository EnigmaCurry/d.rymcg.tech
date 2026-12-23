#!/bin/bash
# Refuse oauth2-proxy install when a Traefik container is present but does
# not have the stripoauth2cookie plugin loaded. A chain that names a missing
# plugin takes every protected app down.
#
# No Docker CLI, an unreachable daemon, or a context with no Traefik
# container is a skip: standalone tests and a server that has not installed
# Traefik yet should not fail this check.
#
# Usage: ./check-traefik-stripoauth2cookie.sh

set -euo pipefail

PLUGIN_MODULE="github.com/enigmacurry/traefik-plugin-strip-oauth2-cookie"
PLUGIN_FILE="/plugins-local/src/${PLUGIN_MODULE}/plugin.go"
CONFIG_FILE="/data/config/traefik.yml"
DYNAMIC_FILE="/data/config/dynamic/strip-oauth2-cookie.yml"

fail() {
    echo "ERROR: $*" >&2
    echo "Run \`make traefik install\` first so Traefik rebuilds with stripoauth2cookie," >&2
    echo "and keep TRAEFIK_PLUGINS=true (the default). Then reinstall oauth2-proxy." >&2
    exit 1
}

skip() {
    echo "Skipping Traefik stripoauth2cookie check: $*"
    exit 0
}

if ! command -v docker >/dev/null 2>&1; then
    skip "docker is not on PATH"
fi

if ! docker info >/dev/null 2>&1; then
    skip "docker daemon is not reachable"
fi

# Traefik's compose project is named traefik; the service is also traefik.
container=$(docker ps -aq \
    --filter label=com.docker.compose.project=traefik \
    --filter label=com.docker.compose.service=traefik \
    | head -n 1)

if [[ -z "${container}" ]]; then
    # Fallback for a container named like the default compose project.
    container=$(docker ps -aq --filter name=traefik-traefik | head -n 1)
fi

if [[ -z "${container}" ]]; then
    skip "no Traefik container on this Docker context"
fi

running=$(docker inspect -f '{{.State.Running}}' "${container}" 2>/dev/null || true)
if [[ "${running}" != "true" ]]; then
    fail "Traefik container ${container} is present but not running"
fi

if ! docker exec "${container}" test -f "${PLUGIN_FILE}"; then
    fail "Traefik container ${container} does not contain ${PLUGIN_MODULE}"
fi

config=$(docker exec "${container}" cat "${CONFIG_FILE}" 2>/dev/null || true)
if [[ -z "${config}" ]]; then
    fail "could not read ${CONFIG_FILE} from Traefik container ${container}"
fi

if ! printf '%s\n' "${config}" | grep -q 'stripoauth2cookie:'; then
    fail "Traefik config does not enable stripoauth2cookie (is TRAEFIK_PLUGINS=false?)"
fi

if ! printf '%s\n' "${config}" | grep -q 'directory: /data/config/dynamic'; then
    fail "Traefik file provider is not loaded (TRAEFIK_FILE_PROVIDER=false?). Set TRAEFIK_FILE_PROVIDER=true and reinstall Traefik"
fi

dynamic=$(docker exec "${container}" cat "${DYNAMIC_FILE}" 2>/dev/null || true)
if [[ -z "${dynamic}" ]] || ! printf '%s\n' "${dynamic}" | grep -q 'strip-oauth2-cookie:'; then
    fail "Traefik file provider does not define strip-oauth2-cookie"
fi

# One cookie name: oauth2-proxy and the running Traefik config must agree.
# Prefer cookieName from the generated file-provider config so a stale
# Traefik install is caught even when the env files on disk already match.
live_cookie=$(printf '%s\n' "${dynamic}" | awk '
    $1 == "cookieName:" {
        name=$2
        gsub(/"/, "", name)
        print name
        exit
    }
')
if [[ -z "${live_cookie}" ]]; then
    fail "Traefik file provider does not set stripoauth2cookie cookieName"
fi

ROOT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
DOCKER_CONTEXT=$(docker context show 2>/dev/null || true)
if [[ -n "${DOCKER_CONTEXT}" ]]; then
    if [[ -n "${DRT_ENV_DIR:-}" ]]; then
        oauth_env="${DRT_ENV_DIR}/oauth2-proxy/.env_${DOCKER_CONTEXT}_default"
        traefik_env="${DRT_ENV_DIR}/traefik/.env_${DOCKER_CONTEXT}_default"
    else
        oauth_env="${ROOT_DIR}/oauth2-proxy/.env_${DOCKER_CONTEXT}_default"
        traefik_env="${ROOT_DIR}/traefik/.env_${DOCKER_CONTEXT}_default"
    fi
    if [[ -f "${traefik_env}" ]]; then
        traefik_name=$("${ROOT_DIR}/_scripts/dotenv" -f "${traefik_env}" get TRAEFIK_STRIP_OAUTH2_COOKIE_NAME 2>/dev/null || true)
        [[ -n "${traefik_name}" ]] || traefik_name=_oauth2_proxy
        if [[ "${traefik_name}" != "${live_cookie}" ]]; then
            fail "TRAEFIK_STRIP_OAUTH2_COOKIE_NAME (${traefik_name}) does not match the running Traefik cookieName (${live_cookie}). Reinstall Traefik"
        fi
    fi
    if [[ -f "${oauth_env}" ]]; then
        oauth_name=$("${ROOT_DIR}/_scripts/dotenv" -f "${oauth_env}" get OAUTH2_PROXY_COOKIE_NAME 2>/dev/null || true)
        [[ -n "${oauth_name}" ]] || oauth_name=_oauth2_proxy
        if [[ "${oauth_name}" != "${live_cookie}" ]]; then
            fail "OAUTH2_PROXY_COOKIE_NAME (${oauth_name}) does not match the running Traefik cookieName (${live_cookie})"
        fi
    fi
fi

echo "Traefik stripoauth2cookie plugin is enabled"
