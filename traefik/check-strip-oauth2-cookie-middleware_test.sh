#!/bin/bash
# Exercise the post-install middleware probe with a stub docker CLI.
# Usage: ./check-strip-oauth2-cookie-middleware_test.sh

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
    PATH="${stub}:${PATH}" TRAEFIK_STRIP_CHECK_ATTEMPTS=2 TRAEFIK_STRIP_CHECK_SLEEP=0 \
        bash ./check-strip-oauth2-cookie-middleware.sh
}

# Default install: dashboard off, no api: block, probe on 127.0.0.1:8080.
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
if [[ "$1" == "exec" && "$3" == "cat" ]]; then
    echo "ping: {}"
    echo "entryPoints:"
    echo "  traefik:"
    echo "    address: \"127.0.0.1:8080\""
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "curl" && "$4" == "--version" ]]; then
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "curl" ]]; then
    url="${*: -1}"
    if [[ "${url}" != "http://127.0.0.1:8080/strip-oauth2-cookie-probe" ]]; then
        echo "unexpected probe url ${url}" >&2
        exit 1
    fi
    printf "200"
    exit 0
fi
if [[ "$1" == "logs" ]]; then
    echo "stub logs"
    exit 0
fi
echo "unexpected docker $*" >&2
exit 1
'
run_check | grep -q 'is enabled' \
    || fail "HTTP 200 from the probe should pass on a dashboard-off install"

# Configured dashboard host and port must be used, not a hard-coded address.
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
if [[ "$1" == "exec" && "$3" == "cat" ]]; then
    echo "ping: {}"
    echo "api:"
    echo "  dashboard: true"
    echo "entryPoints:"
    echo "  traefik:"
    echo "    address: 10.0.0.5:9090"
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "curl" && "$4" == "--version" ]]; then
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "curl" ]]; then
    url="${*: -1}"
    if [[ "${url}" != "http://10.0.0.5:9090/strip-oauth2-cookie-probe" ]]; then
        echo "unexpected probe url ${url}" >&2
        exit 1
    fi
    printf "200"
    exit 0
fi
echo "unexpected docker $*" >&2
exit 1
'
run_check | grep -q 'is enabled' \
    || fail "probe should use the configured traefik entrypoint host and port"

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
if [[ "$1" == "exec" && "$3" == "cat" ]]; then
    echo "ping: {}"
    echo "entryPoints:"
    echo "  traefik:"
    echo "    address: \"127.0.0.1:8080\""
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "curl" && "$4" == "--version" ]]; then
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "curl" ]]; then
    printf "404"
    exit 0
fi
if [[ "$1" == "logs" ]]; then
    echo "plugin: failed to load module"
    exit 0
fi
echo "unexpected docker $*" >&2
exit 1
'
if run_check >"${tmp}/out" 2>"${tmp}/err"; then
    fail "probe HTTP 404 should fail"
fi
grep -q 'HTTP 404' "${tmp}/err" \
    || fail "probe failure should print the HTTP status"
grep -q 'plugin: failed to load module' "${tmp}/err" \
    || fail "probe failure should print recent Traefik logs"
grep -q 'Authorization:' "${tmp}/err" \
    && fail "probe check must not put dashboard credentials on the command line"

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
if [[ "$1" == "exec" && "$3" == "cat" ]]; then
    echo "ping: {}"
    echo "entryPoints:"
    echo "  traefik:"
    echo "    address: \"127.0.0.1:8080\""
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "curl" && "$4" == "--version" ]]; then
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "curl" ]]; then
    echo "curl: connection refused" >&2
    exit 7
fi
if [[ "$1" == "logs" ]]; then
    echo "traefik is starting"
    exit 0
fi
echo "unexpected docker $*" >&2
exit 1
'
if run_check >"${tmp}/out" 2>"${tmp}/err"; then
    fail "probe connection error should fail"
fi
grep -q 'connection refused' "${tmp}/err" \
    || fail "probe connection error should print curl diagnostics"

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
if [[ "$1" == "exec" && "$3" == "cat" ]]; then
    echo "entryPoints:"
    echo "  web:"
    echo "    address: \":80\""
    exit 0
fi
echo "unexpected docker $*" >&2
exit 1
'
if run_check >"${tmp}/out" 2>"${tmp}/err"; then
    fail "missing ping should fail"
fi
grep -q 'ping is not enabled' "${tmp}/err" \
    || fail "missing ping should say ping is not enabled"

echo "ok"
