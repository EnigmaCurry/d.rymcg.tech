#!/bin/bash
# Render traefik/config/config-template/layer-7-http-proxy.yml and exercise
# the Layer 7 HTTP proxy wizard helpers in traefik/setup.sh.
#
# Requires ytt on PATH (the same v0.44.3 binary `make override` uses).
# Usage: ./layer-7-http-proxy_test.sh

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
TEMPLATE="config/config-template/layer-7-http-proxy.yml"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

command -v ytt >/dev/null || fail "ytt is not on PATH"
bash -n setup.sh || fail "traefik/setup.sh is not valid bash"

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
    [[ "${haystack}" == *"${needle}"* ]] || fail "${message}"
}

assert_missing() {
    local haystack="$1"
    local needle="$2"
    local message="$3"
    [[ "${haystack}" != *"${needle}"* ]] || fail "${message}"
}

assert_fails() {
    local routes="$1"
    local message="$2"
    if render true "${routes}" >/dev/null 2>&1; then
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
assert_contains "${single}" "forward-auth@docker" "oauth2 route should attach forward-auth@docker"
assert_contains "${single}" "app-example-com-http-proxy-oauth2@file" "oauth2 route should attach the group check"
assert_contains "${single}" "strip-oauth2-cookie@file" "oauth2 route should attach strip-oauth2-cookie@file"
assert_contains "${single}" "app-example-com-http-proxy-browser:" "oauth2 route should emit a browser router"
assert_contains "${single}" "app-example-com-http-proxy-options:" "oauth2 route should emit an options router"
assert_contains "${single}" "/oauth2/start?rd={url}" "oauth2-errors should redirect with the original request URL"
assert_contains "${single}" "X-Auth-Request-Groups" "group check should read X-Auth-Request-Groups"
assert_missing "${single}" "ignorecert@file" "http scheme must not skip backend TLS verification"
assert_missing "${single}" "certResolver:" "routers should inherit TLS from the entrypoint"

python3 - "${single}" <<'PY' || fail "main oauth2 router must omit oauth2-errors and keep cookie stripping"
import sys
text = sys.argv[1]
start = text.find("    app-example-com-http-proxy:\n")
end = text.find("    app-example-com-http-proxy-browser:")
block = text[start:end]
if "oauth2-errors" in block:
    raise SystemExit(1)
needles = [
    "forward-auth@docker",
    "app-example-com-http-proxy-oauth2@file",
    "strip-oauth2-cookie@file",
]
positions = [block.find(n) for n in needles]
if any(p < 0 for p in positions) or positions != sorted(positions):
    raise SystemExit(1)
PY

python3 - "${single}" <<'PY' || fail "browser router should redirect then authenticate"
import sys
text = sys.argv[1]
start = text.find("    app-example-com-http-proxy-browser:")
end = text.find("    app-example-com-http-proxy-options:")
block = text[start:end]
needles = [
    "app-example-com-http-proxy-oauth2-errors@file",
    "forward-auth@docker",
    "app-example-com-http-proxy-oauth2@file",
    "strip-oauth2-cookie@file",
]
positions = [block.find(n) for n in needles]
if any(p < 0 for p in positions) or positions != sorted(positions):
    raise SystemExit(1)
if "Sec-Fetch-Mode" not in block:
    raise SystemExit(1)
PY

python3 - "${single}" <<'PY' || fail "options router should skip forward-auth"
import sys
text = sys.argv[1]
start = text.find("    app-example-com-http-proxy-options:")
end = text.find("  services:")
block = text[start:end]
if "forward-auth@docker" in block or "oauth2@file" in block:
    raise SystemExit(1)
if "strip-oauth2-cookie@file" not in block:
    raise SystemExit(1)
if "Access-Control-Request-Method" not in block:
    raise SystemExit(1)
PY

https_route="$(render true "foo.example.org:10.13.16.5:443:https:-:publicweb:-")"
assert_contains "${https_route}" "url: https://10.13.16.5:443" "https scheme should speak TLS to the backend"
assert_contains "${https_route}" "serversTransport: ignorecert@file" "https scheme should use ignorecert@file"
assert_contains "${https_route}" "- publicweb" "custom entrypoint should be attached"
assert_contains "${https_route}" "strip-oauth2-cookie@file" "unauthenticated route should attach strip-oauth2-cookie@file"
assert_missing "${https_route}" "forward-auth@docker" "unauthenticated route must not attach forward-auth"
assert_missing "${https_route}" "oauth2-errors" "unauthenticated route must not attach oauth2-errors"
assert_missing "${https_route}" "-browser:" "unauthenticated route must not emit a browser router"

multi="$(render true "app.example.com:10.13.16.2:8080:http:-:-:admins,foo.example.org:10.13.16.5:443:https:-:publicweb:-")"
assert_contains "${multi}" "app-example-com-http-proxy:" "multiple routes should keep the first router"
assert_contains "${multi}" "foo-example-org-http-proxy:" "multiple routes should keep the second router"
assert_contains "${multi}" "forward-auth@docker" "mixed routes should protect the oauth2 router"

extra="$(render true "app.example.com:10.13.16.2:8080:http:some-mw@file:websecure:admins")"
python3 - "${extra}" <<'PY' || fail "extra middleware should attach after the oauth2 chain and before cookie stripping"
import sys
text = sys.argv[1]
start = text.find("    app-example-com-http-proxy:\n")
end = text.find("    app-example-com-http-proxy-browser:")
block = text[start:end]
needles = [
    "app-example-com-http-proxy-oauth2@file",
    "some-mw@file",
    "strip-oauth2-cookie@file",
]
positions = [block.find(n) for n in needles]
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

blank_ep="$(render true "app.example.com:10.13.16.2:8080:http:-::admins")"
assert_contains "${blank_ep}" "- websecure" "blank entrypoint should default to websecure"
assert_contains "${blank_ep}" "- admins" "blank entrypoint must not steal the oauth2 group"

dblcolon="$(render true "app.example.com:10.13.16.2:8080:http:-:-:myorg::admins")"
assert_contains "${dblcolon}" "myorg::admins" "oauth2_group may contain ::"

star="$(render true "app.example.com:10.13.16.2:8080:http:-:-:*")"
assert_contains "${star}" "forward-auth@docker" "* should require authentication"
assert_contains "${star}" "oauth2-errors" "* should still redirect browser logins"
assert_missing "${star}" "X-Auth-Request-Groups" "* must not attach a group check"
assert_missing "${star}" "-oauth2@file" "* must not attach the group middleware"

spaced="$(render true " App.example.com:10.13.16.2:8080:http:-:-:admins , foo.example.org:10.13.16.5:8080:http:-:-:- ")"
assert_contains "${spaced}" "Host(\`app.example.com\`)" "domains should be lowercased and trimmed"
assert_contains "${spaced}" "- admins" "oauth2_group should be stripped"
assert_contains "${spaced}" "foo-example-org-http-proxy:" "spaces around commas should be ignored"

collide="$(render true "a.b-c.example.com:10.13.16.2:8080:http:-:-:-,a-b.c.example.com:10.13.16.3:8080:http:-:-:-")"
assert_contains "${collide}" "a-b--c-example-com-http-proxy:" "hyphenated domains need distinct router names"
assert_contains "${collide}" "a--b-c-example-com-http-proxy:" "dotted domains need distinct router names"

assert_fails "app.example.com:fd00::1:8080:http:-:-:admins" "unbracketed IPv6 backends must be rejected"
assert_fails "app.example.com:10.13.16.2:8080:ftp:-:-:-" "scheme other than http or https must be rejected"
assert_fails "app.example.com:10.13.16.2:0:http:-:-:-" "port 0 must be rejected"
assert_fails "app.example.com:10.13.16.2:65536:http:-:-:-" "port 65536 must be rejected"
assert_fails "app.example.com:[fd00::1/64]:8080:http:-:-:-" "IPv6 CIDR suffixes must be rejected"
assert_fails "app.example.com:[foo:bar]:8080:http:-:-:-" "bracketed non-IPv6 addresses must be rejected"
assert_fails "app@example.com:10.13.16.2:8080:http:-:-:-" "domains with @ must be rejected"
assert_fails "app.example.com:10.13.16.2/evil:8080:http:-:-:-" "backend addresses with / must be rejected"
assert_fails "app.example.com:10.13.16.2:8080:http:foo:bar:websecure:admins" "a colon in middleware must be rejected"
assert_fails "App.example.com:10.13.16.2:8080:http:-:-:admins,app.example.com:10.13.16.3:8080:http:-:-:-" "duplicate domains must be rejected"

# Wizard helpers. Source after bash -n so a broken setup.sh fails first.
# shellcheck disable=SC1091
source ./setup.sh

layer_7_http_proxy_split_route "app.example.com:10.13.16.2:8080:http:-:-:myorg:admins:" \
    || fail "split_route should accept a group with a trailing colon"
[[ "${LAYER_7_HTTP_OAUTH2_GROUP}" == "myorg:admins:" ]] \
    || fail "split_route must keep a trailing colon in oauth2_group"
layer_7_http_proxy_split_route "app.example.com:[fd00::1]:8080:https:some-mw@file:publicweb:myorg:admins" \
    || fail "split_route should parse bracketed IPv6"
[[ "${LAYER_7_HTTP_IP}" == "[fd00::1]" ]] || fail "split_route should keep IPv6 brackets"
[[ "${LAYER_7_HTTP_OAUTH2_GROUP}" == "myorg:admins" ]] || fail "split_route should keep colon groups"
if layer_7_http_proxy_split_route "app.example.com:10.13.16.2"; then
    fail "split_route must reject truncated routes"
fi
if layer_7_http_proxy_split_route "app.example.com:[fd00::1:8080:http:-:-:-"; then
    fail "split_route must reject unclosed IPv6 brackets"
fi

layer_7_http_proxy_valid_port 8080 || fail "port 8080 should be valid"
if layer_7_http_proxy_valid_port 070000; then
    fail "leading-zero ports must be rejected"
fi
if layer_7_http_proxy_valid_port 099999; then
    fail "invalid leading-zero ports must be rejected"
fi
if layer_7_http_proxy_valid_port 65536; then
    fail "ports above 65535 must be rejected"
fi
if layer_7_http_proxy_valid_port 0; then
    fail "port 0 must be rejected"
fi

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT
ENV_FILE="${tmp}/.env"
cat > "${ENV_FILE}" <<'EOF'
TRAEFIK_LAYER_7_HTTP_PROXY_ENABLED=true
TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES=app.example.com:10.13.16.2:8080:http:-:-:myorg:admins,foo.example.org:[fd00::1]:8080:http:-:-:My Org Admins
EOF
listed="$(layer_7_http_proxy_list_routes)"
assert_contains "${listed}" "myorg:admins" "route listing should keep colon groups"
assert_contains "${listed}" "My Org Admins" "route listing should keep spaces in a group"
assert_contains "${listed}" "[fd00::1]" "route listing should keep bracketed IPv6"

# Delete the first route the same way manage_ingress_routes rewrites the env.
remaining="foo.example.org:[fd00::1]:8080:http:-:-:My Org Admins"
"${BIN}/reconfigure" "${ENV_FILE}" "TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES=${remaining}"
got="$("${BIN}/dotenv" -f "${ENV_FILE}" get TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES)"
[[ "${got}" == "${remaining}" ]] || fail "deleting a route should keep the remaining colon/IPv6 route"

# Duplicate-domain matching must treat dots as literals and ignore case.
ENV_FILE="${tmp}/.env-dup"
cat > "${ENV_FILE}" <<'EOF'
TRAEFIK_LAYER_7_HTTP_PROXY_ENABLED=true
TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES=axb.example.com:10.13.16.2:8080:http:-:-:-
EOF
ROUTE_DOMAIN_RE=$(regex_escape "a.b.example.com")
if layer_7_http_proxy_get_routes 2>/dev/null | grep -iE "^${ROUTE_DOMAIN_RE}:" >/dev/null 2>&1; then
    fail "a.b.example.com must not match existing axb.example.com"
fi
ROUTE_DOMAIN_RE=$(regex_escape "axb.example.com")
layer_7_http_proxy_get_routes 2>/dev/null | grep -iE "^${ROUTE_DOMAIN_RE}:" >/dev/null 2>&1 \
    || fail "duplicate-domain grep should match the existing host"
ROUTE_DOMAIN_RE=$(regex_escape "AXB.example.com")
layer_7_http_proxy_get_routes 2>/dev/null | grep -iE "^${ROUTE_DOMAIN_RE}:" >/dev/null 2>&1 \
    || fail "duplicate-domain grep should be case-insensitive"

grep -q 'TRAEFIK_LAYER_7_HTTP_PROXY_ENABLED' .env-dist \
    || fail ".env-dist must document TRAEFIK_LAYER_7_HTTP_PROXY_ENABLED"
grep -q 'myorg:admins' .env-dist \
    || fail ".env-dist example group should be myorg:admins"
grep -q 'layer_7_http_proxy_enabled' config/setup.sh \
    || fail "config renderer must pass layer_7_http_proxy_enabled"
grep -q 'TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES' docker-compose.yaml \
    || fail "config container must receive TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES"
grep -q 'Layer 7 HTTP proxy' README.md \
    || fail "README.md must document the Layer 7 HTTP proxy"
grep -q 'any authenticated user' README.md \
    || fail "README.md must document * for any authenticated user"
grep -q 'strip-oauth2-cookie@file' "${TEMPLATE}" \
    || fail "template must attach strip-oauth2-cookie@file"
grep -q 'aliasHeadersStrategy: delete' config/traefik.yml \
    || fail "HTTPS entrypoints must drop aliased auth headers"

echo "ok"
