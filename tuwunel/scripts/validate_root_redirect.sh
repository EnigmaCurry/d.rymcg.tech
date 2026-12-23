#!/bin/bash
# Validate TUWUNEL_ROOT_REDIRECT_URL in the instance env file.
# Run before writing docker-compose.override_*.yaml so invalid values
# never clobber a working override or break Docker Compose / Traefik.

set -euo pipefail

: "${BIN:?}"
: "${ENV_FILE:?}"

if [[ ! -f "${ENV_FILE}" ]]; then
    echo "Error: Environment file not found: ${ENV_FILE}" >&2
    exit 1
fi

reject() {
    echo "Error: $*" >&2
    exit 1
}

dotenv_get() {
    "${BIN}/dotenv" -f "${ENV_FILE}" get "$1" 2>/dev/null || true
}

root_get() {
    if [[ -n "${ROOT_ENV_FILE:-}" && -f "${ROOT_ENV_FILE}" ]]; then
        "${BIN}/dotenv" -f "${ROOT_ENV_FILE}" get "$1" 2>/dev/null || true
    fi
}

url="$(dotenv_get TUWUNEL_ROOT_REDIRECT_URL)"
if [[ -z "${url}" ]]; then
    exit 0
fi

export LC_ALL=C

if [[ "${url}" == *$'\n'* || "${url}" == *$'\r'* ]]; then
    reject "TUWUNEL_ROOT_REDIRECT_URL must not contain control characters or newlines."
fi

url_re='^(https?)://([A-Za-z0-9.-]+)(:([0-9]+))?([/?#].*)?$'
if [[ ! "${url}" =~ ${url_re} ]]; then
    reject "TUWUNEL_ROOT_REDIRECT_URL must be an http:// or https:// URL with a valid hostname (optional :port) and no whitespace or quotes."
fi

scheme="${BASH_REMATCH[1]}"
host="${BASH_REMATCH[2]}"
port="${BASH_REMATCH[4]}"
tail="${BASH_REMATCH[5]}"

host_re='^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$'
if [[ ! "${host}" =~ ${host_re} ]]; then
    reject "TUWUNEL_ROOT_REDIRECT_URL has an invalid hostname: ${host}"
fi

if [[ -n "${port}" ]]; then
    port_re='^[1-9][0-9]{0,4}$'
    if [[ ! "${port}" =~ ${port_re} ]] || (( port > 65535 )); then
        reject "TUWUNEL_ROOT_REDIRECT_URL has an invalid port: ${port}"
    fi
fi

if [[ -n "${tail}" ]]; then
    tail_re='^[/?#]([A-Za-z0-9._~/?&=#:@+,;!*()-]|%[0-9A-Fa-f]{2})*$'
    if [[ ! "${tail}" =~ ${tail_re} ]]; then
        reject "TUWUNEL_ROOT_REDIRECT_URL contains disallowed characters or an invalid percent-escape (percent-encode special characters as %XX; \$, {, }, quotes, backticks, backslashes, whitespace, and control characters are not allowed)."
    fi
fi

# Reject self-redirect loops back to TUWUNEL_TRAEFIK_HOST's root path.
traefik_host="$(dotenv_get TUWUNEL_TRAEFIK_HOST)"
public_https_port="$(root_get PUBLIC_HTTPS_PORT)"
if [[ -z "${public_https_port}" ]]; then
    public_https_port=443
fi

host_lc="$(printf '%s' "${host}" | tr '[:upper:]' '[:lower:]')"
traefik_host_lc="$(printf '%s' "${traefik_host}" | tr '[:upper:]' '[:lower:]')"
path="${tail%%[?#]*}"
root_path_re='^/*$'

if [[ -n "${traefik_host_lc}" && "${host_lc}" == "${traefik_host_lc}" && "${path}" =~ ${root_path_re} ]]; then
    default_port=443
    if [[ "${scheme}" == "http" ]]; then
        default_port=80
    fi
    if [[ -z "${port}" || "${port}" == "${default_port}" || "${port}" == "${public_https_port}" ]]; then
        reject "TUWUNEL_ROOT_REDIRECT_URL must not redirect ${traefik_host}/ back to itself (would cause a redirect loop)."
    fi
fi
