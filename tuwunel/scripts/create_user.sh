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

# Recover raw make command-line values. GNU Make expands $... in
# command-line variables before the recipe environment is built.
make_arg() {
    local key="$1"
    local pid=$$
    local cmd arg value
    local found
    local _
    for _ in 1 2 3 4 5 6; do
        pid=$(awk '/^PPid:/ {print $2}' "/proc/${pid}/status" 2>/dev/null || true)
        if [[ -z "${pid}" || "${pid}" == "0" || ! -r "/proc/${pid}/cmdline" ]]; then
            return 1
        fi
        cmd=
        IFS= read -r -d '' cmd < "/proc/${pid}/cmdline" || true
        case "${cmd}" in
            make|*/make)
                found=false
                value=
                while IFS= read -r -d '' arg; do
                    if [[ "${arg}" == "${key}="* ]]; then
                        value="${arg#"${key}="}"
                        found=true
                    fi
                done < "/proc/${pid}/cmdline"
                if [[ "${found}" == "true" ]]; then
                    printf '%s' "${value}"
                    return 0
                fi
                return 1
                ;;
        esac
    done
    return 1
}

if raw_user=$(make_arg user); then
    user="${raw_user}"
else
    user="${user:-}"
fi

if raw_password=$(make_arg password); then
    password="${raw_password}"
    password_from_cli=true
else
    password="${password:-}"
    password_from_cli=false
fi

if [[ "${MODE}" != "user" && "${MODE}" != "admin" ]]; then
    echo "Error: MODE must be user or admin." >&2
    exit 1
fi

if [[ -z "${user}" ]]; then
    echo "Error: pass user=<username>." >&2
    exit 1
fi

# Tuwunel v2.1.1 lowercases the localpart and then applies
# validate_strict(): a-z 0-9 . _ = - / +. Reject uppercase, '~',
# and a leading '-' before stopping the running server.
if [[ ! "${user}" =~ ^[0-9a-z._=+/-]+$ ]]; then
    echo "Error: username must be lowercase and may contain only letters, digits, '.', '_', '=', '+', '/', and '-'." >&2
    exit 1
fi
if [[ "${user}" == -* ]]; then
    echo "Error: username must not start with '-'." >&2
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

if [[ -n "${password}" && "${password}" =~ [[:space:]] ]]; then
    echo "Error: password must not contain whitespace." >&2
    exit 1
fi

if [[ -n "${DRT_ENV_DIR:-}" ]]; then
    override="${DRT_ENV_DIR}/tuwunel/docker-compose.override_${DOCKER_CONTEXT}_${INSTANCE}.yaml"
else
    override="docker-compose.override_${DOCKER_CONTEXT}_${INSTANCE}.yaml"
fi

compose=(docker compose --env-file "${ENV_FILE}" --project-name "${PROJECT_NAME}" -f docker-compose.yaml)
if [[ -f "${override}" ]]; then
    compose+=(-f "${override}")
elif [[ -n "${DRT_ENV_DIR:-}" ]]; then
    echo "Error: compose override not found: ${override}" >&2
    exit 1
fi

if ! services_out=$("${compose[@]}" ps -a --services); then
    echo "Error: could not list Tuwunel containers for this instance." >&2
    exit 1
fi
if ! grep -qx tuwunel <<< "${services_out}"; then
    echo "Error: Tuwunel is not installed for this instance. Run make install first." >&2
    exit 1
fi

running=false
if ! state=$("${compose[@]}" ps -a --format '{{.State}}' tuwunel); then
    echo "Error: could not read Tuwunel container state." >&2
    exit 1
fi
if [[ "${state}" == "running" || "${state}" == "restarting" ]]; then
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
# '--' keeps a leading '-' in the password from being parsed as a flag.
# The official image has no shell, so a supplied password is passed on
# the tuwunel argv of this one-shot container. It is not written to .env.
execute_create="users create-user -- ${user}"
if [[ -n "${password}" ]]; then
    execute_create="${execute_create} ${password}"
fi

run_args=(
    run --rm --no-deps -T
    --label traefik.enable=false
    --label backup-volume.stop-during-backup=false
)
if [[ "${MODE}" == "user" ]]; then
    # users create-user hardcodes first-user admin unless this is off.
    run_args+=(-e TUWUNEL_REGISTRATION__GRANT_ADMIN_TO_FIRST_USER=false)
fi
run_args+=(tuwunel --maintenance --execute "${execute_create}")
if [[ "${MODE}" == "admin" ]]; then
    run_args+=(--execute "users make-user-admin -- ${user}")
fi
run_args+=(--execute "server shutdown")

echo "Creating ${user} with a one-shot maintenance container..."
if [[ -z "${password}" ]]; then
    echo "Tuwunel prints the generated account password once in the command output below."
elif [[ "${password_from_cli}" == "true" ]]; then
    echo "A password supplied on the make command line is visible in process lists."
fi
"${compose[@]}" "${run_args[@]}"

if [[ "${MODE}" == "admin" ]]; then
    echo "Created admin user ${user}."
else
    echo "Created user ${user}."
fi
