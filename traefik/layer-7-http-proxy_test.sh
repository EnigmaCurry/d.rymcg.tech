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
        --data-value "custom_entrypoints=${CUSTOM_ENTRYPOINTS:-publicweb:0.0.0.0:8443:tcp::true}" \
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
assert_fails "app.example.com:10.13.16.2:8080:http:some mw@file:websecure:-" "middleware with spaces must be rejected"
assert_fails "app.example.com:10.13.16.2:8080:http:@:websecure:-" "bare @ middleware must be rejected"
assert_fails "app.example.com:10.13.16.2:8080:http:@file:websecure:-" "middleware without a name must be rejected"
assert_fails "app.example.com:10.13.16.2:8080:http:some-mw@:websecure:-" "middleware without a provider must be rejected"
assert_fails "app.example.com:10.13.16.2:8080:http:some-mw:websecure:-" "middleware without @ must be rejected"
assert_fails "app.example.com:10.13.16.2:8080:http:-:publicweb-:-" "entrypoint with a trailing dash must be rejected"
assert_fails "app.example.com:10.13.16.2:8080:http:-:_custom:-" "entrypoint starting with underscore must be rejected"
assert_fails "app.example.com:10.13.16.2:8080:http:-:web.secure:-" "entrypoint with a dot must be rejected"
assert_fails "app.example.com:10.13.16.2:8080:http:forward-auth@docker:websecure:admins" "forward-auth@docker extra middleware must be rejected on oauth2 routes"
assert_fails "app.example.com:[:]:8080:http:-:-:-" "[:] must be rejected"
assert_fails "app.example.com:[..:..]:8080:http:-:-:-" "[..:..] must be rejected"
assert_fails "app.example.com:[fd00::1::2]:8080:http:-:-:-" "IPv6 with two :: must be rejected"
assert_fails "app.example.com:[1:2:3:4:5:6:7:8:9]:8080:http:-:-:-" "IPv6 with more than 8 groups must be rejected"
assert_fails "a..example.com:10.13.16.2:8080:http:-:-:-" "empty DNS labels must be rejected"
assert_fails "a.-b.example.com:10.13.16.2:8080:http:-:-:-" "labels starting with a dash must be rejected"
assert_fails "app.example.com:12345:8080:http:-:-:-" "all-digit backends must be rejected"
if CUSTOM_ENTRYPOINTS='publicweb:0.0.0.0:8443:tcp::false' render true "foo.example.org:10.13.16.5:8080:http:-:publicweb:-" >/dev/null 2>&1; then
    fail "non-HTTPS custom entrypoints must be rejected"
fi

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

# Drive the wizard helpers with stubbed prompts.
ROOT_DOMAIN=example.com
ASK_QUEUE=()
ask_no_blank() {
    local __var=$2
    [[ "${#ASK_QUEUE[@]}" -gt 0 ]] || fail "ask_no_blank ran out of stubbed answers"
    printf -v "${__var}" '%s' "${ASK_QUEUE[0]}"
    ASK_QUEUE=("${ASK_QUEUE[@]:1}")
}
ask() { ask_no_blank "$@"; }
confirm() { return "${CONFIRM_RC:-1}"; }
validate_ip_address() {
    [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ || "$1" == *:* ]]
}
wizard() {
    if [[ "${1:-}" == "select" ]]; then
        printf '%s\n' "${DELETE_ROUTES[@]}"
    fi
}

# Mixed-case upsert must replace the existing host and lowercase the stored domain.
ENV_FILE="${tmp}/.env-upsert"
cat > "${ENV_FILE}" <<'EOF'
TRAEFIK_LAYER_7_HTTP_PROXY_ENABLED=true
TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES=App.example.com:10.13.16.2:8080:http:-:-:admins, foo.example.org:10.13.16.5:8080:http:-:-:-
TRAEFIK_CUSTOM_ENTRYPOINTS=publicweb:0.0.0.0:8443:tcp::true
EOF
reconfigure_layer_7_http_proxy_routes "${ENV_FILE}" \
    "APP.example.com" "10.13.16.9" "9090" "http" "-" "-" "admins"
got="$("${BIN}/dotenv" -f "${ENV_FILE}" get TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES)"
[[ "${got}" == "app.example.com:10.13.16.9:9090:http:-:-:admins,foo.example.org:10.13.16.5:8080:http:-:-:-" ]] \
    || fail "mixed-case upsert should replace the existing host and trim spaces: ${got}"

# Spaces after commas must not hide a duplicate from the add wizard.
ENV_FILE="${tmp}/.env-space"
cat > "${ENV_FILE}" <<'EOF'
TRAEFIK_LAYER_7_HTTP_PROXY_ENABLED=true
TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES=app.example.com:10.13.16.2:8080:http:-:-:admins, foo.example.org:10.13.16.5:8080:http:-:-:-
TRAEFIK_CUSTOM_ENTRYPOINTS=
EOF
ASK_QUEUE=(foo.example.org new.example.com 10.13.16.9 9090 "" "" "")
CONFIRM_RC=1
layer_7_http_proxy_add_ingress_route >/dev/null
got="$("${BIN}/dotenv" -f "${ENV_FILE}" get TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES)"
[[ "${got}" != *foo.example.org:10.13.16.9:9090* ]] \
    || fail "add wizard must treat a space-prefixed host as a duplicate: ${got}"
[[ "${got}" == *"new.example.com:10.13.16.9:9090:http:-:-:-"* ]] \
    || fail "add wizard should accept a new host after rejecting the duplicate: ${got}"

# Escaped duplicate check: a.b.example.com must not collide with axb.example.com.
ENV_FILE="${tmp}/.env-dup"
cat > "${ENV_FILE}" <<'EOF'
TRAEFIK_LAYER_7_HTTP_PROXY_ENABLED=true
TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES=axb.example.com:10.13.16.2:8080:http:-:-:-
TRAEFIK_CUSTOM_ENTRYPOINTS=
EOF
ASK_QUEUE=(a.b.example.com 10.13.16.3 8081 "" "" "")
CONFIRM_RC=1
layer_7_http_proxy_add_ingress_route >/dev/null
got="$("${BIN}/dotenv" -f "${ENV_FILE}" get TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES)"
[[ "${got}" == *"a.b.example.com:10.13.16.3:8081:http:-:-:-"* ]] \
    || fail "escaped duplicate check should allow a.b.example.com beside axb.example.com: ${got}"

# Case-insensitive duplicate: AXB.example.com must be rejected, then a new host accepted.
ASK_QUEUE=(AXB.example.com other.example.com 10.13.16.4 8082 "" "" "")
layer_7_http_proxy_add_ingress_route >/dev/null
got="$("${BIN}/dotenv" -f "${ENV_FILE}" get TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES)"
[[ "${got}" == *"other.example.com:10.13.16.4:8082:http:-:-:-"* ]] \
    || fail "duplicate check should ignore case and then accept a new host: ${got}"
[[ "${got}" != *"axb.example.com:10.13.16.4"* ]] \
    || fail "case-insensitive duplicate check should not rewrite axb.example.com: ${got}"

# Delete the middle route, then the last remaining route, through manage_ingress_routes.
ENV_FILE="${tmp}/.env-del"
cat > "${ENV_FILE}" <<'EOF'
TRAEFIK_LAYER_7_HTTP_PROXY_ENABLED=true
TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES=one.example.com:10.13.16.2:8080:http:-:-:-,two.example.com:10.13.16.3:8080:http:-:-:-,three.example.com:10.13.16.4:8080:http:-:-:-
TRAEFIK_CUSTOM_ENTRYPOINTS=
EOF
CONFIRM_RC=0
DELETE_ROUTES=("two.example.com:10.13.16.3:8080:http:-:-:-")
layer_7_http_proxy_manage_ingress_routes >/dev/null
got="$("${BIN}/dotenv" -f "${ENV_FILE}" get TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES)"
[[ "${got}" == "one.example.com:10.13.16.2:8080:http:-:-:-,three.example.com:10.13.16.4:8080:http:-:-:-" ]] \
    || fail "deleting the middle route should keep the others: ${got}"
DELETE_ROUTES=("three.example.com:10.13.16.4:8080:http:-:-:-")
layer_7_http_proxy_manage_ingress_routes >/dev/null
got="$("${BIN}/dotenv" -f "${ENV_FILE}" get TRAEFIK_LAYER_7_HTTP_PROXY_ROUTES)"
[[ "${got}" == "one.example.com:10.13.16.2:8080:http:-:-:-" ]] \
    || fail "deleting the last route should keep the first: ${got}"

layer_7_http_proxy_valid_middleware "some-mw@file" || fail "some-mw@file should be a valid middleware"
if layer_7_http_proxy_valid_middleware "some-mw"; then
    fail "middleware without @ must be rejected by the wizard"
fi
layer_7_http_proxy_valid_entrypoint "publicweb" || fail "publicweb should be a valid entrypoint"
if layer_7_http_proxy_valid_entrypoint "publicweb-"; then
    fail "entrypoint with a trailing dash must be rejected by the wizard"
fi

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
