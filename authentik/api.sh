#!/bin/bash
## api.sh PATH
## GET an authentik API path using AUTHENTIK_BOOTSTRAP_TOKEN from the
## env file (passed into the server container for this call). Example:
##   ./api.sh /api/v3/core/applications/

cd "$(dirname "${BASH_SOURCE[0]}")"
exec bash ./bootstrap.sh api "${1:-}"
