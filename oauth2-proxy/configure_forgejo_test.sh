#!/bin/bash
## An env that still says forgejo, and has no groups-claim line, must
## configure without Authentik and must gain the Forgejo groups claim.
## Usage: ./configure_forgejo_test.sh

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
ROOT="$(cd .. && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT

envf="${tmp}/old.env"
cat > "${envf}" <<'EOF'
OAUTH2_PROXY_HOST=auth.example.com
OAUTH2_PROXY_HTTPS_PORT=
OAUTH2_PROXY_SELECTED_PROVIDER=forgejo
OAUTH2_PROXY_FORGEJO_DOMAIN=git.example.com
OAUTH2_PROXY_PROVIDER=oidc
OAUTH2_PROXY_OIDC_ISSUER_URL=https://git.example.com
OAUTH2_PROXY_CLIENT_ID=e2e-client
OAUTH2_PROXY_CLIENT_SECRET=e2e-secret
OAUTH2_PROXY_SCOPE=openid email profile
EOF

## The line an upgraded env does not have. Runtime treats it as empty.
if grep -q '^OAUTH2_PROXY_OIDC_GROUPS_CLAIM=' "${envf}"; then
    echo "FAIL: fixture should not define the groups claim" >&2
    exit 1
fi

ENV_FILE="${envf}" ROOT_DIR="${ROOT}" bash ./configure_forgejo.sh apply >"${tmp}/apply.out"

got=$(ROOT_DIR="${ROOT}" "${ROOT}/_scripts/dotenv" -f "${envf}" get OAUTH2_PROXY_OIDC_GROUPS_CLAIM)
[[ "${got}" == "groups" ]] || { echo "FAIL: groups claim is '${got}'" >&2; exit 1; }
scope=$(ROOT_DIR="${ROOT}" "${ROOT}/_scripts/dotenv" -f "${envf}" get OAUTH2_PROXY_SCOPE)
[[ "${scope}" == "openid email profile groups" ]] || { echo "FAIL: scope is '${scope}'" >&2; exit 1; }
issuer=$(ROOT_DIR="${ROOT}" "${ROOT}/_scripts/dotenv" -f "${envf}" get OAUTH2_PROXY_OIDC_ISSUER_URL)
[[ "${issuer}" == "https://git.example.com" ]] || { echo "FAIL: issuer is '${issuer}'" >&2; exit 1; }
logout=$(ROOT_DIR="${ROOT}" "${ROOT}/_scripts/dotenv" -f "${envf}" get OAUTH2_PROXY_BACKEND_LOGOUT_URL || true)
[[ -z "${logout}" ]] || { echo "FAIL: backend logout URL is set" >&2; exit 1; }

url=$(ENV_FILE="${envf}" ROOT_DIR="${ROOT}" bash ./configure_forgejo.sh logout-url)
[[ "${url}" == "https://auth.example.com/oauth2/sign_out" ]] || { echo "FAIL: logout URL '${url}'" >&2; exit 1; }
if grep -q 'end-session' <<< "${url}"; then
    echo "FAIL: forgejo logout URL points at Authentik" >&2
    exit 1
fi
if grep -q 'authentik' "${tmp}/apply.out"; then
    echo "FAIL: forgejo configure mentioned Authentik" >&2
    exit 1
fi

## The Makefile must offer forgejo and must not send that choice to Authentik.
grep -q '"forgejo"' Makefile
grep -q 'configure_forgejo.sh' Makefile
if grep -q 'configure_authentik.sh logout-url; \\' Makefile && \
   ! grep -q 'configure_forgejo.sh logout-url' Makefile; then
    echo "FAIL: logout-url still always calls Authentik" >&2
    exit 1
fi

echo "configure_forgejo_test: ok"
