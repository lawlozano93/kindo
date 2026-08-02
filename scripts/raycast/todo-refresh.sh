#!/bin/bash

# @raycast.schemaVersion 1
# @raycast.title Refresh Board
# @raycast.mode silent
# @raycast.icon 🔄
# @raycast.packageName Kindo

set -uo pipefail
# Resolve the repo from this script's own location, so the checkout can live
# anywhere. Raycast runs script commands in place, so $0 is reliable.
KINDO_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
set -a; . "$KINDO_DIR/.env" 2>/dev/null; set +a
BASE="http://127.0.0.1:${PORT:-8080}"

if out=$(curl -sf --max-time 3 -X POST "$BASE/refresh"); then
  echo "Re-rendered · $(echo "$out" | jq -r .hash)"
else
  echo "Server not responding"
fi
