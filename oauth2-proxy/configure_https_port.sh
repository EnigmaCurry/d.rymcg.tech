#!/bin/bash

BIN=${ROOT_DIR}/_scripts
source ${BIN}/funcs.sh

ROOT_DOMAIN=$(get_root_domain)
DOCKER_CONTEXT=$(${BIN}/docker_context)

if [[ -n "${DRT_ENV_DIR:-}" ]]; then
    _root_env="${DRT_ENV_DIR}/.env_${DOCKER_CONTEXT}"
else
    _root_env="${ROOT_DIR}/.env_${DOCKER_CONTEXT}"
fi
PUBLIC_HTTPS_PORT=$(${BIN}/dotenv -f "${_root_env}" get PUBLIC_HTTPS_PORT);
if [[ "$PUBLIC_HTTPS_PORT" == "443" ]]; then
    PUBLIC_HTTPS_PORT=""
else
    PUBLIC_HTTPS_PORT=":${PUBLIC_HTTPS_PORT}"
fi
${BIN}/reconfigure ${ENV_FILE} OAUTH2_PROXY_HTTPS_PORT=${PUBLIC_HTTPS_PORT}
