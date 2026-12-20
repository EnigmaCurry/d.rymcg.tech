#!/bin/bash
# Check that forward-auth strips oauth2-proxy cookies after the auth check
# and that the public auth router still receives those cookies.
#
# Usage: ./forward-auth-cookie-strip_test.sh

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
ROOT="$(cd .. && pwd)"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

grep -q 'traefik.http.middlewares.forward-auth-check.forwardAuth.address=' docker-compose.yaml \
    || fail "forward-auth-check must own the forwardAuth address"
grep -q 'traefik.http.middlewares.strip-oauth2-cookie.plugin' docker-compose.yaml \
    && fail "oauth2-proxy must not define its own strip-oauth2-cookie middleware"
grep -q 'traefik.http.middlewares.forward-auth.chain.middlewares=forward-auth-check@docker,strip-oauth2-cookie@file' docker-compose.yaml \
    || fail "forward-auth must chain auth then strip-oauth2-cookie@file"
grep -q 'traefik.http.routers.oauth2-proxy.middlewares=' docker-compose.yaml \
    && fail "public oauth2-proxy router must not attach cookie stripping"
grep -q 'forward-auth-check.forwardAuth.authResponseHeaders=' docker-compose.instance.yaml \
    || fail "override must set authResponseHeaders on forward-auth-check"
grep -q 'OAUTH2_PROXY_COOKIE_NAME=' .env-dist \
    || fail ".env-dist must document OAUTH2_PROXY_COOKIE_NAME"
grep -q 'stripoauth2cookie:' "${ROOT}/traefik/config/traefik.yml" \
    || fail "Traefik static config must load stripoauth2cookie"
grep -q 'plugins/strip-oauth2-cookie' "${ROOT}/traefik/traefik/Dockerfile" \
    || fail "Traefik image must copy the vendored cookie-strip plugin"
grep -q 'check-traefik-stripoauth2cookie.sh' Makefile \
    || fail "install-hook-pre must check Traefik for stripoauth2cookie"
test -f "${ROOT}/traefik/config/config-template/strip-oauth2-cookie.yml" \
    || fail "Traefik file provider must define strip-oauth2-cookie"
grep -q 'TRAEFIK_STRIP_OAUTH2_COOKIE_NAME' "${ROOT}/traefik/.env-dist" \
    || fail "Traefik .env-dist must document the cookie name used by @file stripping"

bash "${ROOT}/traefik/traefik/plugins/strip-oauth2-cookie/plugin_test.sh"
bash ./check-traefik-stripoauth2cookie_test.sh
bash "${ROOT}/_scripts/check_traefik_strip_oauth2_cookie_file_test.sh"
bash "${ROOT}/traefik/check-strip-oauth2-cookie-middleware_test.sh"
bash ./strip-oauth2-cookie-routers_test.sh

echo "ok"
