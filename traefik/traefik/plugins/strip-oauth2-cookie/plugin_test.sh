#!/bin/bash
# Run the strip-oauth2-cookie unit tests.
# Usage: ./plugin_test.sh

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

if ! command -v go >/dev/null 2>&1; then
    echo "FAIL: go is not on PATH" >&2
    exit 1
fi

go test ./...
