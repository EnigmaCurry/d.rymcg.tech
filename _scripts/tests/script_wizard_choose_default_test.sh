#!/bin/bash
## Regression: script-wizard choose --default must match the option value.
## 0.1.34 treated a numeric --default as a list index, so bifrost `make key`
## exited 1 after the TTL prompt (`error: cancelled`) when the token budget
## default was 1000000 or 100000.
##
## Usage: bash _scripts/tests/script_wizard_choose_default_test.sh

set -euo pipefail

ROOT_DIR=$(readlink -f "$(dirname "${BASH_SOURCE[0]}")/../..")
BIN="${ROOT_DIR}/_scripts"
WIZARD="${BIN}/script-wizard"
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

if [[ ! -x "${WIZARD}" ]]; then
    "${BIN}/install_script-wizard" --yes
fi

LOCKED_VERSION=$(jq -r '.dependencies["script-wizard"].version' "${ROOT_DIR}/.tools.lock.json")
INSTALLED_VERSION=$("${WIZARD}" --version | awk '{print $2}')
if [[ "${INSTALLED_VERSION}" != "${LOCKED_VERSION}" ]]; then
    echo "script-wizard ${INSTALLED_VERSION} does not match lock ${LOCKED_VERSION}" >&2
    exit 1
fi

## Drive `choose` on a pty, accept the highlighted default with Enter, and
## return the captured stdout plus the process exit code.
choose_default() {
    python3 - "$WIZARD" "$@" <<'PY'
import os
import pty
import select
import sys
import time

wizard = sys.argv[1]
args = sys.argv[2:]
out_r, out_w = os.pipe()
pid, master = pty.fork()
if pid == 0:
    os.dup2(out_w, 1)
    os.close(out_r)
    os.close(out_w)
    os.execv(wizard, [wizard, "choose", *args])

os.close(out_w)
deadline = time.time() + 8
tty_buf = b""
sent_enter = False
stdout = b""
status = None
out_open = True

def drain_stdout():
    global stdout, out_open
    if not out_open:
        return
    while True:
        ready, _, _ = select.select([out_r], [], [], 0)
        if not ready:
            break
        chunk = os.read(out_r, 4096)
        if not chunk:
            out_open = False
            break
        stdout += chunk

while time.time() < deadline:
    readers = [master]
    if out_open:
        readers.append(out_r)
    ready, _, _ = select.select(readers, [], [], 0.2)
    if master in ready:
        try:
            chunk = os.read(master, 4096)
        except OSError:
            chunk = b""
        if chunk:
            tty_buf += chunk
            # Wait until inquire has drawn the prompt, then accept the default.
            if not sent_enter and b"enter to select" in tty_buf:
                os.write(master, b"\r")
                sent_enter = True
    if out_open and out_r in ready:
        chunk = os.read(out_r, 4096)
        if chunk:
            stdout += chunk
        else:
            out_open = False
    waited_pid, waited_status = os.waitpid(pid, os.WNOHANG)
    if waited_pid == pid:
        status = waited_status
        drain_stdout()
        break

if status is None:
    try:
        os.kill(pid, 9)
    except ProcessLookupError:
        pass
    _, status = os.waitpid(pid, 0)
    print("TIMEOUT", file=sys.stderr)
    sys.stderr.buffer.write(tty_buf[-500:] + b"\n")
    sys.exit(124)

exit_code = os.waitstatus_to_exitcode(status)
sys.stdout.buffer.write(stdout)
sys.exit(exit_code)
PY
}

expect_choice() {
    local expected="$1"
    shift
    local output rc
    set +e
    output=$(choose_default "$@")
    rc=$?
    set -e
    output=$(printf '%s' "${output}" | tr -d '\r' | tail -n 1)
    if [[ "${rc}" -eq 0 && "${output}" == "${expected}" ]]; then
        pass "$* -> ${expected}"
    else
        fail "$*"
        echo "  expected exit 0 and stdout '${expected}'" >&2
        echo "  actual exit ${rc} stdout '${output}'" >&2
    fi
}

expect_choice "1000000" \
    "What token budget should this key have?" \
    1000000 500k 1M unlimited custom --default 1000000

expect_choice "100000" \
    "What token budget should this key have?" \
    100000 1000000 500k 1M unlimited custom --default 100000

expect_choice "0" \
    "Select the depth of the snapshot" \
    1 0 --default 0

expect_choice "1" \
    --numeric --default 1 \
    "Pick by index" \
    "No" "Yes"

echo
echo "${PASSES} passed, ${FAILS} failed"
if [[ "${FAILS}" -ne 0 ]]; then
    exit 1
fi
