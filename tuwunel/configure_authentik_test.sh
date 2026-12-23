#!/bin/bash
## configure-authentik must write Tuwunel OIDC settings, keep the client
## secret off stdout, store that secret in single quotes, and stay
## idempotent. Usage: ./configure_authentik_test.sh

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
ROOT="$(cd .. && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

stub="${tmp}/root"
mkdir -p "${stub}/_scripts" "${stub}/authentik" "${stub}/tuwunel/scripts"
ln -s "${ROOT}/_scripts/dotenv" "${stub}/_scripts/dotenv"
ln -s "${ROOT}/_scripts/funcs.sh" "${stub}/_scripts/funcs.sh"
ln -s "${ROOT}/_scripts/reconfigure" "${stub}/_scripts/reconfigure"
ln -s "${ROOT}/tuwunel/scripts/oidc_secret.sh" "${stub}/tuwunel/scripts/oidc_secret.sh"
cp ./scripts/configure_authentik.sh "${stub}/tuwunel/scripts/configure_authentik.sh"
chmod +x "${stub}/tuwunel/scripts/configure_authentik.sh"

cat > "${stub}/_scripts/docker_context" <<'EOF'
#!/bin/bash
printf '%s\n' testctx
EOF
chmod +x "${stub}/_scripts/docker_context"

cat > "${stub}/authentik/bootstrap.sh" <<'EOF'
#!/bin/bash
set -euo pipefail
[[ "${1:-}" == "ensure-oidc-client" ]] || exit 1
[[ -n "${AUTHENTIK_OIDC_CLIENT_SECRET:-}" ]] || exit 1
[[ -n "${AUTHENTIK_OIDC_CLIENT_ID:-}" ]] || exit 1
[[ -n "${AUTHENTIK_OIDC_REDIRECT_URI:-}" ]] || exit 1
# Record non-secret inputs for the test. Never write the secret.
{
    printf 'slug=%s\n' "${AUTHENTIK_OIDC_SLUG}"
    printf 'redirect=%s\n' "${AUTHENTIK_OIDC_REDIRECT_URI}"
    printf 'client_id=%s\n' "${AUTHENTIK_OIDC_CLIENT_ID}"
    printf 'launch=%s\n' "${AUTHENTIK_OIDC_LAUNCH_URL}"
} >> "${AUTHENTIK_STUB_LOG}"
printf 'created OIDC provider and application %s (client id %s)\n' \
    "${AUTHENTIK_OIDC_SLUG}" "${AUTHENTIK_OIDC_CLIENT_ID}"
EOF
chmod +x "${stub}/authentik/bootstrap.sh"

auth_env="${stub}/authentik/.env_testctx_default"
cat > "${auth_env}" <<'EOF'
AUTHENTIK_TRAEFIK_HOST=id.example.com
AUTHENTIK_HTTPS_PORT=
AUTHENTIK_PUBLIC_URL=https://id.example.com
AUTHENTIK_BOOTSTRAP_TOKEN=bootstrap-token-must-not-leak
EOF

root_env="${stub}/.env_testctx"
cat > "${root_env}" <<'EOF'
PUBLIC_HTTPS_PORT=443
EOF

envf="${tmp}/tuwunel.env"
cp "${ROOT}/tuwunel/.env-dist" "${envf}"
"${ROOT}/_scripts/dotenv" -f "${envf}" set "TUWUNEL_TRAEFIK_HOST=matrix.example.com" >/dev/null
"${ROOT}/_scripts/dotenv" -f "${envf}" set "TUWUNEL_WELL_KNOWN_CLIENT=https://matrix.example.com" >/dev/null
"${ROOT}/_scripts/dotenv" -f "${envf}" set "TUWUNEL_OIDC_CLIENT_ID=client+id" >/dev/null

export AUTHENTIK_STUB_LOG="${tmp}/authentik.log"
: > "${AUTHENTIK_STUB_LOG}"

run_apply() {
    local out="$1"
    if ! BIN="${stub}/_scripts" ENV_FILE="${envf}" ROOT_DIR="${stub}" \
        INSTANCE=default DOCKER_CONTEXT=testctx \
        bash "${stub}/tuwunel/scripts/configure_authentik.sh" >"${out}" 2>"${tmp}/apply.err"
    then
        echo "FAIL: configure_authentik.sh failed" >&2
        cat "${out}" "${tmp}/apply.err" >&2
        exit 1
    fi
}

secret_leaked() {
    local secret="$1"
    shift
    grep -q -F -- "${secret}" "$@" && return 0
    grep -q -F -- "bootstrap-token-must-not-leak" "$@" && return 0
    return 1
}

run_apply "${tmp}/apply1.out"
stored="$("${ROOT}/_scripts/dotenv" -f "${envf}" get TUWUNEL_OIDC_CLIENT_SECRET)"
[[ "${stored}" == \'*\' ]] || fail "client secret was not stored in single quotes"
secret="${stored:1:${#stored}-2}"
[[ -n "${secret}" ]] || fail "stored client secret is empty"
if secret_leaked "${secret}" "${tmp}/apply1.out" "${tmp}/apply.err" "${AUTHENTIK_STUB_LOG}"; then
    fail "configure output or stub log contains a secret"
fi

brand="$("${ROOT}/_scripts/dotenv" -f "${envf}" get TUWUNEL_OIDC_BRAND)"
[[ "${brand}" == "Authentik" ]] || fail "brand is '${brand}'"
issuer="$("${ROOT}/_scripts/dotenv" -f "${envf}" get TUWUNEL_OIDC_ISSUER_URL)"
[[ "${issuer}" == "https://id.example.com/application/o/tuwunel/" ]] \
    || fail "issuer is '${issuer}'"
client_id="$("${ROOT}/_scripts/dotenv" -f "${envf}" get TUWUNEL_OIDC_CLIENT_ID)"
[[ "${client_id}" == "client+id" ]] || fail "client id changed to '${client_id}'"

grep -q '^slug=tuwunel$' "${AUTHENTIK_STUB_LOG}" || fail "slug was not tuwunel"
grep -q '^redirect=https://matrix.example.com/_tuwunel/sso/callback/client%2Bid$' "${AUTHENTIK_STUB_LOG}" \
    || fail "redirect URI was not the percent-encoded callback"
grep -q '^launch=https://matrix.example.com$' "${AUTHENTIK_STUB_LOG}" || fail "launch URL missing"

# Second run keeps the same client id and secret.
run_apply "${tmp}/apply2.out"
stored2="$("${ROOT}/_scripts/dotenv" -f "${envf}" get TUWUNEL_OIDC_CLIENT_SECRET)"
[[ "${stored2}" == "${stored}" ]] || fail "second run changed the stored client secret"
client_id2="$("${ROOT}/_scripts/dotenv" -f "${envf}" get TUWUNEL_OIDC_CLIENT_ID)"
[[ "${client_id2}" == "${client_id}" ]] || fail "second run changed the client id"
if secret_leaked "${secret}" "${tmp}/apply2.out" "${tmp}/apply.err"; then
    fail "second configure output contains a secret"
fi
[[ "$(grep -c '^slug=tuwunel$' "${AUTHENTIK_STUB_LOG}")" == "2" ]] \
    || fail "Authentik helper was not called twice"

# Non-default instance uses a distinct slug. DRT_ENV_DIR relocates Authentik.
drt="${tmp}/drt"
mkdir -p "${drt}/authentik"
cp "${auth_env}" "${drt}/authentik/.env_testctx_default"
cp "${root_env}" "${drt}/.env_testctx"
"${ROOT}/_scripts/dotenv" -f "${envf}" set "TUWUNEL_OIDC_CLIENT_ID=" >/dev/null
"${ROOT}/_scripts/dotenv" -f "${envf}" set "TUWUNEL_OIDC_CLIENT_SECRET=" >/dev/null
: > "${AUTHENTIK_STUB_LOG}"
if ! BIN="${stub}/_scripts" ENV_FILE="${envf}" ROOT_DIR="${stub}" \
    INSTANCE=chat DOCKER_CONTEXT=testctx DRT_ENV_DIR="${drt}" \
    bash "${stub}/tuwunel/scripts/configure_authentik.sh" >"${tmp}/apply3.out" 2>"${tmp}/apply3.err"
then
    echo "FAIL: DRT_ENV_DIR configure_authentik.sh failed" >&2
    cat "${tmp}/apply3.out" "${tmp}/apply3.err" >&2
    exit 1
fi
grep -q '^slug=tuwunel-chat$' "${AUTHENTIK_STUB_LOG}" || fail "instance slug was not tuwunel-chat"
issuer="$("${ROOT}/_scripts/dotenv" -f "${envf}" get TUWUNEL_OIDC_ISSUER_URL)"
[[ "${issuer}" == "https://id.example.com/application/o/tuwunel-chat/" ]] \
    || fail "instance issuer is '${issuer}'"
stored3="$("${ROOT}/_scripts/dotenv" -f "${envf}" get TUWUNEL_OIDC_CLIENT_SECRET)"
secret3="${stored3:1:${#stored3}-2}"
if secret_leaked "${secret3}" "${tmp}/apply3.out" "${tmp}/apply3.err" "${AUTHENTIK_STUB_LOG}"; then
    fail "instance configure output contains a secret"
fi

# derive_config writes the same callback the Authentik helper registered.
BIN="${ROOT}/_scripts" ENV_FILE="${envf}" ROOT_ENV_FILE="${root_env}" INSTANCE=chat \
    bash "${ROOT}/tuwunel/scripts/derive_config.sh"
# OIDC is still off, so the derived callback stays blank until enable.
# Compute the expected callback the same way configure-authentik does.
client_id="$("${ROOT}/_scripts/dotenv" -f "${envf}" get TUWUNEL_OIDC_CLIENT_ID)"
"${ROOT}/_scripts/dotenv" -f "${envf}" set "TUWUNEL_OIDC_ENABLE=true" >/dev/null
BIN="${ROOT}/_scripts" ENV_FILE="${envf}" ROOT_ENV_FILE="${root_env}" INSTANCE=chat \
    bash "${ROOT}/tuwunel/scripts/derive_config.sh"
callback="$("${ROOT}/_scripts/dotenv" -f "${envf}" get TUWUNEL_OIDC_CALLBACK_URL)"
python3 -c 'import sys,urllib.parse; cid=sys.argv[1]; print("https://matrix.example.com/_tuwunel/sso/callback/"+urllib.parse.quote(cid, safe=".~_-"))' "${client_id}" \
    | grep -qx "${callback}" || fail "derived callback '${callback}' does not match the client id"

echo "configure_authentik_test: ok"
