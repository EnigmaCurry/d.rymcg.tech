#!/bin/bash
# Create a local Tuwunel account with a one-shot maintenance container.
# RocksDB holds an exclusive lock, so the running service is stopped
# first and started again afterwards when it was running.
# Does not write the password to the instance env file.

set -euo pipefail

: "${BIN:?}"
: "${ENV_FILE:?}"
: "${INSTANCE:=default}"
: "${DOCKER_CONTEXT:?}"
: "${PROJECT_NAME:?}"
: "${MODE:=user}"

user="${user:-}"
password="${password:-}"

if [[ "${MODE}" != "user" && "${MODE}" != "admin" ]]; then
    echo "Error: MODE must be user or admin." >&2
    exit 1
fi

if [[ -z "${user}" ]]; then
    echo "Error: pass user=<username>." >&2
    exit 1
fi

if [[ ! "${user}" =~ ^[0-9A-Za-z._~-]+$ ]]; then
    echo "Error: username may contain only letters, digits, '.', '_', '~', and '-'." >&2
    exit 1
fi

if [[ ! -f "${ENV_FILE}" ]]; then
    echo "Error: instance env file not found: ${ENV_FILE}" >&2
    exit 1
fi

if [[ -z "${password}" && -t 0 ]]; then
    # Prompt on the terminal only. A blank answer lets Tuwunel generate one.
    read -r -s -p "Password for ${user} (blank to auto-generate): " password
    echo >&2
fi

if [[ -n "${password}" ]]; then
    if [[ "${password}" =~ [[:space:]\"\'\`\$] ]]; then
        echo "Error: password must not contain whitespace, quotes, backticks, or \$." >&2
        exit 1
    fi
fi

if [[ -n "${DRT_ENV_DIR:-}" ]]; then
    override="${DRT_ENV_DIR}/tuwunel/docker-compose.override_${DOCKER_CONTEXT}_${INSTANCE}.yaml"
else
    override="docker-compose.override_${DOCKER_CONTEXT}_${INSTANCE}.yaml"
fi

compose=(docker compose --env-file "${ENV_FILE}" --project-name "${PROJECT_NAME}" -f docker-compose.yaml)
if [[ -f "${override}" ]]; then
    compose+=(-f "${override}")
fi

if ! "${compose[@]}" ps -a --services 2>/dev/null | grep -qx tuwunel; then
    echo "Error: Tuwunel is not installed for this instance. Run make install first." >&2
    exit 1
fi

running=false
if "${compose[@]}" ps --status running --services 2>/dev/null | grep -qx tuwunel; then
    running=true
fi

restart_if_needed() {
    if [[ "${running}" == "true" ]]; then
        echo "Starting tuwunel again..."
        "${compose[@]}" start tuwunel >/dev/null
    fi
}
trap restart_if_needed EXIT

if [[ "${running}" == "true" ]]; then
    echo "Stopping tuwunel so the maintenance container can open the database..."
    "${compose[@]}" stop tuwunel
fi

# --maintenance --execute stays running until server shutdown.
# The official image has no shell, so the password is passed on the
# tuwunel argv of this one-shot container. It is not written to .env.
execute_create="users create-user ${user}"
if [[ -n "${password}" ]]; then
    execute_create="${execute_create} ${password}"
fi

run_args=(run --rm --no-deps -T tuwunel --maintenance --execute "${execute_create}")
if [[ "${MODE}" == "admin" ]]; then
    run_args+=(--execute "users make-user-admin ${user}")
fi
run_args+=(--execute "server shutdown")

echo "Creating ${user} with a one-shot maintenance container..."
echo "Tuwunel prints the account password once in the command output below."
"${compose[@]}" "${run_args[@]}"

if [[ "${MODE}" == "admin" ]]; then
    echo "Created admin user ${user}."
else
    echo "Created user ${user}."
fi
