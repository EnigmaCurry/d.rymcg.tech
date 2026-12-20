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

echo "Traefik stripoauth2cookie plugin is enabled"
