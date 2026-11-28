#!/bin/bash
## api.sh PATH
## GET an authentik API path using the bootstrap token, from inside the
## server container (no wget/curl in the image). Example:
##   ./api.sh /api/v3/core/applications/

cd "$(dirname "${BASH_SOURCE[0]}")"
exec bash ./bootstrap.sh api "${1:-}"
