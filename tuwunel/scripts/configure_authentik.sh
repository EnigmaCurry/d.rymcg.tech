#!/bin/bash
## configure_authentik.sh - create or update the Tuwunel OIDC client in
## this context's d.rymcg.tech Authentik install, then write the matching
## TUWUNEL_OIDC_* settings. Does not print the client secret or the
## Authentik API token.
##
## Usage (ENV_FILE and ROOT_DIR set by the Makefile):
##   configure_authentik.sh

set -euo pipefail

: "${BIN:?}"
: "${ENV_FILE:?}"
: "${ROOT_DIR:?}"
: "${INSTANCE:=default}"

# shellcheck source=/dev/null
source "${BIN}/funcs.sh"
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/oidc_secret.sh"

if [[ ! -f "${ENV_FILE}" ]]; then
    fault "Environment file not found: ${ENV_FILE}. Run make config first."
fi

dotenv_get() {
    "${BIN}/dotenv" -f "${ENV_FILE}" get "$1" 2>/dev/null || true
}

root_env_file() {
    local context="$1"
    if [[ -n "${DRT_ENV_DIR:-}" ]]; then
        echo "${DRT_ENV_DIR}/.env_${context}"
    else
        echo "${ROOT_DIR}/.env_${context}"
    fi
}

authentik_env_file() {
    local context="$1"
    if [[ -n "${DRT_ENV_DIR:-}" ]]; then
        echo "${DRT_ENV_DIR}/authentik/.env_${context}_default"
    else
        echo "${ROOT_DIR}/authentik/.env_${context}_default"
    fi
}

# Same percent-encoding as derive_config.sh.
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

oidc_slug() {
    local instance="$1"
    if [[ "${instance}" == "default" || -z "${instance}" ]]; then
        printf 'tuwunel'
    else
        printf 'tuwunel-%s' "${instance//_/-}"
    fi
}

generate_secret() {
    local length="$1" value
    while true; do
        value="$(gen_password "${length}")"
        if [[ "${value}" != *"'"* && "${value}" != *$'\n'* ]]; then
            printf '%s' "${value}"
            return 0
        fi
    done
}

context="${DOCKER_CONTEXT:-$(${BIN}/docker_context)}"
auth_env="$(authentik_env_file "${context}")"
root_env="$(root_env_file "${context}")"

if [[ ! -f "${auth_env}" ]]; then
    fault "No Authentik config at ${auth_env}. Run 'make authentik config' and 'make authentik install' in this Docker context first."
fi

host="$(dotenv_get TUWUNEL_TRAEFIK_HOST)"
if [[ -z "${host}" || "${host}" == "tuwunel.example.com" ]]; then
    fault "TUWUNEL_TRAEFIK_HOST is unset or still the example value."
fi

auth_host="$("${BIN}/dotenv" -f "${auth_env}" get AUTHENTIK_TRAEFIK_HOST 2>/dev/null || true)"
if [[ -z "${auth_host}" ]]; then
    fault "AUTHENTIK_TRAEFIK_HOST is empty in ${auth_env}. Run 'make authentik config'."
fi

auth_public="$("${BIN}/dotenv" -f "${auth_env}" get AUTHENTIK_PUBLIC_URL 2>/dev/null || true)"
if [[ -z "${auth_public}" ]]; then
    auth_port="$("${BIN}/dotenv" -f "${auth_env}" get AUTHENTIK_HTTPS_PORT 2>/dev/null || true)"
    auth_public="https://${auth_host}${auth_port}"
fi

port=443
if [[ -f "${root_env}" ]]; then
    port="$("${BIN}/dotenv" -f "${root_env}" get PUBLIC_HTTPS_PORT 2>/dev/null || true)"
    [[ -n "${port}" ]] || port=443
fi

well_known="$(dotenv_get TUWUNEL_WELL_KNOWN_CLIENT)"
if [[ -z "${well_known}" ]]; then
    if [[ "${port}" == "443" ]]; then
        well_known="https://${host}"
    else
        well_known="https://${host}:${port}"
    fi
fi

client_id="$(dotenv_get TUWUNEL_OIDC_CLIENT_ID)"
if [[ -z "${client_id}" ]]; then
    client_id="$(generate_secret 40)"
    "${BIN}/reconfigure" "${ENV_FILE}" "TUWUNEL_OIDC_CLIENT_ID=${client_id}" >/dev/null
    echo "Generated TUWUNEL_OIDC_CLIENT_ID"
else
    echo "Using existing TUWUNEL_OIDC_CLIENT_ID"
fi

stored_secret="$(dotenv_get TUWUNEL_OIDC_CLIENT_SECRET)"
if [[ -z "${stored_secret}" ]]; then
    secret="$(generate_secret 60)"
    printf '%s' "${secret}" | BIN="${BIN}" ENV_FILE="${ENV_FILE}" bash "$(dirname "${BASH_SOURCE[0]}")/oidc_secret.sh" store-stdin
    echo "Generated TUWUNEL_OIDC_CLIENT_SECRET"
else
    oidc_secret_check_stored "${stored_secret}"
    secret="$(oidc_secret_decode "${stored_secret}")"
    echo "Using existing TUWUNEL_OIDC_CLIENT_SECRET"
fi

callback_override="$(dotenv_get TUWUNEL_OIDC_CALLBACK_URL_OVERRIDE)"
if [[ -n "${callback_override}" ]]; then
    callback="${callback_override}"
else
    callback="${well_known}/_tuwunel/sso/callback/$(urlencode "${client_id}")"
fi

slug="$(oidc_slug "${INSTANCE}")"
issuer="${auth_public%/}/application/o/${slug}/"

"${BIN}/reconfigure" "${ENV_FILE}" \
    "TUWUNEL_OIDC_BRAND=Authentik" \
    "TUWUNEL_OIDC_ISSUER_URL=${issuer}" >/dev/null

echo "Creating or updating Authentik application ${slug}"
(
    cd "${ROOT_DIR}/authentik"
    ENV_FILE="${auth_env}" \
    ROOT_DIR="${ROOT_DIR}" \
    DOCKER_CONTEXT="${context}" \
    PROJECT_NAME=authentik \
    AUTHENTIK_OIDC_NAME="${slug}" \
    AUTHENTIK_OIDC_SLUG="${slug}" \
    AUTHENTIK_OIDC_REDIRECT_URI="${callback}" \
    AUTHENTIK_OIDC_CLIENT_ID="${client_id}" \
    AUTHENTIK_OIDC_CLIENT_SECRET="${secret}" \
    AUTHENTIK_OIDC_LAUNCH_URL="${well_known}" \
        bash ./bootstrap.sh ensure-oidc-client
)

unset secret stored_secret

echo "Tuwunel will use Authentik issuer ${issuer}"
echo "Redirect URI: ${callback}"
echo "Client ID: ${client_id}"
echo "The client secret is stored in ${ENV_FILE}. It is not printed."
echo "Enable SSO with:"
echo "  make reconfigure var=TUWUNEL_OIDC_ENABLE=true"
echo "  make install"
