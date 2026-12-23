#!/bin/bash
set -e

CONFIG_DIR=/config
PICTRS_CONFIG_DIR=/pictrs-config

# Validate a pict-rs retention duration (eg. 7d, 12h). An invalid value makes
# pict-rs refuse to start, so fall back to the default with a warning instead.
validate_retention() {
    local name="$1" value="$2" default="$3"
    if [[ "${value}" =~ ^[0-9]+[mhdy]$ ]]; then
        echo "${value}"
    else
        echo "[ ! ] Invalid ${name}='${value}', expected a value like '7d' (units: m, h, d, y); using ${default}" >&2
        echo "${default}"
    fi
}

# Turn a comma-separated list of image hosts into an HJSON array. A blank list
# stays an empty array, which tells Lemmy to proxy every host.
bypass_domains_json() {
    local domains="${1//[[:space:]]/}"
    if [[ -z "${domains}" ]]; then
        echo "[]"
    else
        printf '["%s"]\n' "$(sed 's/,/", "/g' <<< "${domains}")"
    fi
}

# Defaults, so a missing or empty variable still produces a valid config.
export PICTRS_IMAGE_MODE="${PICTRS_IMAGE_MODE:-StoreLinkPreviews}"
case "${PICTRS_IMAGE_MODE}" in
    None | StoreLinkPreviews | ProxyAllImages) ;;
    *)
        echo "[ ! ] Invalid PICTRS_IMAGE_MODE='${PICTRS_IMAGE_MODE}', expected None, StoreLinkPreviews or ProxyAllImages; using StoreLinkPreviews" >&2
        export PICTRS_IMAGE_MODE=StoreLinkPreviews
        ;;
esac
export PICTRS_RETENTION_PROXY="$(validate_retention PICTRS_RETENTION_PROXY "${PICTRS_RETENTION_PROXY:-31d}" 31d)"
export PICTRS_RETENTION_VARIANTS="$(validate_retention PICTRS_RETENTION_VARIANTS "${PICTRS_RETENTION_VARIANTS:-7d}" 7d)"
export PROXY_BYPASS_DOMAINS_JSON="$(bypass_domains_json "${PICTRS_PROXY_BYPASS_DOMAINS-i.imgur.com}")"

create_config() {
    TEMPLATE=/template/config.hjson
    CONFIG=${CONFIG_DIR}/config.hjson

    mkdir -p ${CONFIG_DIR}
    cat ${TEMPLATE} | envsubst > ${CONFIG}
    echo "[ ! ] GENERATED NEW CONFIG FILE ::: ${CONFIG}"
    if [[ $PRINT_CONFIG == true ]]; then
        cat ${CONFIG}
    fi
}

create_config


create_pictrs_config() {
    TEMPLATE=/template/config.toml
    CONFIG=${PICTRS_CONFIG_DIR}/config.toml

    mkdir -p ${PICTRS_CONFIG_DIR}
    cat ${TEMPLATE} | envsubst > ${CONFIG}
    echo "[ ! ] GENERATED NEW PICTRS CONFIG FILE ::: ${CONFIG}"
    if [[ $PRINT_CONFIG == true ]]; then
        cat ${CONFIG}
    fi
}

create_pictrs_config
