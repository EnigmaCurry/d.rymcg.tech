#!/bin/sh
# Fake page + fake MCP agent against a live bridge.
set -eu
cd "$(dirname "$0")/.."
go test -count=1 -timeout 180s -v ./e2e
