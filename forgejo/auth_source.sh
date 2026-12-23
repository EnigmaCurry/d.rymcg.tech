#!/bin/bash
## auth_source.sh - register Authentik as a Forgejo OIDC authentication source.
##
## Skips cleanly when this Docker context has no Authentik config, so a
## Forgejo install that does not use Authentik is unchanged. The client
## secret is passed with `docker compose exec -e` and expanded inside the
## container, so it is not an argument of the Forgejo CLI on the host.
##
## Usage (ENV_FILE and ROOT_DIR set by the Makefile; run from forgejo/):
##   auth_source.sh ensure

BIN=${ROOT_DIR}/_scripts
# shellcheck source=../_scripts/funcs.sh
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

compose() {
    local context instance suffix override
    local -a files
    context=$(${BIN}/docker_context)
    instance=$(${BIN}/dotenv -f "${ENV_FILE}" get FORGEJO_INSTANCE)
    instance=${instance:-default}
    suffix=""
    [[ "${instance}" != "default" ]] && suffix="_${instance}"
    files=(-f docker-compose.yaml)
    if [[ -n "${DRT_ENV_DIR:-}" ]]; then
        override="${DRT_ENV_DIR}/forgejo/docker-compose.override_${context}_${instance}.yaml"
    else
        override="docker-compose.override_${context}_${instance}.yaml"
    fi
    [[ -f "${override}" ]] && files+=(-f "${override}")
    docker compose "${files[@]}" --env-file="${ENV_FILE}" --project-name="forgejo${suffix}" "$@"
}

case "${1:-ensure}" in
    ensure) ;;
    *) fault "Usage: auth_source.sh ensure" ;;
esac

auth_env=$(authentik_env_file)
if [[ ! -f "${auth_env}" ]]; then
    echo "Authentik is not configured in this Docker context; leaving Forgejo's auth sources unchanged."
    exit 0
fi

client_id=$(${BIN}/dotenv -f "${auth_env}" get AUTHENTIK_FORGEJO_CLIENT_ID)
client_secret=$(${BIN}/dotenv -f "${auth_env}" get AUTHENTIK_FORGEJO_CLIENT_SECRET)
host=$(${BIN}/dotenv -f "${auth_env}" get AUTHENTIK_TRAEFIK_HOST)
port=$(${BIN}/dotenv -f "${auth_env}" get AUTHENTIK_HTTPS_PORT)
admin_group=$(${BIN}/dotenv -f "${auth_env}" get AUTHENTIK_FORGEJO_ADMIN_GROUP)
if [[ -z "${client_id}" || -z "${client_secret}" || -z "${host}" ]]; then
    echo "Authentik has no Forgejo OAuth2 client yet; leaving Forgejo's auth sources unchanged."
    exit 0
fi
admin_group=${admin_group:-forgejo-admins}
discover="https://${host}${port}/application/o/forgejo/.well-known/openid-configuration"
icon="https://${host}${port}/static/dist/assets/icons/icon.png"

echo "Waiting for the Forgejo CLI ..."
ready=0
for _ in $(seq 1 30); do
    if compose exec -T forgejo forgejo admin user list >/dev/null 2>&1; then
        ready=1
        break
    fi
    sleep 2
done
[[ "${ready}" == 1 ]] || fault "Forgejo CLI is not responding; cannot register the Authentik auth source."

## Name is the second column of `forgejo admin auth list` (header on line 1).
auth_id=$(compose exec -T forgejo forgejo admin auth list | awk 'NR>1 && $2=="authentik" {print $1; exit}')
if [[ -n "${auth_id}" ]]; then
    verb="update-oauth --id ${auth_id}"
    echo "Updating Forgejo auth source authentik (id ${auth_id})."
else
    verb="add-oauth"
    echo "Adding Forgejo auth source authentik."
fi

## Single quotes: the host shell does not expand these. The container shell does.
compose exec -T \
    -e "AUTHENTIK_FORGEJO_CLIENT_ID=${client_id}" \
    -e "AUTHENTIK_FORGEJO_CLIENT_SECRET=${client_secret}" \
    -e "AUTHENTIK_OIDC_DISCOVERY=${discover}" \
    -e "AUTHENTIK_FORGEJO_ADMIN_GROUP=${admin_group}" \
    -e "AUTHENTIK_OIDC_ICON=${icon}" \
    forgejo sh -c \
    "forgejo admin auth ${verb} --name authentik --provider openidConnect --key \"\$AUTHENTIK_FORGEJO_CLIENT_ID\" --secret \"\$AUTHENTIK_FORGEJO_CLIENT_SECRET\" --auto-discover-url \"\$AUTHENTIK_OIDC_DISCOVERY\" --scopes email --scopes profile --group-claim-name groups --admin-group \"\$AUTHENTIK_FORGEJO_ADMIN_GROUP\" --icon-url \"\$AUTHENTIK_OIDC_ICON\" --skip-local-2fa"
echo "Forgejo OIDC source authentik is registered (${discover})."
