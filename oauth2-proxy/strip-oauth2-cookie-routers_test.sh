#!/bin/bash
# Render app routers and check cookie-strip middleware attachment.
#
# Usage: ./strip-oauth2-cookie-routers_test.sh

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
ROOT="$(cd .. && pwd)"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

command -v ytt >/dev/null || fail "ytt is not on PATH"

WHOAMI_COMMON=(
    --data-value project=whoami
    --data-value instance=default
    --data-value context=test
    --data-value traefik_host=whoami.example.com
    --data-value traefik_entrypoint=websecure
    --data-value ip_sourcerange=0.0.0.0/0
    --data-value 'authorized_group='
    --data-value homepage_labels_enable=false
    --data-value 'homepage_group_whoami='
    --data-value 'homepage_name_whoami='
    --data-value 'homepage_icon_whoami='
    --data-value 'homepage_description_whoami='
    --data-value 'homepage_show_stats_whoami='
    --data-value homepage_widget_enable=false
    --data-value 'homepage_widget_api_key='
)

render_whoami() {
    ytt -f "${ROOT}/whoami/docker-compose.instance.yaml" "${WHOAMI_COMMON[@]}" "$@"
}

public=$(render_whoami --data-value 'http_auth=' --data-value oauth2=false \
    --data-value enable_mtls_auth=false --data-value 'mtls_authorized_certs=' \
    --data-value traefik_plugins=true)
printf '%s\n' "${public}" | grep -q 'middlewares=whoami-default-whoami-ipallowlist,strip-oauth2-cookie@file' \
    || fail "unprotected whoami should attach strip-oauth2-cookie@file when plugins are enabled"
printf '%s\n' "${public}" | grep -q 'forward-auth@docker' \
    && fail "unprotected whoami must not attach forward-auth"

public_off=$(render_whoami --data-value 'http_auth=' --data-value oauth2=false \
    --data-value enable_mtls_auth=false --data-value 'mtls_authorized_certs=' \
    --data-value traefik_plugins=false)
printf '%s\n' "${public_off}" | grep -q 'strip-oauth2-cookie@file' \
    && fail "TRAEFIK_PLUGINS=false must not reference strip-oauth2-cookie@file"

basic=$(render_whoami --data-value 'http_auth=user:hash' --data-value oauth2=false \
    --data-value enable_mtls_auth=false --data-value 'mtls_authorized_certs=' \
    --data-value traefik_plugins=true)
printf '%s\n' "${basic}" | grep -q 'whoami-default-whoami-basicauth,strip-oauth2-cookie@file' \
    || fail "basic-auth whoami should attach strip-oauth2-cookie@file"

mtls=$(render_whoami --data-value 'http_auth=' --data-value oauth2=false \
    --data-value enable_mtls_auth=true --data-value 'mtls_authorized_certs=' \
    --data-value traefik_plugins=true)
printf '%s\n' "${mtls}" | grep -q 'mtls-header@file,strip-oauth2-cookie@file' \
    || fail "mTLS-only whoami should attach strip-oauth2-cookie@file"

oauth=$(render_whoami --data-value 'http_auth=' --data-value oauth2=true \
    --data-value enable_mtls_auth=false --data-value 'mtls_authorized_certs=' \
    --data-value traefik_plugins=true)
printf '%s\n' "${oauth}" | grep -q 'traefik.http.routers.whoami-default-whoami.middlewares=whoami-default-whoami-ipallowlist,forward-auth@docker' \
    || fail "OAuth2 whoami should keep forward-auth@docker"
printf '%s\n' "${oauth}" | grep 'traefik.http.routers.whoami-default-whoami.middlewares=' | grep -q 'strip-oauth2-cookie@file' \
    && fail "OAuth2 whoami must not double-strip on the main router"

grep -q 'traefik.http.routers.oauth2-proxy.middlewares=' "${ROOT}/oauth2-proxy/docker-compose.yaml" \
    && fail "oauth2-proxy public router must not attach cookie stripping"
grep -q 'strip-oauth2-cookie@file' "${ROOT}/oauth2-proxy/docker-compose.yaml" \
    && fail "oauth2-proxy compose must not reference strip-oauth2-cookie@file"
grep -q 'forward-auth.chain.middlewares=forward-auth-check@docker,strip-oauth2-cookie@docker' \
    "${ROOT}/oauth2-proxy/docker-compose.yaml" \
    || fail "OAuth2 apps still strip through the forward-auth chain"

file_on=$(ytt -f "${ROOT}/traefik/config/config-template/strip-oauth2-cookie.yml" \
    --data-value plugins=true --data-value strip_oauth2_cookie_name=_oauth2_proxy)
printf '%s\n' "${file_on}" | grep -q 'cookieName: _oauth2_proxy' \
    || fail "Traefik file provider should define strip-oauth2-cookie when plugins are enabled"
file_off=$(ytt -f "${ROOT}/traefik/config/config-template/strip-oauth2-cookie.yml" \
    --data-value plugins=false --data-value strip_oauth2_cookie_name=_oauth2_proxy)
printf '%s\n' "${file_off}" | grep -q 'stripoauth2cookie' \
    && fail "TRAEFIK_PLUGINS=false must omit the file-provider middleware"

custom=$(ytt -f "${ROOT}/traefik/config/config-template/strip-oauth2-cookie.yml" \
    --data-value plugins=true --data-value strip_oauth2_cookie_name=custom_session)
printf '%s\n' "${custom}" | grep -q 'cookieName: custom_session' \
    || fail "Traefik file middleware should honor TRAEFIK_STRIP_OAUTH2_COOKIE_NAME"

echo "ok"
