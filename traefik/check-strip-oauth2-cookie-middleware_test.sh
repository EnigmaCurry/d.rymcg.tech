#!/bin/bash
# Exercise the post-install middleware status check with a stub docker CLI.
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
    echo "api:"
    echo "  dashboard: false"
    echo "entryPoints:"
    echo "  traefik:"
    echo "    address: 127.0.0.1:8080"
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "command" ]]; then
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "curl" ]]; then
    echo "{\"name\":\"strip-oauth2-cookie@file\",\"status\":\"enabled\"}"
    exit 0
fi
echo "unexpected docker $*" >&2
exit 1
'
run_check | grep -q 'is enabled' \
    || fail "enabled middleware should pass"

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
    echo "api:"
    echo "  dashboard: false"
    echo "entryPoints:"
    echo "  traefik:"
    echo "    address: 127.0.0.1:8080"
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "command" ]]; then
    exit 0
fi
if [[ "$1" == "exec" && "$3" == "curl" ]]; then
    echo "{\"name\":\"strip-oauth2-cookie@file\",\"status\":\"disabled\",\"error\":[\"plugin: failed to load\"]}"
    exit 0
fi
echo "unexpected docker $*" >&2
exit 1
'
if run_check >${tmp}/out 2>${tmp}/err; then
    fail "disabled middleware should fail"
fi
grep -q "status is 'disabled'" ${tmp}/err \
    || fail "disabled middleware should print Traefik status"
grep -q 'plugin: failed to load' ${tmp}/err \
    || fail "disabled middleware should print Traefik error"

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
    exit 0
fi
echo "unexpected docker $*" >&2
exit 1
'
if run_check >${tmp}/out 2>${tmp}/err; then
    fail "missing API should fail"
fi
grep -q 'API is not enabled' ${tmp}/err \
    || fail "missing API should say the API is not enabled"

echo "ok"
