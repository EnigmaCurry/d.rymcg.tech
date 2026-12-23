#!/bin/bash
## Applying the Authentik provider must store that client secret in the
## oauth2-proxy env. A second run must leave the secret in place.
## dotenv set deletes a key when the value is a separate argument.
## Usage: ./configure_authentik_test.sh

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
ROOT="$(cd .. && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

## configure_authentik.sh calls ${ROOT_DIR}/_scripts/docker_context and then
## authentik/bootstrap.sh ensure-invalidation-flow. Point ROOT_DIR at a temp
## tree so neither one touches a real Docker host.
stub="${tmp}/root"
mkdir -p "${stub}/_scripts" "${stub}/authentik"
ln -s "${ROOT}/_scripts/dotenv" "${stub}/_scripts/dotenv"
ln -s "${ROOT}/_scripts/funcs.sh" "${stub}/_scripts/funcs.sh"
ln -s "${ROOT}/_scripts/reconfigure" "${stub}/_scripts/reconfigure"
cat > "${stub}/_scripts/docker_context" <<'EOF'
#!/bin/bash
printf '%s\n' testctx
EOF
chmod +x "${stub}/_scripts/docker_context"
cat > "${stub}/authentik/bootstrap.sh" <<'EOF'
#!/bin/bash
[[ "${1:-}" == "ensure-invalidation-flow" ]]
EOF
chmod +x "${stub}/authentik/bootstrap.sh"

secret=$(python3 -c 'import secrets,string; a=string.ascii_letters+string.digits; print("".join(secrets.choice(a) for _ in range(60)))')
[[ "${#secret}" -eq 60 ]] || fail "could not build the Authentik client secret fixture"

auth_env="${stub}/authentik/.env_testctx_default"
cat > "${auth_env}" <<'EOF'
AUTHENTIK_TRAEFIK_HOST=id.example.com
AUTHENTIK_HTTPS_PORT=
AUTHENTIK_OAUTH2_PROXY_CLIENT_ID=oauth2-proxy
AUTHENTIK_OAUTH2_PROXY_CLIENT_SECRET=
EOF
"${ROOT}/_scripts/dotenv" -f "${auth_env}" set "AUTHENTIK_OAUTH2_PROXY_CLIENT_SECRET=${secret}" >/dev/null
stored=$("${ROOT}/_scripts/dotenv" -f "${auth_env}" get AUTHENTIK_OAUTH2_PROXY_CLIENT_SECRET)
[[ "${stored}" == "${secret}" ]] || fail "Authentik fixture did not keep the client secret"

envf="${tmp}/oauth.env"
cat > "${envf}" <<'EOF'
OAUTH2_PROXY_HOST=auth.example.com
OAUTH2_PROXY_HTTPS_PORT=
OAUTH2_PROXY_PROVIDER=oidc
OAUTH2_PROXY_OIDC_ISSUER_URL=https://id.example.com/application/o/old/
OAUTH2_PROXY_CLIENT_ID=old-client
OAUTH2_PROXY_CLIENT_SECRET=old-secret
OAUTH2_PROXY_SCOPE=openid
OAUTH2_PROXY_OIDC_GROUPS_CLAIM=
OAUTH2_PROXY_BACKEND_LOGOUT_URL=https://old.example/logout
EOF

assert_secret() {
    local got count
    count=$(grep -c '^OAUTH2_PROXY_CLIENT_SECRET=' "${envf}" || true)
    [[ "${count}" == "1" ]] || fail "expected one OAUTH2_PROXY_CLIENT_SECRET line, found ${count}"
    if ! got=$("${ROOT}/_scripts/dotenv" -f "${envf}" get OAUTH2_PROXY_CLIENT_SECRET); then
        fail "OAUTH2_PROXY_CLIENT_SECRET is missing from the oauth2-proxy env"
    fi
    [[ "${got}" == "${secret}" ]] || fail "OAUTH2_PROXY_CLIENT_SECRET does not match the Authentik client secret"
}

run_apply() {
    local out="$1"
    if ! ENV_FILE="${envf}" ROOT_DIR="${stub}" bash ./configure_authentik.sh apply >"${out}" 2>"${tmp}/apply.err"; then
        if grep -q -F -- "${secret}" "${out}" "${tmp}/apply.err"; then
            fail "configure_authentik.sh apply failed and its output contains the client secret"
        fi
        echo "FAIL: configure_authentik.sh apply failed" >&2
        cat "${tmp}/apply.err" >&2
        exit 1
    fi
    if grep -q -F -- "${secret}" "${out}" "${tmp}/apply.err"; then
        fail "configure output contains the client secret"
    fi
}

run_apply "${tmp}/apply1.out"
grep -q 'default-invalidation-flow' "${tmp}/apply1.out" \
    || fail "invalidation flow was not applied"
assert_secret

run_apply "${tmp}/apply2.out"
assert_secret

issuer=$("${ROOT}/_scripts/dotenv" -f "${envf}" get OAUTH2_PROXY_OIDC_ISSUER_URL)
[[ "${issuer}" == "https://id.example.com/application/o/oauth2-proxy/" ]] \
    || fail "issuer is '${issuer}'"
client_id=$("${ROOT}/_scripts/dotenv" -f "${envf}" get OAUTH2_PROXY_CLIENT_ID)
[[ "${client_id}" == "oauth2-proxy" ]] || fail "client id is '${client_id}'"

echo "configure_authentik_test: ok"
