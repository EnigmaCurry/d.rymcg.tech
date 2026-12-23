#!/bin/bash
## configure_authentik.sh - point oauth2-proxy at this context's Authentik.
##
## Reads the Authentik host, HTTPS port, and the oauth2-proxy client
## id/secret from authentik/.env_<context>_default (written by
## `make authentik config`). Does not print the client secret.
##
## Usage (ENV_FILE and ROOT_DIR set by the Makefile):
##   configure_authentik.sh            # write the OIDC settings
##   configure_authentik.sh logout-url # print the browser logout URL

BIN=${ROOT_DIR}/_scripts
source "${BIN}/funcs.sh"
set -euo pipefail

authentik_env_file() {
    local context
    context=$(${BIN}/docker_context)
    if [[ -n "${DRT_ENV_DIR:-}" ]]; then
        echo "${DRT_ENV_DIR}/authentik/.env_${context}_default"
    else
        echo "${ROOT_DIR}/authentik/.env_${context}_default"
    fi
}

authentik_issuer() {
    ## authentik_issuer - Authentik's per-provider issuer, trailing slash
    ## included. oauth2-proxy compares this byte-for-byte with discovery.
    local auth_env host port
    auth_env=$(authentik_env_file)
    if [[ ! -f "${auth_env}" ]]; then
        fault "No Authentik config at ${auth_env}. Run 'make authentik config' in this Docker context first."
    fi
    host=$(${BIN}/dotenv -f "${auth_env}" get AUTHENTIK_TRAEFIK_HOST)
    port=$(${BIN}/dotenv -f "${auth_env}" get AUTHENTIK_HTTPS_PORT)
    if [[ -z "${host}" ]]; then
        fault "AUTHENTIK_TRAEFIK_HOST is empty in ${auth_env}. Run 'make authentik config'."
    fi
    echo "https://${host}${port}/application/o/oauth2-proxy/"
}

authentik_logout_url() {
    ## One logout ends both sessions. oauth2-proxy drops its cookie, then
    ## rd sends the browser to Authentik end-session. The oauth2-proxy
    ## provider's invalidation flow is default-invalidation-flow, which
    ## has the User Logout stage, so the Authentik session ends too.
    ## rd= must be on OAUTH2_PROXY_WHITELIST_DOMAINS (the cookie domain).
    ## Leave OAUTH2_PROXY_BACKEND_LOGOUT_URL empty: when that flag is set,
    ## oauth2-proxy sends /oauth2/sign_out there instead of honoring rd.
    local issuer auth_host auth_port end encoded
    issuer=$(authentik_issuer)
    auth_host=$(${BIN}/dotenv -f "${ENV_FILE}" get OAUTH2_PROXY_HOST)
    auth_port=$(${BIN}/dotenv -f "${ENV_FILE}" get OAUTH2_PROXY_HTTPS_PORT)
    end="${issuer}end-session/"
    encoded=$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=""))' "${end}")
    echo "https://${auth_host}${auth_port}/oauth2/sign_out?rd=${encoded}"
}

apply_authentik() {
    local auth_env issuer client_id client_secret
    auth_env=$(authentik_env_file)
    issuer=$(authentik_issuer)
    client_id=$(${BIN}/dotenv -f "${auth_env}" get AUTHENTIK_OAUTH2_PROXY_CLIENT_ID)
    client_secret=$(${BIN}/dotenv -f "${auth_env}" get AUTHENTIK_OAUTH2_PROXY_CLIENT_SECRET)
    if [[ -z "${client_id}" || -z "${client_secret}" ]]; then
        fault "Authentik has no oauth2-proxy client yet. Run 'make authentik config' (and install) so the blueprint client id and secret exist."
    fi
    ${BIN}/reconfigure "${ENV_FILE}" \
        OAUTH2_PROXY_PROVIDER=oidc \
        OAUTH2_PROXY_OIDC_ISSUER_URL="${issuer}" \
        "OAUTH2_PROXY_SCOPE=openid email profile" \
        OAUTH2_PROXY_OIDC_GROUPS_CLAIM=groups \
        OAUTH2_PROXY_CLIENT_ID="${client_id}" \
        OAUTH2_PROXY_BACKEND_LOGOUT_URL=
    ## dotenv prints the value it writes. Keep the client secret off the terminal.
    ## One KEY=VALUE argument: a bare key deletes that line, and a second argument is ignored.
    ${BIN}/dotenv -f "${ENV_FILE}" set "OAUTH2_PROXY_CLIENT_SECRET=${client_secret}" >/dev/null
    echo "oauth2-proxy will use Authentik issuer ${issuer}"
    echo "Logout ends the oauth2-proxy cookie and the Authentik session."
    echo "Logout URL (after install):"
    authentik_logout_url
    ## Existing Authentik: the blueprint sets this, and so does
    ## `make authentik install`. Apply it now when Authentik is already up.
    if (cd "${ROOT_DIR}/authentik" && ENV_FILE="$(authentik_env_file)" ROOT_DIR="${ROOT_DIR}" bash ./bootstrap.sh ensure-invalidation-flow); then
        echo "Authentik providers use invalidation flow default-invalidation-flow."
    else
        echo "Authentik is not ready to update its logout flow. Run 'make authentik install' (or 'make authentik ensure-invalidation-flow' once it is up)."
    fi
}

case "${1:-apply}" in
    apply) apply_authentik ;;
    logout-url) authentik_logout_url ;;
    *) fault "Usage: configure_authentik.sh [logout-url]" ;;
esac
