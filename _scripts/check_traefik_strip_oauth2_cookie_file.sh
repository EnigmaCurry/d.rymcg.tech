#!/bin/bash
# Refuse an app override that references strip-oauth2-cookie@file when a
# Traefik container is present but cannot load that middleware. A router
# that names a missing middleware fails to load.
#
# The dynamic file can exist even when the file provider is disabled.
# Require traefik.yml to load providers.file as well.
#
# No Docker CLI, an unreachable daemon, or a context with no Traefik
# container is a skip: template tests and a server that has not
# installed Traefik yet should not fail this check.
#
# Usage: ./check_traefik_strip_oauth2_cookie_file.sh

set -euo pipefail

CONFIG_FILE="/data/config/traefik.yml"
DYNAMIC_FILE="/data/config/dynamic/strip-oauth2-cookie.yml"

fail() {
    echo "ERROR: $*" >&2
    echo "Run \`make traefik install\` first so Traefik writes strip-oauth2-cookie@file." >&2
    echo "HTTP apps require TRAEFIK_FILE_PROVIDER=true (the default). Then reinstall this app." >&2
    exit 1
}

skip() {
    echo "Skipping Traefik strip-oauth2-cookie@file check: $*"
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

if ! printf '%s\n' "${static}" | grep -q 'directory: /data/config/dynamic'; then
    fail "Traefik file provider is not loaded (TRAEFIK_FILE_PROVIDER=false?). Set TRAEFIK_FILE_PROVIDER=true and reinstall Traefik"
fi

config=$(docker exec "${container}" cat "${DYNAMIC_FILE}" 2>/dev/null || true)
if [[ -z "${config}" ]]; then
    fail "Traefik has no ${DYNAMIC_FILE} (reinstall Traefik after updating this repository)"
fi

if ! printf '%s\n' "${config}" | grep -q 'strip-oauth2-cookie:'; then
    fail "Traefik file provider does not define strip-oauth2-cookie"
fi

echo "Traefik strip-oauth2-cookie@file middleware is present"
