#!/bin/bash
## configure_other_oidc.sh - prompt for a generic OIDC issuer.
##
## Authentik is the default provider. This path is for anything else
## (a hosted IdP, a second Authentik, Keycloak, ...). The issuer URL must
## match that provider's discovery `issuer` claim, including any trailing slash.

BIN=${ROOT_DIR}/_scripts
source "${BIN}/funcs.sh"
set -euo pipefail

${BIN}/reconfigure_ask "${ENV_FILE}" OAUTH2_PROXY_OIDC_ISSUER_URL \
    "Enter the OIDC issuer URL (must match the discovery issuer claim exactly)" \
    "https://id.example.com/application/o/oauth2-proxy/"
${BIN}/reconfigure_ask "${ENV_FILE}" OAUTH2_PROXY_CLIENT_ID "Enter the OIDC client ID" ""
${BIN}/reconfigure_ask "${ENV_FILE}" OAUTH2_PROXY_CLIENT_SECRET "Enter the OIDC client secret" ""
${BIN}/reconfigure_ask "${ENV_FILE}" OAUTH2_PROXY_SCOPE "Enter the OIDC scopes" "openid email profile"
${BIN}/reconfigure_ask "${ENV_FILE}" OAUTH2_PROXY_OIDC_GROUPS_CLAIM \
    "Enter the groups claim (blank to skip group checks)" "groups"
${BIN}/reconfigure "${ENV_FILE}" OAUTH2_PROXY_PROVIDER=oidc OAUTH2_PROXY_BACKEND_LOGOUT_URL=
