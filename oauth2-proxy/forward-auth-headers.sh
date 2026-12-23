#!/bin/bash
# Print the forward-auth authResponseHeaders value.
#
# Identity headers are always included. Authorization is appended only when
# oauth2-proxy will set that header on /oauth2/auth, because Traefik replaces
# every listed name and clears it when the auth response omits it.
#
# Usage: forward-auth-headers.sh [ENV_FILE]
# Missing file or missing flags means both flags are false.

set -euo pipefail

# Keep this identical to authResponseHeaders in docker-compose.yaml.
IDENTITY_HEADERS="X-Auth-Request-User,X-Auth-Request-Email,X-Auth-Request-Preferred-Username,X-Auth-Request-Groups,X-Forwarded-User,X-Forwarded-Email,X-Forwarded-Preferred-Username,X-Forwarded-Groups,Remote-User,Remote-Email,Remote-Groups"

# Match strconv.ParseBool, which is what oauth2-proxy uses for these flags.
is_enabled() {
    local value
    value=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')
    case "${value}" in
        1|t|true) return 0 ;;
        *) return 1 ;;
    esac
}

read_flag() {
    local file="$1"
    local key="$2"
    local value=""
    if [[ -f "${file}" ]]; then
        value=$("${BIN}/dotenv" -f "${file}" get "${key}" 2>/dev/null || true)
    fi
    printf '%s' "${value}"
}

BIN="$(cd "$(dirname "${BASH_SOURCE[0]}")/../_scripts" && pwd)"
ENV_FILE="${1:-}"

set_authorization=""
set_basic=""
if [[ -n "${ENV_FILE}" ]]; then
    set_authorization=$(read_flag "${ENV_FILE}" OAUTH2_PROXY_SET_AUTHORIZATION_HEADER)
    set_basic=$(read_flag "${ENV_FILE}" OAUTH2_PROXY_SET_BASIC_AUTH)
fi

headers="${IDENTITY_HEADERS}"
if is_enabled "${set_authorization}" || is_enabled "${set_basic}"; then
    headers="${headers},Authorization"
fi
printf '%s\n' "${headers}"
