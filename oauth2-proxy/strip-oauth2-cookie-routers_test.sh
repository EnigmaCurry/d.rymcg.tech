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
    --data-value enable_mtls_auth=false --data-value 'mtls_authorized_certs=')
printf '%s\n' "${public}" | grep -q 'middlewares=whoami-default-whoami-ipallowlist,strip-oauth2-cookie@file' \
    || fail "unprotected whoami should attach strip-oauth2-cookie@file"
printf '%s\n' "${public}" | grep -q 'forward-auth@docker' \
    && fail "unprotected whoami must not attach forward-auth"

basic=$(render_whoami --data-value 'http_auth=user:hash' --data-value oauth2=false \
    --data-value enable_mtls_auth=false --data-value 'mtls_authorized_certs=')
printf '%s\n' "${basic}" | grep -q 'whoami-default-whoami-basicauth,strip-oauth2-cookie@file' \
    || fail "basic-auth whoami should attach strip-oauth2-cookie@file"

mtls=$(render_whoami --data-value 'http_auth=' --data-value oauth2=false \
    --data-value enable_mtls_auth=true --data-value 'mtls_authorized_certs=')
printf '%s\n' "${mtls}" | grep -q 'mtls-header@file,strip-oauth2-cookie@file' \
    || fail "mTLS-only whoami should attach strip-oauth2-cookie@file"

oauth=$(render_whoami --data-value 'http_auth=' --data-value oauth2=true \
    --data-value enable_mtls_auth=false --data-value 'mtls_authorized_certs=')
printf '%s\n' "${oauth}" | grep 'traefik.http.routers.whoami-default-whoami.middlewares=' | grep -q 'forward-auth@docker' \
    || fail "OAuth2 whoami should keep forward-auth@docker"
printf '%s\n' "${oauth}" | grep 'traefik.http.routers.whoami-default-whoami-options.middlewares=' | grep -q 'strip-oauth2-cookie@file' \
    || fail "OAuth2 OPTIONS router should attach strip-oauth2-cookie@file"

grep -q 'traefik.http.routers.oauth2-proxy.middlewares=' "${ROOT}/oauth2-proxy/docker-compose.yaml" \
    && fail "oauth2-proxy public router must not attach cookie stripping"
grep -q 'traefik.http.middlewares.strip-oauth2-cookie.plugin' "${ROOT}/oauth2-proxy/docker-compose.yaml" \
    && fail "oauth2-proxy must not define its own strip-oauth2-cookie middleware"
grep -q 'forward-auth.chain.middlewares=forward-auth-check@docker,strip-oauth2-cookie@file' \
    "${ROOT}/oauth2-proxy/docker-compose.yaml" \
    || fail "forward-auth must chain auth then strip-oauth2-cookie@file"

file_on=$(ytt -f "${ROOT}/traefik/config/config-template/strip-oauth2-cookie.yml" \
    --data-value plugins=true --data-value strip_oauth2_cookie_name=_oauth2_proxy)
printf '%s\n' "${file_on}" | grep -q 'cookieName: _oauth2_proxy' \
    || fail "Traefik file provider should define the strip plugin when plugins are enabled"
printf '%s\n' "${file_on}" | grep -q 'strip-oauth2-cookie-probe:' \
    || fail "file provider should define the cookie-strip probe router"
printf '%s\n' "${file_on}" | grep -q 'Path(`/strip-oauth2-cookie-probe`)' \
    || fail "cookie-strip probe should match /strip-oauth2-cookie-probe"
printf '%s\n' "${file_on}" | grep -q 'ping@internal' \
    || fail "cookie-strip probe should use ping@internal"
grep -q 'dashboard_entrypoint_enabled == "true"' "${ROOT}/traefik/config/traefik.yml" \
    || fail "Traefik API should stay behind the dashboard entrypoint flag"
grep -A3 'dashboard_entrypoint_enabled == "true"' "${ROOT}/traefik/config/traefik.yml" | grep -q '^api:' \
    || fail "Traefik API should be enabled only with the dashboard entrypoint"
file_off=$(ytt -f "${ROOT}/traefik/config/config-template/strip-oauth2-cookie.yml" \
    --data-value plugins=false --data-value strip_oauth2_cookie_name=_oauth2_proxy)
printf '%s\n' "${file_off}" | grep -q 'strip-oauth2-cookie:' \
    || fail "TRAEFIK_PLUGINS=false must still define strip-oauth2-cookie"
printf '%s\n' "${file_off}" | grep -q 'stripoauth2cookie' \
    && fail "TRAEFIK_PLUGINS=false must not load the strip plugin"
printf '%s\n' "${file_off}" | grep -q 'headers:' \
    || fail "TRAEFIK_PLUGINS=false should define a no-op headers middleware"
printf '%s\n' "${file_off}" | grep -q 'X-Drt-Strip-Oauth2-Cookie:' \
    || fail "TRAEFIK_PLUGINS=false no-op must use a headers field Traefik accepts"
printf '%s\n' "${file_off}" | grep -q 'customRequestHeaders: {}' \
    && fail "TRAEFIK_PLUGINS=false must not use an empty customRequestHeaders map"
printf '%s\n' "${file_off}" | grep -q 'strip-oauth2-cookie-probe:' \
    || fail "TRAEFIK_PLUGINS=false should still define the cookie-strip probe router"

custom=$(ytt -f "${ROOT}/traefik/config/config-template/strip-oauth2-cookie.yml" \
    --data-value plugins=true --data-value strip_oauth2_cookie_name=custom_session)
printf '%s\n' "${custom}" | grep -q 'cookieName: custom_session' \
    || fail "Traefik file middleware should honor TRAEFIK_STRIP_OAUTH2_COOKIE_NAME"

python3 "${ROOT}/oauth2-proxy/strip-oauth2-cookie-all-apps_test.py"

http_proxy=$(ytt -f "${ROOT}/traefik/config/config-template/layer-7-http-proxy.yml" \
    --data-value layer_7_http_proxy_enabled=true \
    --data-value 'layer_7_http_proxy_routes=app.example.com:10.13.16.2:8080:http:-:-:admins,foo.example.org:10.13.16.5:8080:http:-:-:-' \
    --data-value custom_entrypoints= \
    --data-value acme_cert_resolver=production)
HTTP_PROXY_RENDER="${http_proxy}" python3 - <<'PY' || fail "Layer 7 HTTP proxy cookie-strip or forward-auth attachment is wrong"
import os
import sys
import yaml

doc = yaml.safe_load(os.environ["HTTP_PROXY_RENDER"]) or {}
routers = ((doc.get("http") or {}).get("routers") or {})
if not routers:
    print("no Layer 7 HTTP proxy routers rendered", file=sys.stderr)
    raise SystemExit(1)

def middlewares(name):
    router = routers.get(name) or {}
    return list(router.get("middlewares") or [])

for name, router in routers.items():
    mws = list((router or {}).get("middlewares") or [])
    if "strip-oauth2-cookie@file" not in mws:
        print(f"{name} is missing strip-oauth2-cookie@file: {mws}", file=sys.stderr)
        raise SystemExit(1)
    has_auth = "forward-auth@docker" in mws
    if name.endswith("-options"):
        if has_auth:
            print(f"{name} must not attach forward-auth@docker: {mws}", file=sys.stderr)
            raise SystemExit(1)
    elif name.endswith("-browser") or name == "app-example-com-http-proxy":
        if not has_auth:
            print(f"{name} should attach forward-auth@docker: {mws}", file=sys.stderr)
            raise SystemExit(1)
    elif has_auth:
        print(f"{name} must not attach forward-auth@docker: {mws}", file=sys.stderr)
        raise SystemExit(1)

for required in (
    "app-example-com-http-proxy",
    "app-example-com-http-proxy-browser",
    "app-example-com-http-proxy-options",
    "foo-example-org-http-proxy",
):
    if required not in routers:
        print(f"missing router {required}", file=sys.stderr)
        raise SystemExit(1)
PY

echo "ok"
