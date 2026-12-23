#!/bin/bash
# Render traefik/config/config-template/layer-7-http-proxy.yml and check
# routers, backends, oauth2 middleware, and cookie stripping.
#
# Requires ytt on PATH (the same v0.44.3 binary `make override` uses).
# Usage: ./layer-7-http-proxy_test.sh

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
ROOT="$(cd .. && pwd)"
TEMPLATE="config/config-template/layer-7-http-proxy.yml"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

command -v ytt >/dev/null || fail "ytt is not on PATH"

render() {
    local enabled="$1"
    local routes="$2"
    ytt -f "${TEMPLATE}" \
        --data-value "layer_7_http_proxy_enabled=${enabled}" \
        --data-value "layer_7_http_proxy_routes=${routes}" \
        --data-value acme_cert_resolver=production
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    local message="$3"
    printf '%s\n' "${haystack}" | grep -Fq -- "${needle}" || fail "${message}"
}

assert_missing() {
    local haystack="$1"
    local needle="$2"
    local message="$3"
    if printf '%s\n' "${haystack}" | grep -Fq -- "${needle}"; then
        fail "${message}"
    fi
}

disabled="$(render false "")"
[[ -z "${disabled//[$'\n\r\t ']}" ]] || fail "disabled proxy should render no config"

enabled_empty="$(render true "")"
[[ -z "${enabled_empty//[$'\n\r\t ']}" ]] || fail "enabled proxy with no routes should render no config"

single="$(render true "app.example.com:10.13.16.2:8080:http:-:-:admins")"
assert_contains "${single}" "app-example-com-http-proxy:" "single route should create a router"
assert_contains "${single}" "Host(\`app.example.com\`)" "single route should match the public host"
assert_contains "${single}" "url: http://10.13.16.2:8080" "http scheme should speak plain HTTP to the backend"
assert_contains "${single}" "- websecure" "blank/default entrypoint should be websecure"
assert_contains "${single}" "app-example-com-http-proxy-oauth2-errors@file" "oauth2 route should attach errors middleware"
assert_contains "${single}" "forward-auth@docker" "oauth2 route should attach forward-auth@docker"
assert_contains "${single}" "app-example-com-http-proxy-oauth2@file" "oauth2 route should attach the group check"
assert_contains "${single}" "strip-oauth2-cookie@file" "oauth2 route should attach strip-oauth2-cookie@file"
assert_contains "${single}" "/oauth2/start?rd={url}" "oauth2-errors should redirect with the original request URL"
assert_contains "${single}" "X-Auth-Request-Groups" "group check should read X-Auth-Request-Groups"
assert_missing "${single}" "ignorecert@file" "http scheme must not skip backend TLS verification"

python3 - "${single}" <<'PY' || fail "oauth2 middleware order is wrong"
import sys
text = sys.argv[1]
needles = [
    "app-example-com-http-proxy-oauth2-errors@file",
    "forward-auth@docker",
    "app-example-com-http-proxy-oauth2@file",
    "strip-oauth2-cookie@file",
]
positions = [text.find(n) for n in needles]
if any(p < 0 for p in positions) or positions != sorted(positions):
    raise SystemExit(1)
PY

https_route="$(render true "foo.example.org:10.13.16.5:443:https:-:publicweb:-")"
assert_contains "${https_route}" "url: https://10.13.16.5:443" "https scheme should speak TLS to the backend"
assert_contains "${https_route}" "serversTransport: ignorecert@file" "https scheme should use ignorecert@file"
assert_contains "${https_route}" "- publicweb" "custom entrypoint should be attached"
assert_contains "${https_route}" "strip-oauth2-cookie@file" "unauthenticated route should attach strip-oauth2-cookie@file"
assert_missing "${https_route}" "forward-auth@docker" "unauthenticated route must not attach forward-auth"
assert_missing "${https_route}" "oauth2-errors" "unauthenticated route must not attach oauth2-errors"

multi="$(render true "app.example.com:10.13.16.2:8080:http:-:-:admins,foo.example.org:10.13.16.5:443:https:-:publicweb:-")"
assert_contains "${multi}" "app-example-com-http-proxy:" "multiple routes should keep the first router"
assert_contains "${multi}" "foo-example-org-http-proxy:" "multiple routes should keep the second router"
assert_contains "${multi}" "forward-auth@docker" "mixed routes should protect the oauth2 router"
printf '%s\n' "${multi}" | grep -A6 "foo-example-org-http-proxy:" | grep -q "strip-oauth2-cookie@file" \
    || fail "unauthenticated router in a mixed list should still strip the oauth2 cookie"

extra="$(render true "app.example.com:10.13.16.2:8080:http:some-mw@file:websecure:admins")"
python3 - "${extra}" <<'PY' || fail "extra middleware should attach after the oauth2 chain and before cookie stripping"
import sys
text = sys.argv[1]
needles = [
    "app-example-com-http-proxy-oauth2@file",
    "some-mw@file",
    "strip-oauth2-cookie@file",
]
positions = [text.find(n) for n in needles]
if any(p < 0 for p in positions) or positions != sorted(positions):
    raise SystemExit(1)
PY

colon="$(render true "app.example.com:10.13.16.2:8080:http:-:-:myorg:admins")"
assert_contains "${colon}" "myorg:admins" "oauth2_group may contain a colon"
assert_contains "${colon}" "forward-auth@docker" "colon group names should still enable oauth2"

plain_group="$(render true "app.example.com:10.13.16.2:8080:http:-:-:admins")"
assert_contains "${plain_group}" "- admins" "oauth2_group without a colon should render"

ipv6="$(render true "app.example.com:[fd00::1]:8080:http:-:-:admins")"
assert_contains "${ipv6}" "url: http://[fd00::1]:8080" "bracketed IPv6 backends should keep brackets in the URL"

if render true "app.example.com:fd00::1:8080:http:-:-:admins" >/dev/null 2>&1; then
    fail "unbracketed IPv6 backends must be rejected"
fi
if render true "app.example.com:10.13.16.2:8080:ftp:-:-:-" >/dev/null 2>&1; then
    fail "scheme other than http or https must be rejected"
fi
if render true "app.example.com:10.13.16.2:0:http:-:-:-" >/dev/null 2>&1; then
    fail "port 0 must be rejected"
fi

grep -q 'TRAEFIK_LAYER_7_HTTP_PROXY_ENABLED' .env-dist \
    || fail ".env-dist must document TRAEFIK_LAYER_7_HTTP_PROXY_ENABLED"
grep -q 'layer_7_http_proxy_enabled' config/setup.sh \
    || fail "config renderer must pass layer_7_http_proxy_enabled"
grep -q 'TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES' docker-compose.yaml \
    || fail "config container must receive TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES"
grep -q 'Layer 7 HTTP proxy' README.md \
    || fail "README.md must document the Layer 7 HTTP proxy"
grep -q 'strip-oauth2-cookie@file' "${TEMPLATE}" \
    || fail "template must attach strip-oauth2-cookie@file"

echo "ok"
