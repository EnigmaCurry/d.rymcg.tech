#!/bin/bash
# Encode, decode, and store TUWUNEL_OIDC_CLIENT_SECRET.
# Docker Compose interpolates an --env-file before the container starts.
# A raw $ starts a variable, and a space followed by # starts a comment.
# Single quotes keep the literal bytes, including $ and " #". Compose
# delivers those bytes to the container; `compose config` rewrites $ as
# $$ so the rendered file can be parsed again.
# A secret that contains a single quote cannot use that encoding, so
# this helper rejects it. Newlines are rejected too.
# Does not print the secret.

set -euo pipefail

oidc_secret_reject() {
    echo "Error: $*" >&2
    return 1
}

# Print the Compose-safe stored form of a raw secret.
oidc_secret_encode() {
    local secret="$1"
    if [[ "${secret}" == *$'\n'* || "${secret}" == *$'\r'* ]]; then
        oidc_secret_reject "TUWUNEL_OIDC_CLIENT_SECRET must not contain a newline."
        return 1
    fi
    if [[ "${secret}" == *"'"* ]]; then
        oidc_secret_reject "TUWUNEL_OIDC_CLIENT_SECRET must not contain a single quote. Docker Compose cannot store that character safely in the instance env file."
        return 1
    fi
    printf "'%s'" "${secret}"
}

# Print the raw secret from a stored env-file value.
# Quoted values lose the surrounding quotes. A legacy unquoted value is
# returned unchanged so an older file still reads, but install refuses
# an unquoted value that Compose would truncate.
oidc_secret_decode() {
    local stored="$1"
    if [[ "${stored}" == \'*\' ]]; then
        stored="${stored:1:${#stored}-2}"
    fi
    printf '%s' "${stored}"
}

# Fail when Compose would not deliver the stored bytes unchanged.
oidc_secret_check_stored() {
    local stored="$1"
    local raw
    if [[ -z "${stored}" ]]; then
        oidc_secret_reject "TUWUNEL_OIDC_CLIENT_SECRET is empty."
        return 1
    fi
    if [[ "${stored}" == \'*\' ]]; then
        raw="$(oidc_secret_decode "${stored}")"
        if [[ "${raw}" == *"'"* ]]; then
            oidc_secret_reject "TUWUNEL_OIDC_CLIENT_SECRET is stored with a single quote. Run make set-oidc-secret."
            return 1
        fi
        return 0
    fi
    if [[ "${stored}" == *'$'* || "${stored}" == *' #'* || "${stored}" == *[[:space:]]* ]]; then
        oidc_secret_reject "TUWUNEL_OIDC_CLIENT_SECRET contains \$ , whitespace, or ' #', which Docker Compose would change. Run make set-oidc-secret so the value is stored in single quotes."
        return 1
    fi
}

oidc_secret_write() {
    local env_file="$1"
    local encoded="$2"
    local tmp line found=false
    tmp="$(mktemp)"
    while IFS= read -r line || [[ -n "${line}" ]]; do
        if [[ "${line}" == TUWUNEL_OIDC_CLIENT_SECRET=* ]]; then
            printf 'TUWUNEL_OIDC_CLIENT_SECRET=%s\n' "${encoded}"
            found=true
        else
            printf '%s\n' "${line}"
        fi
    done < "${env_file}" > "${tmp}"
    if [[ "${found}" != "true" ]]; then
        rm -f "${tmp}"
        oidc_secret_reject "TUWUNEL_OIDC_CLIENT_SECRET is missing from ${env_file}."
        return 1
    fi
    cat "${tmp}" > "${env_file}"
    rm -f "${tmp}"
}

oidc_secret_store() {
    local env_file="$1"
    local secret="$2"
    local encoded
    if [[ ! -f "${env_file}" ]]; then
        oidc_secret_reject "Environment file not found: ${env_file}"
        return 1
    fi
    if [[ -z "${secret}" ]]; then
        oidc_secret_reject "TUWUNEL_OIDC_CLIENT_SECRET is empty."
        return 1
    fi
    encoded="$(oidc_secret_encode "${secret}")"
    oidc_secret_write "${env_file}" "${encoded}"
    unset secret encoded
}

oidc_secret_set() {
    local env_file="$1"
    local secret
    if [[ ! -f "${env_file}" ]]; then
        oidc_secret_reject "Environment file not found: ${env_file}"
        return 1
    fi
    if [[ ! -t 0 ]]; then
        oidc_secret_reject "make set-oidc-secret needs a terminal so the secret can be typed without echo."
        return 1
    fi
    # -s keeps the secret off the screen. The value never goes on argv.
    read -r -s -p "OIDC client secret: " secret
    echo >&2
    oidc_secret_store "${env_file}" "${secret}"
    unset secret
    echo "Updated TUWUNEL_OIDC_CLIENT_SECRET"
}

# Read a secret from stdin and store it. Used by configure-authentik so the
# generated value never appears on argv, in shell history, or on stdout.
oidc_secret_store_stdin() {
    local env_file="$1"
    local secret
    secret="$(cat)"
    oidc_secret_store "${env_file}" "${secret}"
    unset secret
}

oidc_secret_read_stored() {
    local env_file="$1"
    : "${BIN:?}"
    "${BIN}/dotenv" -f "${env_file}" get TUWUNEL_OIDC_CLIENT_SECRET
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    : "${ENV_FILE:?}"
    case "${1:-set}" in
        set)
            oidc_secret_set "${ENV_FILE}"
            ;;
        store-stdin)
            oidc_secret_store_stdin "${ENV_FILE}"
            ;;
        decode)
            oidc_secret_decode "$(oidc_secret_read_stored "${ENV_FILE}")"
            echo
            ;;
        check)
            oidc_secret_check_stored "$(oidc_secret_read_stored "${ENV_FILE}")"
            ;;
        *)
            echo "Error: usage: oidc_secret.sh [set|store-stdin|decode|check]" >&2
            exit 1
            ;;
    esac
fi
