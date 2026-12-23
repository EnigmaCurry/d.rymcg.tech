#!/bin/bash
## CLI dispatch, non-TTY prompts, and non-interactive droplet quick parsing.
## Does not create DigitalOcean resources.
##
## Usage: bash _scripts/tests/cli_gumdrop_test.sh

set -euo pipefail

ROOT_DIR=$(readlink -f "$(dirname "${BASH_SOURCE[0]}")/../..")
CLI="${ROOT_DIR}/_scripts/user/d.rymcg.tech"
GUMDROP="${ROOT_DIR}/_scripts/gumdrop"
FAILS=0
PASSES=0

pass() {
    PASSES=$((PASSES + 1))
    echo "PASS: $*"
}

fail() {
    FAILS=$((FAILS + 1))
    echo "FAIL: $*" >&2
}

assert_contains() {
    local haystack="$1" needle="$2" message="$3"
    if [[ "${haystack}" == *"${needle}"* ]]; then
        pass "${message}"
    else
        fail "${message}"
        echo "  expected to contain: ${needle}" >&2
        echo "  actual: ${haystack}" >&2
    fi
}

assert_not_contains() {
    local haystack="$1" needle="$2" message="$3"
    if [[ "${haystack}" != *"${needle}"* ]]; then
        pass "${message}"
    else
        fail "${message}"
        echo "  did not expect: ${needle}" >&2
        echo "  actual: ${haystack}" >&2
    fi
}

assert_eq() {
    local actual="$1" expected="$2" message="$3"
    if [[ "${actual}" == "${expected}" ]]; then
        pass "${message}"
    else
        fail "${message}"
        echo "  expected: ${expected}" >&2
        echo "  actual:   ${actual}" >&2
    fi
}

run_capture() {
    ## Run a command, capture stdout+stderr, and record the exit code in RUN_RC.
    local rc=0
    RUN_OUT=$("$@" 2>&1) || rc=$?
    RUN_RC=${rc}
}

WORKDIR=$(mktemp -d)
trap 'rm -rf "${WORKDIR}"; [[ -n "${SSH_AGENT_PID:-}" ]] && ssh-agent -k >/dev/null 2>&1 || true' EXIT

## --- CLI dispatch ----------------------------------------------------------

run_capture "${CLI}" --help
assert_eq "${RUN_RC}" "0" "d.rymcg.tech --help exits 0"
assert_contains "${RUN_OUT}" "Main d.rymcg.tech sub-commands" "d.rymcg.tech --help prints help"
assert_not_contains "${RUN_OUT}" "Invalid command" "d.rymcg.tech --help is not an invalid command"

run_capture "${CLI}" -h
assert_eq "${RUN_RC}" "0" "d.rymcg.tech -h exits 0"
assert_contains "${RUN_OUT}" "Main d.rymcg.tech sub-commands" "d.rymcg.tech -h prints help"

run_capture "${CLI}" help
assert_eq "${RUN_RC}" "0" "d.rymcg.tech help exits 0"
assert_contains "${RUN_OUT}" "droplet" "d.rymcg.tech help mentions droplet"

run_capture "${CLI}" droplet help
assert_eq "${RUN_RC}" "0" "d.rymcg.tech droplet help exits 0"
assert_contains "${RUN_OUT}" "Usage: d.rymcg.tech droplet" "droplet help prints droplet usage"
assert_not_contains "${RUN_OUT}" "GNU bash" "droplet help does not run bash builtin help"
assert_not_contains "${RUN_OUT}" "shell commands are defined internally" "droplet help is not the bash builtin listing"

run_capture "${CLI}" droplet --help
assert_eq "${RUN_RC}" "0" "d.rymcg.tech droplet --help exits 0"
assert_contains "${RUN_OUT}" "quick [OPTIONS]" "droplet --help documents quick"

run_capture "${CLI}" droplet -h
assert_eq "${RUN_RC}" "0" "d.rymcg.tech droplet -h exits 0"
assert_contains "${RUN_OUT}" "Manage DigitalOcean droplets" "droplet -h prints droplet help"

run_capture "${CLI}" gumdrop help
assert_eq "${RUN_RC}" "0" "d.rymcg.tech gumdrop help exits 0"
assert_contains "${RUN_OUT}" "alias: gumdrop" "gumdrop help is the droplet help"

run_capture "${CLI}" droplet quick --help
assert_eq "${RUN_RC}" "0" "d.rymcg.tech droplet quick --help exits 0"
assert_contains "${RUN_OUT}" "Non-interactive mode" "droplet quick --help documents non-interactive mode"
assert_contains "${RUN_OUT}" "--size SLUG" "droplet quick --help documents --size"
assert_not_contains "${RUN_OUT}" "GNU bash" "droplet quick --help does not run bash help"

run_capture "${GUMDROP}" quick --help
assert_eq "${RUN_RC}" "0" "_scripts/gumdrop quick --help exits 0"
assert_contains "${RUN_OUT}" "GUMDROP_QUICK_NAME" "gumdrop quick --help documents env vars"

run_capture "${CLI}" droplet nosuchcmd
assert_eq "${RUN_RC}" "1" "unknown droplet command exits 1"
assert_contains "${RUN_OUT}" "Unknown droplet command: nosuchcmd" "unknown droplet command is rejected"
assert_not_contains "${RUN_OUT}" "command not found" "unknown droplet command is not executed as a shell command"

run_capture "${CLI}" droplet helpme
assert_eq "${RUN_RC}" "1" "droplet helpme is not bash help"
assert_contains "${RUN_OUT}" "Unknown droplet command: helpme" "droplet helpme is rejected"

run_capture "${CLI}" --not-a-command
assert_eq "${RUN_RC}" "1" "unknown top-level flag exits 1"
assert_contains "${RUN_OUT}" "Invalid command" "unknown top-level flag is invalid"

## `d droplet quick` must reach gumdrop_quick (doctl missing or later checks),
## never bash help:
run_capture "${CLI}" droplet quick
assert_not_contains "${RUN_OUT}" "GNU bash" "d.rymcg.tech droplet quick does not run bash help"
assert_not_contains "${RUN_OUT}" "Unknown droplet command" "d.rymcg.tech droplet quick is a known command"
if [[ "${RUN_OUT}" == *"doctl is not installed"* || "${RUN_OUT}" == *"stdin is not a TTY"* || "${RUN_OUT}" == *"needs a terminal"* ]]; then
    pass "d.rymcg.tech droplet quick reaches gumdrop_quick"
else
    fail "d.rymcg.tech droplet quick reaches gumdrop_quick"
    echo "  actual: ${RUN_OUT}" >&2
fi

run_capture "${GUMDROP}" quick
assert_not_contains "${RUN_OUT}" "GNU bash" "_scripts/gumdrop quick does not run bash help"

## --- non-TTY prompt errors -------------------------------------------------

run_capture bash -c "source '${ROOT_DIR}/_scripts/funcs.sh'; set -eo pipefail; ask 'Name' FOO 'bar'"
assert_eq "${RUN_RC}" "1" "ask without a TTY exits 1"
assert_contains "${RUN_OUT}" "stdin is not a TTY" "ask without a TTY prints a stderr hint"

run_capture bash -c "source '${ROOT_DIR}/_scripts/funcs.sh'; set -eo pipefail; ask_no_blank 'Name' FOO 'bar'"
assert_eq "${RUN_RC}" "1" "ask_no_blank without a TTY exits 1"
assert_contains "${RUN_OUT}" "Interactive prompt requires a terminal" "ask_no_blank without a TTY explains the failure"

run_capture bash -c "source '${ROOT_DIR}/_scripts/funcs.sh'; set -eo pipefail; wizard choose 'Pick' a b"
assert_eq "${RUN_RC}" "1" "wizard choose without a TTY exits 1"
assert_contains "${RUN_OUT}" "stdin is not a TTY" "wizard choose without a TTY prints a stderr hint"

run_capture bash -c "source '${ROOT_DIR}/_scripts/funcs.sh'; set -eo pipefail; choose 'Pick' a b"
assert_eq "${RUN_RC}" "1" "choose without a TTY exits 1"
assert_contains "${RUN_OUT}" "stdin is not a TTY" "choose without a TTY prints a stderr hint"

## --- mock DigitalOcean + docker for dry-run parsing ------------------------

mkdir -p "${WORKDIR}/bin"
cat > "${WORKDIR}/bin/doctl" <<'MOCK'
#!/bin/bash
set -euo pipefail
cmd="${1:-}"; shift || true
case "${cmd}" in
    account)
        if [[ "${1:-}" == "get" ]]; then
            if [[ " $* " == *" --format Email "* ]]; then
                echo "agent@example.com"
            elif [[ " $* " == *" --format Team "* ]]; then
                echo ""
            fi
            exit 0
        fi
        ;;
    auth)
        if [[ "${1:-}" == "list" ]]; then
            echo "default (current)"
            exit 0
        fi
        if [[ "${1:-}" == "token" ]]; then
            echo "test-token"
            exit 0
        fi
        ;;
    compute)
        sub="${1:-}"; shift || true
        case "${sub}" in
            droplet)
                if [[ "${1:-}" == "list" ]]; then
                    exit 0
                fi
                ;;
            region)
                if [[ "${1:-}" == "list" ]]; then
                    if [[ " $* " == *" --output json "* ]]; then
                        echo '[{"slug":"nyc2","name":"New York 2","available":true},{"slug":"sfo3","name":"San Francisco 3","available":true}]'
                    else
                        echo "nyc2"
                    fi
                    exit 0
                fi
                ;;
            size)
                if [[ "${1:-}" == "list" ]]; then
                    cat <<'JSON'
[
  {"slug":"s5-2vcpu-2gb","vcpus":2,"memory":2048,"disk":50,"price_monthly":12,"available":true,"regions":["nyc2","sfo3"]},
  {"slug":"s5-2vcpu-2gb-30gb","vcpus":2,"memory":2048,"disk":30,"price_monthly":12,"available":true,"regions":["nyc2"]},
  {"slug":"s-2vcpu-4gb","vcpus":2,"memory":4096,"disk":80,"price_monthly":24,"available":true,"regions":["nyc2"]},
  {"slug":"s-1vcpu-1gb","vcpus":1,"memory":1024,"disk":25,"price_monthly":6,"available":true,"regions":["sfo3"]}
]
JSON
                    exit 0
                fi
                ;;
            image)
                if [[ "${1:-}" == "list" ]]; then
                    echo "debian-13-x64 Debian"
                    echo "ubuntu-24-04-x64 Ubuntu"
                    exit 0
                fi
                ;;
            ssh-key)
                if [[ "${1:-}" == "list" ]]; then
                    if [[ -n "${MOCK_SSH_FP:-}" ]]; then
                        echo "111 ${MOCK_SSH_FP} testhost"
                    fi
                    exit 0
                fi
                ;;
            domain)
                if [[ "${1:-}" == "list" ]]; then
                    echo "example.com"
                    exit 0
                fi
                ;;
        esac
        ;;
esac
echo "mock doctl: unsupported: ${cmd} $*" >&2
exit 1
MOCK
chmod +x "${WORKDIR}/bin/doctl"

cat > "${WORKDIR}/bin/docker" <<'MOCK'
#!/bin/bash
## Minimal stub so gumdrop quick can check context names without Docker.
if [[ "${1:-}" == "context" && "${2:-}" == "inspect" ]]; then
    exit 1
fi
exit 0
MOCK
chmod +x "${WORKDIR}/bin/docker"

## ssh-agent key so non-interactive quick can pick a key:
eval "$(ssh-agent -s)" >/dev/null
ssh-keygen -t ed25519 -N "" -f "${WORKDIR}/id_ed25519" -q
ssh-add "${WORKDIR}/id_ed25519" >/dev/null 2>&1
MOCK_SSH_FP=$(ssh-keygen -E md5 -lf "${WORKDIR}/id_ed25519.pub" | awk '{print $2}' | sed 's/^MD5://')
export MOCK_SSH_FP
export PATH="${WORKDIR}/bin:${PATH}"

## Size catalog helpers see current slugs, including s5-* and disk variants:
run_capture bash -c "source '${GUMDROP}'; _gumdrop_sizes_tsv nyc2"
assert_eq "${RUN_RC}" "0" "size catalog lists nyc2"
assert_contains "${RUN_OUT}" "s5-2vcpu-2gb" "nyc2 catalog includes s5-2vcpu-2gb"
assert_contains "${RUN_OUT}" "s5-2vcpu-2gb-30gb" "nyc2 catalog includes s5-2vcpu-2gb-30gb"
assert_not_contains "${RUN_OUT}" "s-1vcpu-2gb" "nyc2 catalog does not invent s-1vcpu-2gb"
assert_not_contains "${RUN_OUT}" $'s-1vcpu-1gb\t' "nyc2 catalog omits sizes not offered in nyc2"

run_capture bash -c "source '${GUMDROP}'; _gumdrop_default_size nyc2"
assert_eq "${RUN_OUT}" "s-2vcpu-4gb" "default size is s-2vcpu-4gb when that slug is offered"

run_capture bash -c "source '${GUMDROP}'; GUMDROP_DEFAULT_SIZE=s-1vcpu-2gb; _gumdrop_default_size nyc2"
assert_eq "${RUN_OUT}" "s5-2vcpu-2gb" "missing default slug falls back to cheapest 2 GiB size in region"

## Non-interactive parse via flags:
run_capture "${CLI}" droplet quick --yes --dry-run \
    --name testhost --domain example.com --region nyc2 \
    --size s5-2vcpu-2gb --tls acmedns --whoami yes --timezone Etc/UTC
assert_eq "${RUN_RC}" "0" "non-interactive dry-run with flags exits 0"
assert_contains "${RUN_OUT}" "GQ_NAME=testhost" "dry-run records --name"
assert_contains "${RUN_OUT}" "GQ_SIZE=s5-2vcpu-2gb" "dry-run accepts explicit s5 size slug"
assert_contains "${RUN_OUT}" "GQ_DOMAIN=example.com" "dry-run records --domain"
assert_contains "${RUN_OUT}" "GQ_TLS=acmedns" "dry-run records --tls"
assert_contains "${RUN_OUT}" "GQ_WHOAMI=true" "dry-run records --whoami yes"
assert_contains "${RUN_OUT}" "Dry run: no DigitalOcean resources" "dry-run does not create resources"

## Env vars, with a flag override:
run_capture env \
    GUMDROP_QUICK_NAME=envhost \
    GUMDROP_QUICK_DOMAIN=example.com \
    GUMDROP_QUICK_REGION=nyc2 \
    GUMDROP_QUICK_SIZE=s-2vcpu-4gb \
    GUMDROP_QUICK_TLS=none \
    GUMDROP_QUICK_WHOAMI=no \
    "${CLI}" droplet quick --yes --dry-run --size s5-2vcpu-2gb-30gb
assert_eq "${RUN_RC}" "0" "non-interactive dry-run with env vars exits 0"
assert_contains "${RUN_OUT}" "GQ_NAME=envhost" "env GUMDROP_QUICK_NAME is used"
assert_contains "${RUN_OUT}" "GQ_SIZE=s5-2vcpu-2gb-30gb" "CLI --size overrides GUMDROP_QUICK_SIZE"
assert_contains "${RUN_OUT}" "GQ_TLS=none" "env GUMDROP_QUICK_TLS is used"
assert_contains "${RUN_OUT}" "GQ_WHOAMI=false" "env GUMDROP_QUICK_WHOAMI=no is used"

## --non-interactive alias:
run_capture "${CLI}" droplet quick --non-interactive --dry-run \
    --name testhost --domain example.com --size s5-2vcpu-2gb
assert_eq "${RUN_RC}" "0" "--non-interactive is accepted"
assert_contains "${RUN_OUT}" "GQ_SIZE=s5-2vcpu-2gb" "--non-interactive dry-run resolves size"

## Missing required inputs:
run_capture "${CLI}" droplet quick --yes --dry-run --domain example.com
assert_eq "${RUN_RC}" "1" "--yes without --name fails"
assert_contains "${RUN_OUT}" "missing: --name" "--yes without --name names the missing flag"

## Unavailable size slug:
run_capture "${CLI}" droplet quick --yes --dry-run \
    --name testhost --domain example.com --region nyc2 --size s-1vcpu-2gb
assert_eq "${RUN_RC}" "1" "unavailable size slug is rejected"
assert_contains "${RUN_OUT}" "not offered in nyc2" "unavailable size error names the region"

## Default size when --size is omitted and s-2vcpu-4gb is offered:
run_capture "${CLI}" droplet quick --yes --dry-run \
    --name testhost --domain example.com --region nyc2
assert_eq "${RUN_RC}" "0" "dry-run without --size exits 0"
assert_contains "${RUN_OUT}" "GQ_SIZE=s-2vcpu-4gb" "omitted --size uses the offered default"

echo ""
echo "${PASSES} passed, ${FAILS} failed"
if [[ "${FAILS}" -ne 0 ]]; then
    exit 1
fi
