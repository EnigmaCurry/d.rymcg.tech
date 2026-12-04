#!/bin/bash
## drtctl common helpers: logging, inventory, dry-run, ssh, age, S3.
## Sourced by _scripts/drtctl/drtctl. Provider drivers live in providers/.
##
## Tool files live in the checkout (DRTCTL_HOME). Per-server state lives in
## DRTCTL_STATE_DIR, outside the repo, so a checkout never holds a domain,
## host name, or key.

# shellcheck disable=SC2034  # many globals are used by the sourcing script

DRTCTL_HOME="${DRTCTL_HOME:-$(readlink -f "$(dirname "${BASH_SOURCE[0]}")/..")}"
## drtctl lives in _scripts/drtctl, so the checkout root is two levels up.
REPO_ROOT=$(readlink -f "${DRTCTL_HOME}/../..")
## Shared with the e2e suite; drtctl does not vendor a copy.
E2E_BOOTSTRAP="${REPO_ROOT}/_e2e/lib/remote_bootstrap.sh"
STATE_DIR="${DRTCTL_STATE_DIR:-${XDG_DATA_HOME:-${HOME}/.local/share}/drtctl}"
INV_DIR="${STATE_DIR}/inventory"
SSH_DIR="${STATE_DIR}/ssh"
LOG_DIR="${STATE_DIR}/logs"
LIB_DIR="${DRTCTL_HOME}/lib"
DRY_RUN="${DRTCTL_DRY_RUN:-0}"
## Placeholder values used only by dry-run, so later steps can print:
DRY_IP="203.0.113.10"
DRY_ID="DRY-RUN-ID"
## Remote repo path on the sworkstation (expanded by the remote shell):
# shellcheck disable=SC2016  # expanded by the remote shell on purpose
REMOTE_REPO='$HOME/git/vendor/enigmacurry/d.rymcg.tech'

## Core settings. Provider drivers append PROVIDER_CONFIG_KEYS / PROVIDER_STATE_KEYS.
## Everything in the inventory is NON-SECRET:
CONFIG_KEYS=(NAME PROVIDER HOST ROOT_DOMAIN ADMIN_USER
             USER_SSH_KEY USER_SSH_FINGERPRINT BOT_SSH_KEY
             GIT_URL GIT_REF TIMEZONE ACME_CA ACME_EMAIL APP_SOURCERANGE
             USER_AGE_RECIPIENT BOT_AGE_RECIPIENT AGE_RECIPIENTS
             S3_BUCKET S3_ENDPOINT S3_REGION S3_PREFIX S3_CREDS_FILE)
STATE_KEYS=(PHASES_DONE APPS UPDATED)
PROVIDER_CONFIG_KEYS=()
PROVIDER_STATE_KEYS=()

## ---------------------------------------------------------------- output
info()  { echo "## $*" >&2; }
warn()  { echo "WARNING: $*" >&2; }
fault() { echo "ERROR: $*" >&2; exit 1; }
is_dry() { [[ "${DRY_RUN}" == "1" ]]; }

## Print a command as a copy-pasteable line:
show_cmd() { local a out=""; for a in "$@"; do out+=" $(printf '%q' "${a}")"; done; echo "+${out}" >&2; }

## rw CMD... : a MUTATING command. Dry-run prints it instead of running it.
rw() {
    if is_dry; then echo -n "DRY-RUN " >&2; show_cmd "$@"; return 0; fi
    show_cmd "$@"; "$@"
}
## rw_capture PLACEHOLDER CMD... : mutating command whose stdout is captured.
rw_capture() {
    local placeholder="$1"; shift
    if is_dry; then echo -n "DRY-RUN " >&2; show_cmd "$@"; echo "${placeholder}"; return 0; fi
    show_cmd "$@"; "$@"
}
## ro CMD... : a read-only command. Dry-run still prints it, and runs it only
## when DRTCTL_DRY_RUN_READS=1 (default: don't touch the network at all).
ro() {
    if is_dry && [[ "${DRTCTL_DRY_RUN_READS:-0}" != "1" ]]; then
        echo -n "DRY-RUN (read) " >&2; show_cmd "$@"; return 0
    fi
    "$@"
}

## ------------------------------------------------------------- inventory
inv_file() { echo "${INV_DIR}/${NAME}.env"; }

valid_name() { [[ "$1" =~ ^[a-z0-9][a-z0-9-]{0,40}$ ]]; }

load_inventory() {
    ## load_inventory [soft]
    local f; f=$(inv_file)
    if [[ ! -f "${f}" ]]; then
        [[ "${1:-}" == soft ]] && { PROVIDER="${PROVIDER:-digitalocean}"; return 0; }
        fault "No inventory for '${NAME}'. Create it with: drtctl init ${NAME}"
    fi
    # shellcheck source=/dev/null
    source "${f}"
    migrate_inventory
    provider_load
}

## Read older DigitalOcean-only inventories into the provider-neutral names.
migrate_inventory() {
    PROVIDER="${PROVIDER:-digitalocean}"
    HOST="${HOST:-${DROPLET_IP:-}}"
    USER_SSH_KEY="${USER_SSH_KEY:-${USER_PUBKEY:-}}"
    USER_SSH_FINGERPRINT="${USER_SSH_FINGERPRINT:-${USER_PUBKEY_CONFIRMED_FPR:-}}"
    DO_DNS_ZONE="${DO_DNS_ZONE:-${DOMAIN:-}}"
    DO_SUBDOMAIN="${DO_SUBDOMAIN:-${SUBDOMAIN:-}}"
    DO_REGION="${DO_REGION:-${REGION:-}}"
    DO_SIZE="${DO_SIZE:-${SIZE:-}}"
    DO_IMAGE="${DO_IMAGE:-${IMAGE:-}}"
    DO_BACKUP_WEEKDAY="${DO_BACKUP_WEEKDAY:-${BACKUP_WEEKDAY:-}}"
    DO_BACKUP_HOUR="${DO_BACKUP_HOUR:-${BACKUP_HOUR:-}}"
    DO_BACKUPS="${DO_BACKUPS:-${BACKUPS:-}}"
    DO_DROPLET_ID="${DO_DROPLET_ID:-${DROPLET_ID:-}}"
    DO_FIREWALL_ID="${DO_FIREWALL_ID:-${FIREWALL_ID:-}}"
    DO_BOT_KEY_ID="${DO_BOT_KEY_ID:-${BOT_KEY_ID:-}}"
    DO_USER_KEY_ID="${DO_USER_KEY_ID:-${USER_KEY_ID:-}}"
    DO_DNS_RECORD_IDS="${DO_DNS_RECORD_IDS:-${DNS_RECORD_IDS:-}}"
    DO_TAG="${DO_TAG:-${TAG:-}}"
    S3_BUCKET="${S3_BUCKET:-${SPACES_BUCKET:-}}"
    S3_REGION="${S3_REGION:-${SPACES_REGION:-}}"
    if [[ -z "${ROOT_DOMAIN:-}" && -n "${DO_DNS_ZONE:-}" ]]; then
        if [[ "${DO_SUBDOMAIN:-@}" == "@" || -z "${DO_SUBDOMAIN:-}" ]]; then
            ROOT_DOMAIN="${DO_DNS_ZONE}"
        else
            ROOT_DOMAIN="${DO_SUBDOMAIN}.${DO_DNS_ZONE}"
        fi
    fi
    if [[ -z "${S3_ENDPOINT:-}" && -n "${S3_REGION:-}" && "${PROVIDER}" == digitalocean ]]; then
        S3_ENDPOINT="https://${S3_REGION}.digitaloceanspaces.com"
    fi
    S3_PREFIX="${S3_PREFIX:-d-ry/${NAME:-}/}"
}

ensure_state_dirs() {
    mkdir -p "${INV_DIR}" "${SSH_DIR}" "${LOG_DIR}"
    chmod 700 "${STATE_DIR}" "${INV_DIR}" "${SSH_DIR}" "${LOG_DIR}"
}

save_inventory() {
    ## Mutating DigitalOcean verbs skip the write during dry-run so placeholder
    ## IDs are never stored. Local verbs (init, confirm-user-key) set
    ## SAVE_INVENTORY_KEEP=1 for the call: they only touch this state dir, and
    ## a later dry-run plan/up-infra needs the file they just wrote.
    local keep="${SAVE_INVENTORY_KEEP:-}"
    SAVE_INVENTORY_KEEP=
    if is_dry && [[ "${keep}" != 1 ]]; then
        info "(dry-run: inventory not saved)"
        return 0
    fi
    ensure_state_dirs
    local f k; f=$(inv_file)
    UPDATED=$(date -Is)
    {
        echo "## drtctl inventory for '${NAME}' (NON-SECRET: no passwords, tokens or private keys)"
        echo "## Settings:"
        for k in "${CONFIG_KEYS[@]}" ${PROVIDER_CONFIG_KEYS[@]+"${PROVIDER_CONFIG_KEYS[@]}"}; do printf '%s=%q\n' "${k}" "${!k:-}"; done
        echo "## Runtime state (resource IDs):"
        for k in "${STATE_KEYS[@]}" ${PROVIDER_STATE_KEYS[@]+"${PROVIDER_STATE_KEYS[@]}"}; do printf '%s=%q\n' "${k}" "${!k:-}"; done
    } > "${f}.tmp"
    mv "${f}.tmp" "${f}"
    chmod 600 "${f}"
}

list_add() { ## list_add VARNAME ITEM - add to a comma list, no duplicates
    local var="$1" item="$2" cur="${!1:-}"
    case ",${cur}," in *",${item},"*) ;; *) printf -v "${var}" '%s' "${cur:+${cur},}${item}" ;; esac
}
list_has() { case ",${!1:-}," in *",$2,"*) return 0 ;; esac; return 1; }

mark_phase_done() { list_add PHASES_DONE "$1"; save_inventory; }

## ------------------------------------------------------------ derived
root_domain() { echo "${ROOT_DOMAIN:-}"; }

bot_key()      { echo "${SSH_DIR}/${NAME}/id_ed25519"; }
known_hosts()  { echo "${SSH_DIR}/${NAME}/known_hosts"; }
md5_fpr()      { ssh-keygen -E md5 -lf "$1" | awk '{print $2}' | sed 's/^MD5://'; }
sha_fpr()      { ssh-keygen -lf "$1" | awk '{print $2}'; }
pubkey_sha_fpr() { ## fingerprint of a public key given as a string
    local t; t=$(mktemp); echo "$1" > "${t}"; sha_fpr "${t}" 2>/dev/null; rm -f "${t}"; }

require_yes() {
    [[ "${YES:-false}" == "true" ]] && return 0
    is_dry && { info "(dry-run: --yes not required)"; return 0; }
    fault "$1 changes infrastructure. Re-run with --yes after the user confirmed in chat."
}

require_delete_backups() {
    ## Not waived by dry-run. --yes is a separate check.
    [[ "${DELETE_BACKUPS:-false}" == true ]] && return 0
    fault "$1"
}

## DNS is optional. A provider that owns the zone defines provider_dns_record.
dns_record() {
    if declare -F provider_dns_record >/dev/null; then
        provider_dns_record "$@"
    else
        info "Provider '${PROVIDER}' does not manage DNS. Create this record yourself: $*"
    fi
}

provider_load() {
    local p="${PROVIDER:-digitalocean}"
    local f="${DRTCTL_HOME}/providers/${p}.sh"
    [[ -f "${f}" ]] || fault "No drtctl provider '${p}' (${f})."
    # shellcheck source=/dev/null
    source "${f}"
}

## S3 upload URL. S3_ENDPOINT is the service host without the bucket
## (https://nyc3.digitaloceanspaces.com, https://s3.amazonaws.com, a MinIO URL).
s3_object_url() {
    local object="$1"
    local endpoint="${S3_ENDPOINT%/}"
    local prefix="${S3_PREFIX:-}"
    echo "${endpoint}/${S3_BUCKET}/${prefix}${object}"
}

s3_load_creds() {
    if [[ -n "${S3_CREDS_FILE:-}" ]]; then
        # shellcheck source=/dev/null
        source "${S3_CREDS_FILE}"
    fi
    S3_ACCESS_KEY="${S3_ACCESS_KEY_ID:-${AWS_ACCESS_KEY_ID:-${SPACES_ACCESS_KEY_ID:-}}}"
    S3_SECRET_KEY="${S3_SECRET_ACCESS_KEY:-${AWS_SECRET_ACCESS_KEY:-${SPACES_SECRET_ACCESS_KEY:-}}}"
}

## ---------------------------------------------------------------- ssh
ssh_opts() {
    echo "-i $(bot_key) -o IdentitiesOnly=yes -o UserKnownHostsFile=$(known_hosts) -o StrictHostKeyChecking=accept-new -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=30"
}

remote_as() {
    ## remote_as USER COMMAND - run COMMAND on the droplet as USER. stdin is
    ## /dev/null so every d.rymcg.tech `confirm` takes its non-TTY path.
    ## Retries on ssh exit 255 (connection-level failure; from e2e_ssh).
    local user="$1"; shift
    local ip="${HOST:-}"
    if is_dry; then
        echo "DRY-RUN ssh ${user}@${ip:-${DRY_IP}} <<'REMOTE'" >&2
        # shellcheck disable=SC2001
        echo "$*" | sed 's/^/    /' >&2
        echo "REMOTE" >&2
        return 0
    fi
    [[ -n "${ip}" ]] || fault "No HOST in the inventory (run up-infra first)."
    [[ -f "$(bot_key)" ]] || fault "No bot SSH key at $(bot_key). Run: drtctl keygen ${NAME} (or rekey)."
    local attempt rc
    # shellcheck disable=SC2046,SC2029  # word-split opts; command expands remotely by design
    for attempt in 1 2 3 4 5 6; do
        rc=0
        ssh $(ssh_opts) "${user}@${ip}" "$*" < /dev/null || rc=$?
        [[ ${rc} -ne 255 ]] && return ${rc}
        [[ ${attempt} -eq 6 ]] && return 255
        echo "## [retry] ssh failed (exit 255); attempt ${attempt}/6, backing off $((attempt * 4))s" >&2
        sleep $((attempt * 4))
    done
}
remote_root()  { remote_as root "$@"; }
remote_admin() { remote_as "${ADMIN_USER}" "$@"; }

remote_sh() {
    ## Run a shell snippet as the admin user inside the repo, with this
    ## server's docker context selected (from e2e_remote_sh):
    remote_admin "set -eo pipefail
trap 'echo \"ERROR: remote command failed (exit \$?): \$BASH_COMMAND\" >&2' ERR
cd ${REMOTE_REPO}
export DOCKER_CONTEXT=${NAME} PATH=\"\$PATH:\$HOME/.local/bin:\$PWD/_scripts/user\"
$*"
}

remote_make() {
    ## remote_make <project|.> [args...] - make on the droplet (from e2e_make):
    local project="$1"; shift
    local args="" a
    for a in "$@"; do args+=" $(printf '%q' "${a}")"; done
    if [[ "${project}" != "." ]] && [[ "${args}" != *" instance="* ]]; then args+=" instance=default"; fi
    remote_sh "make -C $(printf '%q' "${project}")${args}"
}

tls_probe() {
    ## tls_probe HOST [port] - certificate subject+issuer served for HOST
    ## (connects to the droplet IP directly, so DNS caching doesn't matter):
    local host="$1" port="${2:-443}"
    is_dry && { echo "DRY-RUN tls probe ${host}:${port} via ${HOST:-${DRY_IP}}" >&2; return 0; }
    timeout 15 openssl s_client -connect "${HOST}:${port}" -servername "${host}" </dev/null 2>/dev/null \
        | openssl x509 -noout -subject -issuer -enddate 2>/dev/null
}
