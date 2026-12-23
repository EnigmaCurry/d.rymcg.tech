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

# Percent-encode a client ID for the SSO callback path. Unreserved
# characters stay as-is; everything else becomes %HH. Tuwunel builds
# the same path with URL encoding.
urlencode() {
    local LC_ALL=C
    local string="$1"
    local encoded=""
    local i char hex
    for ((i = 0; i < ${#string}; i++)); do
        char="${string:i:1}"
        case "${char}" in
            [a-zA-Z0-9.~_-])
                encoded+="${char}"
                ;;
            *)
                printf -v hex '%%%02X' "'${char}"
                encoded+="${hex}"
                ;;
        esac
    done
    printf '%s' "${encoded}"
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

has_key() {
    grep -q "^${1}=" "${ENV_FILE}"
}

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

# Older instance files predate OIDC and root-redirect keys. Add the defaults
# so a later `make reconfigure` works without changing current behavior.
append_default() {
    local key="$1"
    local value="$2"
    if ! has_key "${key}"; then
        printf '%s=%s\n' "${key}" "${value}" >> "${ENV_FILE}"
    fi
}
append_default TUWUNEL_OIDC_ENABLE false
append_default TUWUNEL_OIDC_BRAND ""
append_default TUWUNEL_OIDC_CLIENT_ID ""
append_default TUWUNEL_OIDC_CLIENT_SECRET ""
append_default TUWUNEL_OIDC_ISSUER_URL ""
append_default TUWUNEL_OIDC_CALLBACK_URL ""
append_default TUWUNEL_OIDC_CALLBACK_URL_OVERRIDE ""
append_default TUWUNEL_OIDC_TRUSTED false
append_default TUWUNEL_OIDC_UNIQUE_ID_FALLBACKS false
append_default TUWUNEL_OIDC_REGISTRATION false
append_default TUWUNEL_OIDC_LOGIN_WITH_PASSWORD true
append_default TUWUNEL_OIDC_AWARE_PREFERRED false
append_default TUWUNEL_ROOT_REDIRECT_URL ""

if has_key TUWUNEL_OIDC_ENABLE && has_key TUWUNEL_OIDC_CALLBACK_URL; then
    oidc_enable="$(dotenv_get TUWUNEL_OIDC_ENABLE)"
    oidc_client_id="$(dotenv_get TUWUNEL_OIDC_CLIENT_ID)"
    oidc_callback_override=""
    if has_key TUWUNEL_OIDC_CALLBACK_URL_OVERRIDE; then
        oidc_callback_override="$(dotenv_get TUWUNEL_OIDC_CALLBACK_URL_OVERRIDE)"
    fi
    well_known_client="$(dotenv_get TUWUNEL_WELL_KNOWN_CLIENT)"
    if [[ "${oidc_enable}" == "true" && -n "${oidc_callback_override}" ]]; then
        reconfigure "TUWUNEL_OIDC_CALLBACK_URL=${oidc_callback_override}"
    elif [[ "${oidc_enable}" == "true" && -n "${oidc_client_id}" && -n "${well_known_client}" ]]; then
        reconfigure "TUWUNEL_OIDC_CALLBACK_URL=${well_known_client}/_tuwunel/sso/callback/$(urlencode "${oidc_client_id}")"
    else
        reconfigure "TUWUNEL_OIDC_CALLBACK_URL="
    fi
fi
