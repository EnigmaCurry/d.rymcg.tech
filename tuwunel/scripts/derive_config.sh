#!/bin/bash
# Fill derived Tuwunel settings in the instance env file.
# Does not print secret values.

set -eo pipefail

: "${BIN:?}"
: "${ENV_FILE:?}"
: "${ROOT_ENV_FILE:?}"

if [[ ! -f "${ENV_FILE}" ]]; then
    echo "Environment file not found: ${ENV_FILE}" >&2
    exit 1
fi

dotenv_get() {
    "${BIN}/dotenv" -f "${ENV_FILE}" get "$1"
}

root_get() {
    "${BIN}/dotenv" -f "${ROOT_ENV_FILE}" get "$1" 2>/dev/null || true
}

reconfigure() {
    "${BIN}/reconfigure" "${ENV_FILE}" "$1"
}

host="$(dotenv_get TUWUNEL_TRAEFIK_HOST)"
if [[ -z "${host}" || "${host}" == "tuwunel.example.com" ]]; then
    echo "TUWUNEL_TRAEFIK_HOST is unset or still the example value." >&2
    exit 1
fi

server_name="$(dotenv_get TUWUNEL_SERVER_NAME)"
if [[ -z "${server_name}" ]]; then
    server_name="${host}"
    reconfigure "TUWUNEL_SERVER_NAME=${server_name}"
fi

port="$(root_get PUBLIC_HTTPS_PORT)"
if [[ -z "${port}" ]]; then
    port=443
fi

if [[ "${port}" == "443" ]]; then
    client_url="https://${host}"
else
    client_url="https://${host}:${port}"
fi
reconfigure "TUWUNEL_WELL_KNOWN_CLIENT=${client_url}"

federation="$(dotenv_get TUWUNEL_ALLOW_FEDERATION)"
if [[ "${federation}" == "true" ]]; then
    reconfigure "TUWUNEL_WELL_KNOWN_SERVER=${host}:${port}"
else
    reconfigure "TUWUNEL_WELL_KNOWN_SERVER="
fi

root_domain="$(root_get ROOT_DOMAIN)"
if [[ -n "${root_domain}" ]]; then
    reconfigure "TUWUNEL_ROOT_DOMAIN=${root_domain}"
fi
