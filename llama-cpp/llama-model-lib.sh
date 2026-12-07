#!/bin/bash

## llama-model-lib.sh
## Shared plumbing for the llama.cpp model tools (add/list/delete/organize/
## manage-configs). Sourced after ${ROOT_DIR}/_scripts/funcs.sh.
##
## The tools work on the container's /models volume. When the service is
## running they use `docker compose exec`; otherwise they start one temporary
## container from the same service definition (`docker compose run`) and keep
## it for the duration of the command, so models can be managed while the
## service is stopped or broken.

LLAMA_SERVICE=""
LLAMA_ENV_FILE=""
LLAMA_COMPOSE="docker compose"
LLAMA_HELPER=""
LLAMA_ASSUME_YES="false"

## llama_tool_init SERVICE [ENV_FILE]
## Sets up compose access and registers cleanup of a temporary container.
llama_tool_init() {
    LLAMA_SERVICE="${1:-}"
    LLAMA_ENV_FILE="${2:-}"
    if [[ -z "${LLAMA_SERVICE}" ]]; then
        fault "Service name is required."
    fi
    if [[ -n "${LLAMA_ENV_FILE}" ]]; then
        LLAMA_COMPOSE="docker compose --env-file ${LLAMA_ENV_FILE}"
    fi
    ## Start the temporary container here (not lazily inside a subshell) so the
    ## main shell owns the name and the EXIT trap can remove it.
    if ! llama_service_running; then
        llama_start_helper
    fi
    ## Do not clobber an EXIT trap the caller installed; callers that set one
    ## must call llama_tool_cleanup from it.
    if [[ -z "$(trap -p EXIT)" ]]; then
        trap llama_tool_cleanup EXIT
    fi
}

llama_service_running() {
    local running
    running=$(${LLAMA_COMPOSE} ps --status running -q "${LLAMA_SERVICE}" 2>/dev/null) || return 1
    [[ -n "${running}" ]]
}

llama_tool_cleanup() {
    if [[ -n "${LLAMA_HELPER}" ]]; then
        docker rm -f "${LLAMA_HELPER}" >/dev/null 2>&1 || true
        LLAMA_HELPER=""
    fi
}

llama_start_helper() {
    ## Start a throwaway container from the service definition and keep it
    ## alive, so the many small file operations do not start a container each.
    local profile="${LLAMA_SERVICE#llama-}"
    local name="llama-model-tool-$$-${RANDOM}"
    local err
    if ! err=$(COMPOSE_PROFILES="${profile}" ${LLAMA_COMPOSE} run --rm -d -T \
            --no-deps --name "${name}" --entrypoint sleep \
            "${LLAMA_SERVICE}" infinity 2>&1 >/dev/null); then
        [[ -n "${err}" ]] && stderr "${err}"
        fault "Service '${LLAMA_SERVICE}' is not running and a temporary container could not be started from it."
    fi
    LLAMA_HELPER="${name}"
}

llama_exec() {
    if [[ -n "${LLAMA_HELPER}" ]]; then
        docker exec -i "${LLAMA_HELPER}" "$@"
    elif llama_service_running; then
        ${LLAMA_COMPOSE} exec -T "${LLAMA_SERVICE}" "$@"
    else
        llama_start_helper
        docker exec -i "${LLAMA_HELPER}" "$@"
    fi
}

## Variants: stdin closed (the default), and stdin kept for piped data.
llama_exec_no_stdin() {
    llama_exec "$@" < /dev/null
}

llama_exec_stdin() {
    llama_exec "$@"
}

## llama_confirm DEFAULT PROMPT [QUESTION]
## Like funcs.sh confirm(), but never answers "yes" just because stdin is not
## a terminal. Non-interactive callers must pass --yes (or YES=yes).
llama_confirm() {
    if [[ "${LLAMA_ASSUME_YES}" == "true" || "${YES:-no}" == "yes" ]]; then
        return 0
    fi
    if [[ ! -t 0 ]]; then
        stderr "Refusing to continue without confirmation in a non-interactive session."
        stderr "Re-run with --yes to proceed."
        return 1
    fi
    confirm "$@"
}

## llama_available_bytes [PATH]
## Free bytes on the filesystem holding PATH (inside the container).
llama_available_bytes() {
    local path="${1:-/models}"
    llama_exec_no_stdin df -Pk "${path}" 2>/dev/null \
        | awk 'NR == 2 { print $4 * 1024 }'
}

## strip_gguf NAME → NAME without a .gguf extension, in any case.
strip_gguf() {
    local name="$1"
    if [[ "${name,,}" == *.gguf ]]; then
        printf '%s' "${name:0:${#name}-5}"
    else
        printf '%s' "${name}"
    fi
}

## is_companion_name NAME → true for projectors, LoRA adapters, draft models
## and imatrix files, which are not models on their own.
is_companion_name() {
    local name
    name=$(strip_gguf "$1")
    local restore=0
    shopt -q nocasematch || restore=1
    shopt -s nocasematch
    local rc=1
    if [[ "${name}" == mmproj* ]]; then
        rc=0
    elif [[ "${name}" =~ ^(mtp|dspark|dflash)[-_.] ]]; then
        rc=0
    elif [[ "${name}" =~ [-_.](lora|adapters?)([-_.](bf16|f16|f32))?$ ]]; then
        rc=0
    elif [[ "${name}" =~ ^imatrix([-_.]|$) ]]; then
        rc=0
    fi
    (( restore )) && shopt -u nocasematch
    return ${rc}
}

## is_companion_file NAME → like is_companion_name, but projectors are handled
## separately by the caller, so mmproj* returns false ("not a model, but not
## this kind of companion either").
is_companion_file() {
    local name
    name=$(strip_gguf "$1")
    [[ "${name,,}" == mmproj* ]] && return 1
    is_companion_name "$1"
}

## is_draft_file NAME → true for draft-model companions (mtp/dspark/dflash).
is_draft_file() {
    local name
    name=$(strip_gguf "$1")
    local restore=0
    shopt -q nocasematch || restore=1
    shopt -s nocasematch
    local rc=1
    [[ "${name}" =~ ^(mtp|dspark|dflash)[-_.] ]] && rc=0
    (( restore )) && shopt -u nocasematch
    return ${rc}
}

## companion_base NAME → the model name a companion belongs to.
companion_base() {
    local base
    base=$(strip_gguf "$1")
    local restore=0
    shopt -q nocasematch || restore=1
    shopt -s nocasematch
    if [[ "${base}" =~ ^(mtp|dspark|dflash)[-_.](.*)$ ]]; then
        base="${BASH_REMATCH[2]}"
    elif [[ "${base}" =~ (.*)[-_.](lora|adapters?)([-_.](bf16|f16|f32))?$ ]]; then
        base="${BASH_REMATCH[1]}"
    elif [[ "${base}" =~ (.*)[-_.]imatrix.*$ ]]; then
        base="${BASH_REMATCH[1]}"
    fi
    (( restore )) && shopt -u nocasematch
    printf '%s' "${base}"
}

human_size() {
    local bytes="${1:-0}"
    if [[ ! "${bytes}" =~ ^[0-9]+$ ]]; then
        echo "unknown size"
    elif (( bytes >= 1073741824 )); then
        awk -v b="${bytes}" 'BEGIN { printf "%.2f GiB", b / 1073741824 }'
    elif (( bytes >= 1048576 )); then
        awk -v b="${bytes}" 'BEGIN { printf "%.1f MiB", b / 1048576 }'
    else
        awk -v b="${bytes}" 'BEGIN { printf "%.2f KiB", b / 1024 }'
    fi
}
