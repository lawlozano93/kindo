#!/bin/bash

# @raycast.schemaVersion 1
# @raycast.title Refresh Board
# @raycast.mode silent
# @raycast.icon 🔄
# @raycast.packageName Kindo

set -uo pipefail
set -a; . "$HOME/kindle/.env" 2>/dev/null; set +a
BASE="http://127.0.0.1:${PORT:-8080}"

if out=$(curl -sf --max-time 3 -X POST "$BASE/refresh"); then
  echo "Re-rendered · $(echo "$out" | jq -r .hash)"
else
  echo "Server not responding"
fi
