#!/bin/bash
# Render forward-auth header config and check client Authorization is preserved
# unless oauth2-proxy is configured to set that header.
#
# Requires ytt on PATH (the same v0.44.3 binary `make override` uses).
# Usage: ./forward-auth-headers_test.sh

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
BIN="$(cd ../_scripts && pwd)"

IDENTITY="X-Auth-Request-User,X-Auth-Request-Email,X-Auth-Request-Preferred-Username,X-Auth-Request-Groups,X-Forwarded-User,X-Forwarded-Email,X-Forwarded-Preferred-Username,X-Forwarded-Groups,Remote-User,Remote-Email,Remote-Groups"
WITH_AUTH="${IDENTITY},Authorization"
OVERRIDE="docker-compose.override_testctx.yaml"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

assert_eq() {
    local actual="$1"
    local expected="$2"
    local message="$3"
    if [[ "${actual}" != "${expected}" ]]; then
        echo "FAIL: ${message}" >&2
        echo "  expected: ${expected}" >&2
        echo "  actual:   ${actual}" >&2
        exit 1
    fi
}

cleanup() {
    rm -f "${OVERRIDE}"
}
trap cleanup EXIT

if ! command -v ytt >/dev/null 2>&1; then
    fail "ytt is not on PATH"
fi

headers_for() {
    bash ./forward-auth-headers.sh "$1"
}

assert_eq "$(bash ./forward-auth-headers.sh)" "${IDENTITY}" "no env file preserves client Authorization"
assert_eq "$(headers_for /no/such/oauth2-env)" "${IDENTITY}" "missing env file preserves client Authorization"

compose_label=$(grep -o 'forward-auth-check.forwardAuth.authResponseHeaders=[^"]*' docker-compose.yaml)
assert_eq "${compose_label#forward-auth-check.forwardAuth.authResponseHeaders=}" "${IDENTITY}" "docker-compose.yaml default matches forward-auth-headers.sh"
grep -q 'traefik.http.middlewares.forward-auth.chain.middlewares=forward-auth-check@docker,strip-oauth2-cookie@docker' docker-compose.yaml \
    || fail "forward-auth must chain the auth check and cookie strip"

grep -q 'forward-auth-headers.sh' Makefile || fail "override-hook must call forward-auth-headers.sh"
grep -F 'OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=${OAUTH2_PROXY_SET_AUTHORIZATION_HEADER:-false}' docker-compose.yaml >/dev/null \
    || fail "SET_AUTHORIZATION_HEADER must default false in the container env"
grep -F 'OAUTH2_PROXY_SET_BASIC_AUTH=${OAUTH2_PROXY_SET_BASIC_AUTH:-false}' docker-compose.yaml >/dev/null \
    || fail "SET_BASIC_AUTH must default false in the container env"
grep -F 'OAUTH2_PROXY_SET_XAUTHREQUEST=true' docker-compose.yaml >/dev/null \
    || fail "X-Auth-Request headers must stay enabled"

tmp=$(mktemp)
trap 'cleanup; rm -f "${tmp}"' EXIT

check_env() {
    local body="$1"
    local expected="$2"
    local message="$3"
    printf '%s\n' "${body}" > "${tmp}"
    assert_eq "$(headers_for "${tmp}")" "${expected}" "${message}"
}

check_env "OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=true" "${WITH_AUTH}" "set-authorization-header includes Authorization"
check_env "OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=TRUE" "${WITH_AUTH}" "TRUE matches oauth2-proxy ParseBool"
check_env "OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=True" "${WITH_AUTH}" "True matches oauth2-proxy ParseBool"
check_env "OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=1" "${WITH_AUTH}" "1 matches oauth2-proxy ParseBool"
check_env "OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=t" "${WITH_AUTH}" "t matches oauth2-proxy ParseBool"
check_env "OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=true   " "${WITH_AUTH}" "trailing space is trimmed"
check_env "OAUTH2_PROXY_SET_BASIC_AUTH=true" "${WITH_AUTH}" "set-basic-auth includes Authorization"
check_env "OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=true
OAUTH2_PROXY_SET_BASIC_AUTH=true" "${WITH_AUTH}" "both flags add Authorization once"
check_env "OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=false" "${IDENTITY}" "explicit false preserves client Authorization"
check_env "OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=FALSE" "${IDENTITY}" "FALSE preserves client Authorization"
check_env "OAUTH2_PROXY_SET_BASIC_AUTH=0" "${IDENTITY}" "0 preserves client Authorization"
check_env "OAUTH2_PROXY_SET_BASIC_AUTH=f" "${IDENTITY}" "f preserves client Authorization"
check_env "OAUTH2_PROXY_EMAIL_DOMAINS=*" "${IDENTITY}" "unrelated env preserves client Authorization"
check_env "OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=false
OAUTH2_PROXY_SET_BASIC_AUTH=true" "${WITH_AUTH}" "basic auth alone includes Authorization"

# Full override render, including docker_compose_override's := argument parsing.
fake_bin=$(mktemp -d)
cat > "${fake_bin}/docker" << 'EOF'
#!/bin/bash
if [[ "$1" == "context" ]]; then
    printf '%s\n' "true testctx"
    exit 0
fi
echo "unexpected docker invocation: $*" >&2
exit 1
EOF
chmod +x "${fake_bin}/docker"

render_override() {
    local envfile="$1"
    local headers
    headers=$(headers_for "${envfile}")
    rm -f "${OVERRIDE}"
    env -u INSTANCE -u instance -u DRT_ENV_DIR \
        PATH="${fake_bin}:${PATH}" \
        "${BIN}/docker_compose_override" "${envfile}" "auth_response_headers=:${headers}" >&2
    local label
    label=$(grep -o 'forwardAuth.authResponseHeaders=[^"]*' "${OVERRIDE}")
    printf '%s' "${label#forwardAuth.authResponseHeaders=}"
}

printf '%s\n' "OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=false" > "${tmp}"
assert_eq "$(render_override "${tmp}")" "${IDENTITY}" "rendered override preserves client Authorization"

printf '%s\n' "OAUTH2_PROXY_SET_AUTHORIZATION_HEADER=true" > "${tmp}"
assert_eq "$(render_override "${tmp}")" "${WITH_AUTH}" "rendered override replaces Authorization when opted in"

# Identity names stay present, in order, ahead of the optional Authorization.
rendered=$(render_override "${tmp}")
[[ "${rendered}" == "${IDENTITY},Authorization" ]] || fail "opt-in list must keep identity headers then Authorization"

echo "ok"
