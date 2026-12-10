#!/bin/bash
# Interactive bifrost config. The Makefile sets BIN, ENV_FILE, and the
# context variables, then runs this so the prompt order can be tested
# without the rest of the make includes.
set -u

: "${BIN:?}"
: "${ENV_FILE:?}"
: "${ROOT_DIR:=}"
: "${DOCKER_CONTEXT:=}"
: "${ROOT_DOMAIN:=}"
: "${INSTANCE_URL_SUFFIX:=}"
: "${DRT_ENV_DIR:=}"
: "${MAKE:=make}"

here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)

"${BIN}/reconfigure_ask" "${ENV_FILE}" BIFROST_TRAEFIK_HOST "Enter the Bifrost inference domain name" "bifrost${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}"
"${BIN}/reconfigure" "${ENV_FILE}" "BIFROST_INSTANCE=${instance:-default}"
echo

admin_default=no
if [[ "$("${BIN}/dotenv" -f "${ENV_FILE}" get BIFROST_ADMIN_ENABLED 2>/dev/null || true)" == "true" ]]; then
    admin_default=yes
fi
# One question mark: the prompt has none, and confirm appends "?".
# Do not put "?" in the prompt as well, or script-wizard shows "??".
"${BIN}/confirm" "${admin_default}" "Expose the Bifrost admin UI on its own hostname" "?"
admin_status=$?
if [[ "${admin_status}" -eq 0 ]]; then
    "${BIN}/reconfigure" "${ENV_FILE}" BIFROST_ADMIN_ENABLED=true
    "${BIN}/reconfigure_ask" "${ENV_FILE}" BIFROST_ADMIN_TRAEFIK_HOST "Enter the Bifrost admin domain name" "bifrost-admin${INSTANCE_URL_SUFFIX}.${ROOT_DOMAIN}"
    "${BIN}/reconfigure_ask" "${ENV_FILE}" BIFROST_ADMIN_IP_SOURCERANGE "Enter the CIDR allowlist for the admin host only (0.0.0.0/0 allows any source; narrow this)" "0.0.0.0/0"
    "${BIN}/reconfigure_auth" "${ENV_FILE}" BIFROST "Admin host authentication. Choose OAuth2 or mTLS, or leave the admin host limited to the IP allowlist." oauth,mtls
elif [[ "${admin_status}" -eq 2 ]]; then
    echo "Config canceled." >&2
    exit 2
else
    "${BIN}/reconfigure" "${ENV_FILE}" BIFROST_ADMIN_ENABLED=false
fi
echo

# After the hosts are saved. A blank list becomes the admin origin
# (when that UI is on) plus the inference origin. * is not the default.
cors_default=$(ENV_FILE="${ENV_FILE}" python3 -c 'import os,sys; sys.path.insert(0,"scripts"); import bifrost_admin as a; print(",".join(a.cors_origins_for_env(os.environ["ENV_FILE"])))')
if [[ -n "${cors_default}" ]]; then
    "${BIN}/reconfigure_ask" "${ENV_FILE}" BIFROST_CORS_ALLOWED_ORIGINS "Enter the browser origins allowed to call Bifrost (comma-separated). The default is the admin host when that UI is on, plus the inference host" "${cors_default}"
else
    ALLOW_BLANK=1 "${BIN}/reconfigure_ask" "${ENV_FILE}" BIFROST_CORS_ALLOWED_ORIGINS "Enter the browser origins allowed to call Bifrost (comma-separated). The default is the admin host when that UI is on, plus the inference host" "-"
fi
echo

host_default=$(DOCKER_CONTEXT="${DOCKER_CONTEXT}" python3 -c 'import os,sys; sys.path.insert(0,"scripts"); import backend_config as b; print(b.default_provider_host(os.environ.get("DOCKER_CONTEXT","")))')
"${BIN}/reconfigure_ask" "${ENV_FILE}" BIFROST_PROVIDER_HOST "Enter the host label for model names (default is this Docker context; clients send <label>-llama/<model>)" "${host_default}"
echo
echo "Bifrost v2.9.0 rejects log retention below 1 day. Omitting the field counts as 0."
"${BIN}/reconfigure_ask_validate_regex" "${ENV_FILE}" BIFROST_LOG_RETENTION_DAYS "Enter how many days to keep request logs (at least 1)" 7 '^[1-9][0-9]*$'
echo

status_file=$(mktemp)
DOCKER_CONTEXT="${DOCKER_CONTEXT}" ENV_FILE="${ENV_FILE}" ROOT_DIR="${ROOT_DIR}" DRT_ENV_DIR="${DRT_ENV_DIR}" STATUS_FILE="${status_file}" \
    python3 "${here}/discover_backends.py" configure || true
rm -f "${status_file}"

# Old single-URL slots, if this env file still has them and no backend
# list yet. Running instances discovered above are kept.
ENV_FILE="${ENV_FILE}" DOCKER_CONTEXT="${DOCKER_CONTEXT}" python3 "${here}/bifrost_admin.py" migrate-legacy
echo

if [[ -t 0 ]]; then
    while true; do
        "${BIN}/confirm" no "Add a remote backend (a llama.cpp or vLLM server on another host)" "?"
        remote_status=$?
        if [[ "${remote_status}" -eq 0 ]]; then
            if ! NAME= URL= TOKEN= APP= PRIVATE= MODEL= "${MAKE}" --no-print-directory backend-add; then
                echo "Could not add the remote backend. Config stopped." >&2
                exit 1
            fi
        elif [[ "${remote_status}" -eq 2 ]]; then
            echo "Config canceled." >&2
            exit 2
        else
            break
        fi
    done
fi
echo
echo "Join the same Docker network as llama.cpp and vLLM so Bifrost can reach their aliases."
ALLOW_BLANK=1 "${BIN}/reconfigure_ask" "${ENV_FILE}" BIFROST_BACKEND_NETWORK "Enter the external Docker network name (for example llm-backends), or leave blank"
"${BIN}/reconfigure_ask" "${ENV_FILE}" BIFROST_BACKEND_ALIAS "Enter this container's DNS alias on that network" bifrost
echo
ENV_FILE="${ENV_FILE}" python3 "${here}/bifrost_admin.py" ensure-secrets
echo "Admin username, password, and setup token are in ${ENV_FILE}. The password and setup token were not printed."
