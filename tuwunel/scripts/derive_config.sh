#!/bin/bash
# Fill derived Tuwunel settings in the instance env file.
# Does not print secret values.

set -eo pipefail

: "${BIN:?}"
: "${ENV_FILE:?}"
: "${ROOT_ENV_FILE:?}"
: "${INSTANCE:=default}"

if [[ ! -f "${ENV_FILE}" ]]; then
    echo "Environment file not found: ${ENV_FILE}" >&2
    exit 1
fi

dotenv_get() {
    "${BIN}/dotenv" -f "${ENV_FILE}" get "$1" 2>/dev/null || true
}

root_get() {
    "${BIN}/dotenv" -f "${ROOT_ENV_FILE}" get "$1" 2>/dev/null || true
}

reconfigure() {
    "${BIN}/reconfigure" "${ENV_FILE}" "$1" >/dev/null
}

require_key() {
    if ! grep -q "^${1}=" "${ENV_FILE}"; then
        echo "Missing ${1} in ${ENV_FILE}" >&2
        exit 1
    fi
}

require_key TUWUNEL_TRAEFIK_HOST
require_key TUWUNEL_SERVER_NAME
require_key TUWUNEL_INSTANCE
require_key TUWUNEL_ALLOW_FEDERATION
require_key TUWUNEL_DELEGATE_ROOT_DOMAIN
require_key TUWUNEL_WELL_KNOWN_CLIENT
require_key TUWUNEL_WELL_KNOWN_SERVER
require_key TUWUNEL_WELL_KNOWN_CLIENT_OVERRIDE
require_key TUWUNEL_WELL_KNOWN_SERVER_OVERRIDE
require_key TUWUNEL_DELEGATE_HOST

host="$(dotenv_get TUWUNEL_TRAEFIK_HOST)"
if [[ -z "${host}" || "${host}" == "tuwunel.example.com" ]]; then
    echo "TUWUNEL_TRAEFIK_HOST is unset or still the example value." >&2
    exit 1
fi

instance_name="$(dotenv_get TUWUNEL_INSTANCE)"
if [[ -z "${instance_name}" ]]; then
    reconfigure "TUWUNEL_INSTANCE=${INSTANCE}"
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

client_override="$(dotenv_get TUWUNEL_WELL_KNOWN_CLIENT_OVERRIDE)"
if [[ -n "${client_override}" ]]; then
    reconfigure "TUWUNEL_WELL_KNOWN_CLIENT=${client_override}"
elif [[ "${port}" == "443" ]]; then
    reconfigure "TUWUNEL_WELL_KNOWN_CLIENT=https://${host}"
else
    reconfigure "TUWUNEL_WELL_KNOWN_CLIENT=https://${host}:${port}"
fi

federation="$(dotenv_get TUWUNEL_ALLOW_FEDERATION)"
server_override="$(dotenv_get TUWUNEL_WELL_KNOWN_SERVER_OVERRIDE)"
if [[ "${federation}" == "true" ]]; then
    if [[ -n "${server_override}" ]]; then
        reconfigure "TUWUNEL_WELL_KNOWN_SERVER=${server_override}"
    else
        reconfigure "TUWUNEL_WELL_KNOWN_SERVER=${host}:${port}"
    fi
else
    reconfigure "TUWUNEL_WELL_KNOWN_SERVER="
fi

delegate="$(dotenv_get TUWUNEL_DELEGATE_ROOT_DOMAIN)"
# Blank server_name was filled from the Traefik host above, so this
# also covers the blank case. Equal names never need a second router.
if [[ "${server_name}" == "${host}" ]]; then
    reconfigure "TUWUNEL_DELEGATE_ROOT_DOMAIN=false"
    reconfigure "TUWUNEL_DELEGATE_HOST="
elif [[ "${delegate}" == "true" ]]; then
    reconfigure "TUWUNEL_DELEGATE_HOST=${server_name}"
else
    # Explicit opt-out: another host already serves /.well-known/matrix.
    reconfigure "TUWUNEL_DELEGATE_HOST="
fi
