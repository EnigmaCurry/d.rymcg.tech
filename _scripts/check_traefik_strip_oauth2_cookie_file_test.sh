#!/bin/bash
# Exercise the app install guard for strip-oauth2-cookie@file.
# Usage: ./check_traefik_strip_oauth2_cookie_file_test.sh

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT

stub="${tmp}/bin"
mkdir -p "${stub}"

write_docker() {
    cat > "${stub}/docker" <<EOF
#!/bin/bash
set -euo pipefail
${1}
EOF
    chmod +x "${stub}/docker"
}

run_check() {
    PATH="${stub}:${PATH}" bash ./check_traefik_strip_oauth2_cookie_file.sh
}

write_docker '
if [[ "$1" == "info" ]]; then
    exit 0
fi
if [[ "$1" == "ps" ]]; then
    echo traefikcid
    exit 0
fi
if [[ "$1" == "inspect" ]]; then
    echo true
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "cat" && "$4" == "/data/config/traefik.yml" ]]; then
    echo "providers:"
    echo "  docker:"
    echo "    exposedByDefault: false"
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "cat" && "$4" == "/data/config/dynamic/strip-oauth2-cookie.yml" ]]; then
    echo "http:"
    echo "  middlewares:"
    echo "    strip-oauth2-cookie:"
    echo "      headers:"
    echo "        customRequestHeaders: {}"
    exit 0
fi
echo "unexpected docker $*" >&2
exit 1
'
if run_check >${tmp}/out 2>${tmp}/err; then
    fail "file provider disabled should fail even when strip-oauth2-cookie.yml exists"
fi
grep -q 'TRAEFIK_FILE_PROVIDER=true' ${tmp}/err \
    || fail "disabled file provider should tell the operator to enable TRAEFIK_FILE_PROVIDER"

write_docker '
if [[ "$1" == "info" ]]; then
    exit 0
fi
if [[ "$1" == "ps" ]]; then
    echo traefikcid
    exit 0
fi
if [[ "$1" == "inspect" ]]; then
    echo true
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "cat" && "$4" == "/data/config/traefik.yml" ]]; then
    echo "providers:"
    echo "  file:"
    echo "    directory: /data/config/dynamic"
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "cat" && "$4" == "/data/config/dynamic/strip-oauth2-cookie.yml" ]]; then
    echo "http:"
    echo "  middlewares:"
    echo "    strip-oauth2-cookie:"
    echo "      plugin:"
    echo "        stripoauth2cookie:"
    echo "          cookieName: _oauth2_proxy"
    exit 0
fi
echo "unexpected docker $*" >&2
exit 1
'
run_check | grep -q 'middleware is present' \
    || fail "loaded file provider and middleware should pass"

echo "ok"
