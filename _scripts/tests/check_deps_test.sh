#!/bin/bash
## check-deps coverage for GNU awk (gawk) and column, plus the CLI
## project list parser that needs those tools.
##
## Usage: bash _scripts/tests/check_deps_test.sh

set -euo pipefail

ROOT_DIR=$(readlink -f "$(dirname "${BASH_SOURCE[0]}")/../..")
CHECK_DEPS="${ROOT_DIR}/_scripts/check_deps"
CLI="${ROOT_DIR}/_scripts/user/d.rymcg.tech"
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
    local rc=0
    RUN_OUT=$("$@" 2>&1) || rc=$?
    RUN_RC=${rc}
}

WORKDIR=$(mktemp -d)
trap 'rm -rf "${WORKDIR}"' EXIT

link_cmds() {
    ## Symlink the named commands into $1, skipping any listed after --skip.
    local dest="$1"; shift
    local skip=""
    local -a cmds=()
    while [[ $# -gt 0 ]]; do
        if [[ "$1" == "--skip" ]]; then
            skip="$2"
            shift 2
            continue
        fi
        cmds+=("$1")
        shift
    done
    mkdir -p "${dest}"
    local cmd src
    for cmd in "${cmds[@]}"; do
        if [[ -n "${skip}" && "${cmd}" == "${skip}" ]]; then
            continue
        fi
        src=$(command -v "${cmd}") || {
            echo "test setup: ${cmd} is not on PATH" >&2
            exit 1
        }
        ln -sf "${src}" "${dest}/${cmd}"
    done
}

CHECK_CMDS=(bash which dirname gawk awk column)

## --- Makefile lists the new deps ------------------------------------------

MAKE_CHECK=$(grep -E '^[[:space:]]*_scripts/check_deps ' "${ROOT_DIR}/Makefile")
assert_contains "${MAKE_CHECK}" " gawk" "Makefile check-deps lists gawk"
assert_contains "${MAKE_CHECK}" " column" "Makefile check-deps lists column"
assert_contains "${MAKE_CHECK}" " awk" "Makefile check-deps still lists awk"

## --- present tools ---------------------------------------------------------

run_capture "${CHECK_DEPS}" gawk column
assert_eq "${RUN_RC}" "0" "check_deps gawk column exits 0 when both are present"
assert_contains "${RUN_OUT}" "Looking for gawk ..." "check_deps reports looking for gawk"
assert_contains "${RUN_OUT}" "Looking for column ..." "check_deps reports looking for column"
assert_contains "${RUN_OUT}" "found" "check_deps reports found for present tools"

## Full `make check-deps` may fail here if unrelated tools such as docker
## are absent. Still require that the target looks for gawk and column,
## and that those two are reported found when they are installed.
run_capture make -C "${ROOT_DIR}" --no-print-directory check-deps
assert_contains "${RUN_OUT}" "Looking for gawk ..." "make check-deps looks for gawk"
assert_contains "${RUN_OUT}" "Looking for column ..." "make check-deps looks for column"
assert_contains "${RUN_OUT}" "found $(command -v gawk)" "make check-deps finds gawk"
assert_contains "${RUN_OUT}" "found $(command -v column)" "make check-deps finds column"
assert_not_contains "${RUN_OUT}" "No gawk found" "make check-deps does not report gawk missing"
assert_not_contains "${RUN_OUT}" "No column found" "make check-deps does not report column missing"

## --- missing column --------------------------------------------------------

link_cmds "${WORKDIR}/no-column" "${CHECK_CMDS[@]}" --skip column
run_capture env PATH="${WORKDIR}/no-column" "${CHECK_DEPS}" column
assert_eq "${RUN_RC}" "1" "check_deps column exits 1 when column is missing"
assert_contains "${RUN_OUT}" "Missing! No column found in PATH." "missing column is reported"
assert_contains "${RUN_OUT}" "Missing dependencies:" "missing column fails the dependency check"
assert_contains "${RUN_OUT}" "column" "missing column is named in the failure"

## --- missing gawk ----------------------------------------------------------

link_cmds "${WORKDIR}/no-gawk" "${CHECK_CMDS[@]}" --skip gawk
run_capture env PATH="${WORKDIR}/no-gawk" "${CHECK_DEPS}" gawk
assert_eq "${RUN_RC}" "1" "check_deps gawk exits 1 when gawk is missing"
assert_contains "${RUN_OUT}" "Missing! No gawk found in PATH." "missing gawk is reported"
assert_contains "${RUN_OUT}" "Missing dependencies:" "missing gawk fails the dependency check"

## Checking only `awk` still succeeds when awk is mawk; that is why
## check-deps also looks for gawk by name.
if command -v mawk >/dev/null 2>&1; then
    mkdir -p "${WORKDIR}/mawk-awk"
    ln -sf "$(command -v mawk)" "${WORKDIR}/mawk-awk/awk"
    ln -sf "$(command -v bash)" "${WORKDIR}/mawk-awk/bash"
    ln -sf "$(command -v which)" "${WORKDIR}/mawk-awk/which"
    ln -sf "$(command -v dirname)" "${WORKDIR}/mawk-awk/dirname"
    run_capture env PATH="${WORKDIR}/mawk-awk" "${CHECK_DEPS}" awk
    assert_eq "${RUN_RC}" "0" "check_deps awk exits 0 when awk is mawk"
    assert_contains "${RUN_OUT}" "Looking for awk ..." "mawk still satisfies an awk name check"

    run_capture env PATH="${WORKDIR}/mawk-awk" "${CHECK_DEPS}" gawk
    assert_eq "${RUN_RC}" "1" "check_deps gawk fails when only mawk is on PATH"
    assert_contains "${RUN_OUT}" "Missing! No gawk found in PATH." "mawk does not satisfy the gawk check"

    run_capture mawk 'BEGIN { if (match("hello", /h(.*)/, m)) print m[1] }'
    assert_eq "${RUN_RC}" "2" "mawk rejects GNU 3-argument match()"
    assert_contains "${RUN_OUT}" "syntax error" "mawk reports a syntax error for 3-argument match()"
fi

## --- CLI list uses gawk even when awk is mawk ------------------------------

if command -v mawk >/dev/null 2>&1; then
    mkdir -p "${WORKDIR}/cli-mawk"
    ## Keep the real PATH, but put mawk first as `awk`.
    ln -sf "$(command -v mawk)" "${WORKDIR}/cli-mawk/awk"
    run_capture env PATH="${WORKDIR}/cli-mawk:${PATH}" "${CLI}" list
    assert_eq "${RUN_RC}" "0" "d.rymcg.tech list exits 0 when awk is mawk"
    assert_not_contains "${RUN_OUT}" "syntax error" "d.rymcg.tech list does not trip mawk"
    assert_contains "${RUN_OUT}" "whoami" "d.rymcg.tech list prints whoami"
    assert_contains "${RUN_OUT}" "HTTP test service" "d.rymcg.tech list prints GNU-awk parsed descriptions"
fi

run_capture "${CLI}" list
assert_eq "${RUN_RC}" "0" "d.rymcg.tech list exits 0"
assert_contains "${RUN_OUT}" "HTTP test service" "d.rymcg.tech list includes project descriptions"
assert_contains "${RUN_OUT}" "whoami" "d.rymcg.tech list includes whoami"

echo ""
echo "${PASSES} passed, ${FAILS} failed"
if [[ "${FAILS}" -ne 0 ]]; then
    exit 1
fi
