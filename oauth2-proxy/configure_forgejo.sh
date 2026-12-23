#!/bin/bash
## configure_forgejo.sh - point oauth2-proxy at a Forgejo OIDC issuer.
##
## Forgejo's discovery issuer is the instance root, with no trailing slash
## on current releases. The groups claim is named `groups`. With the
## `groups` scope it lists organization names and `org:team` (the team's
## lower-case name). Private org membership is omitted unless the scope
## also includes `read:organization`.
##
## Forgejo has no end-session endpoint. Logout is only the oauth2-proxy
## cookie. This script does not call Authentik.
##
## Usage (ENV_FILE and ROOT_DIR set by the Makefile):
##   configure_forgejo.sh            # wizard
##   configure_forgejo.sh apply      # domain and client are already in the env
##   configure_forgejo.sh logout-url # print the cookie-only sign-out URL

BIN=${ROOT_DIR}/_scripts
source "${BIN}/funcs.sh"
set -euo pipefail

forgejo_logout_url() {
    local auth_host auth_port
    auth_host=$(${BIN}/dotenv -f "${ENV_FILE}" get OAUTH2_PROXY_HOST)
    auth_port=$(${BIN}/dotenv -f "${ENV_FILE}" get OAUTH2_PROXY_HTTPS_PORT)
    if [[ -z "${auth_host}" ]]; then
        fault "OAUTH2_PROXY_HOST is empty."
    fi
    echo "https://${auth_host}${auth_port}/oauth2/sign_out"
}

write_forgejo_oidc() {
    ## Issuer, scope, and the groups claim. Keys that an env written before
    ## this variable existed will not have are added with dotenv, which
    ## appends a missing name. reconfigure refuses a missing name.
    local domain https issuer
    domain=$(${BIN}/dotenv -f "${ENV_FILE}" get OAUTH2_PROXY_FORGEJO_DOMAIN)
    if [[ -z "${domain}" ]]; then
        fault "OAUTH2_PROXY_FORGEJO_DOMAIN is empty."
    fi
    https=$(${BIN}/dotenv -f "${ENV_FILE}" get OAUTH2_PROXY_HTTPS_PORT)
    issuer="https://${domain}${https}"
    ${BIN}/reconfigure "${ENV_FILE}" \
        OAUTH2_PROXY_PROVIDER=oidc \
        OAUTH2_PROXY_OIDC_ISSUER_URL="${issuer}" \
        "OAUTH2_PROXY_SCOPE=openid email profile groups"
    ${BIN}/dotenv -f "${ENV_FILE}" set "OAUTH2_PROXY_OIDC_GROUPS_CLAIM=groups" >/dev/null
    ${BIN}/dotenv -f "${ENV_FILE}" set "OAUTH2_PROXY_BACKEND_LOGOUT_URL=" >/dev/null
    echo "oauth2-proxy will use Forgejo issuer ${issuer}"
    echo "Groups claim is groups (organization names and org:team). Scope includes groups."
    echo "Logout clears the oauth2-proxy cookie. Forgejo has no end-session endpoint."
    echo "Logout URL:"
    forgejo_logout_url
}

wizard() {
    local root_domain auth_host https domain
    root_domain=$(get_root_domain)
    ${BIN}/reconfigure_ask "${ENV_FILE}" OAUTH2_PROXY_FORGEJO_DOMAIN \
        "Enter your forgejo domain name" "git.${root_domain}"
    write_forgejo_oidc
    domain=$(${BIN}/dotenv -f "${ENV_FILE}" get OAUTH2_PROXY_FORGEJO_DOMAIN)
    https=$(${BIN}/dotenv -f "${ENV_FILE}" get OAUTH2_PROXY_HTTPS_PORT)
    auth_host=$(${BIN}/dotenv -f "${ENV_FILE}" get OAUTH2_PROXY_HOST)
    echo ""
    echo "Opening Forgejo applications page... (login as root)"
    echo "https://${domain}${https}/user/settings/applications"
    echo "You should now create a new OAuth2 application:"
    echo "  Application Name: ${auth_host}  (or whatever you like)"
    echo "  Redirect URI:     https://${auth_host}${https}/oauth2/callback"
    echo "  Confidential:     yes"
    xdg-open "https://${domain}${https}/user/settings/applications" 2>/dev/null || true
    ${BIN}/reconfigure_ask "${ENV_FILE}" OAUTH2_PROXY_CLIENT_ID "Copy and paste the OAuth2 client ID here" ""
    ${BIN}/reconfigure_ask "${ENV_FILE}" OAUTH2_PROXY_CLIENT_SECRET "Copy and paste the OAuth2 client secret here" ""
}

apply_existing() {
    local client_id client_secret
    client_id=$(${BIN}/dotenv -f "${ENV_FILE}" get OAUTH2_PROXY_CLIENT_ID)
    client_secret=$(${BIN}/dotenv -f "${ENV_FILE}" get OAUTH2_PROXY_CLIENT_SECRET)
    if [[ -z "${client_id}" || -z "${client_secret}" ]]; then
        fault "Forgejo client id and secret must already be in the env. Run 'make config' to paste them."
    fi
    write_forgejo_oidc
}

case "${1:-wizard}" in
    wizard) wizard ;;
    apply) apply_existing ;;
    logout-url) forgejo_logout_url ;;
    *) fault "Usage: configure_forgejo.sh [wizard|apply|logout-url]" ;;
esac
