#!/bin/bash
# Exercise the Traefik plugin guard with a stub docker CLI.
# Usage: ./check-traefik-stripoauth2cookie_test.sh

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
    PATH="${stub}:${PATH}" bash ./check-traefik-stripoauth2cookie.sh
}

# docker missing: skip. Keep bash/head/grep on PATH, but leave docker out.
nopath="${tmp}/nopath"
mkdir -p "${nopath}"
for cmd in bash head grep printf; do
    ln -sf "$(command -v "${cmd}")" "${nopath}/${cmd}"
done
PATH="${nopath}" bash ./check-traefik-stripoauth2cookie.sh | grep -q 'docker is not on PATH' \
    || fail "missing docker should skip"

write_docker '
if [[ "$1" == "info" ]]; then
    exit 1
fi
echo "unexpected docker $*" >&2
exit 1
'
run_check | grep -q 'docker daemon is not reachable' \
    || fail "unreachable daemon should skip"

write_docker '
if [[ "$1" == "info" ]]; then
    exit 0
fi
if [[ "$1" == "ps" ]]; then
    exit 0
fi
echo "unexpected docker $*" >&2
exit 1
'
run_check | grep -q 'no Traefik container' \
    || fail "absent Traefik container should skip"

write_docker '
if [[ "$1" == "info" ]]; then
    exit 0
fi
if [[ "$1" == "ps" ]]; then
    echo traefikcid
    exit 0
fi
if [[ "$1" == "inspect" ]]; then
    echo false
    exit 0
fi
echo "unexpected docker $*" >&2
exit 1
'
if run_check >${tmp}/check-out 2>${tmp}/check-err; then
    fail "stopped Traefik container should fail"
fi
grep -q 'present but not running' ${tmp}/check-err \
    || fail "stopped Traefik should name the running-state failure"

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
if [[ "$1" == "exec" && "$3" == "test" ]]; then
    exit 1
fi
echo "unexpected docker $*" >&2
exit 1
'
if run_check >${tmp}/check-out 2>${tmp}/check-err; then
    fail "Traefik without the plugin files should fail"
fi
grep -q 'does not contain' ${tmp}/check-err \
    || fail "missing plugin files should fail clearly"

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
if [[ "$1" == "exec" && "$3" == "test" ]]; then
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "cat" ]]; then
    echo "experimental:"
    echo "  localPlugins:"
    echo "    headauth:"
    echo "      modulename: github.com/enigmacurry/traefik-header-authorization"
    exit 0
fi
echo "unexpected docker $*" >&2
exit 1
'
if run_check >${tmp}/check-out 2>${tmp}/check-err; then
    fail "Traefik config without stripoauth2cookie should fail"
fi
grep -q 'does not enable stripoauth2cookie' ${tmp}/check-err \
    || fail "plugins disabled should fail clearly"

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
if [[ "$1" == "exec" && "$3" == "test" ]]; then
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "cat" && "$4" == "/data/config/traefik.yml" ]]; then
    echo "experimental:"
    echo "  localPlugins:"
    echo "    stripoauth2cookie:"
    echo "      modulename: github.com/enigmacurry/traefik-plugin-strip-oauth2-cookie"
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
if [[ "$1" == "context" && "$2" == "show" ]]; then
    echo testctx
    exit 0
fi
echo "unexpected docker $*" >&2
exit 1
'
run_check | grep -q 'plugin is enabled' \
    || fail "enabled plugin should pass"

mkdir -p "${tmp}/env/oauth2-proxy" "${tmp}/env/traefik"
printf 'OAUTH2_PROXY_COOKIE_NAME=custom_session\n' > "${tmp}/env/oauth2-proxy/.env_testctx_default"
printf 'TRAEFIK_STRIP_OAUTH2_COOKIE_NAME=_oauth2_proxy\n' > "${tmp}/env/traefik/.env_testctx_default"
if DRT_ENV_DIR="${tmp}/env" run_check >"${tmp}/check-out" 2>"${tmp}/check-err"; then
    fail "oauth2-proxy cookie name that differs from live Traefik cookieName should fail"
fi
grep -q 'does not match the running Traefik cookieName' "${tmp}/check-err" \
    || fail "cookie mismatch should name the running Traefik cookieName"

printf 'OAUTH2_PROXY_COOKIE_NAME=_oauth2_proxy\n' > "${tmp}/env/oauth2-proxy/.env_testctx_default"
printf 'TRAEFIK_STRIP_OAUTH2_COOKIE_NAME=stale_name\n' > "${tmp}/env/traefik/.env_testctx_default"
if DRT_ENV_DIR="${tmp}/env" run_check >"${tmp}/check-out" 2>"${tmp}/check-err"; then
    fail "Traefik env cookie name that differs from the running config should fail"
fi
grep -q 'Reinstall Traefik' "${tmp}/check-err" \
    || fail "stale Traefik cookie name should tell the operator to reinstall Traefik"

printf 'TRAEFIK_STRIP_OAUTH2_COOKIE_NAME=_oauth2_proxy\n' > "${tmp}/env/traefik/.env_testctx_default"
DRT_ENV_DIR="${tmp}/env" run_check | grep -q 'plugin is enabled' \
    || fail "matching live cookieName should pass"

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
if [[ "$1" == "exec" && "$3" == "test" ]]; then
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "cat" && "$4" == "/data/config/traefik.yml" ]]; then
    echo "experimental:"
    echo "  localPlugins:"
    echo "    stripoauth2cookie:"
    echo "      modulename: github.com/enigmacurry/traefik-plugin-strip-oauth2-cookie"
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
if run_check >${tmp}/check-out 2>${tmp}/check-err; then
    fail "disabled file provider should fail even when the dynamic file exists"
fi
grep -q 'TRAEFIK_FILE_PROVIDER=true' ${tmp}/check-err \
    || fail "disabled file provider should tell the operator to enable it"

echo "ok"
