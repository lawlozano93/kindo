#!/bin/bash

# @raycast.schemaVersion 1
# @raycast.title Todo Board
# @raycast.mode inline
# @raycast.refreshTime 1m
# @raycast.icon ✅
# @raycast.packageName Kindo

# inline mode renders straight into Raycast's root search, so the board's state
# is glanceable without running anything.

set -a; . "$HOME/kindle/.env" 2>/dev/null; set +a
BASE="http://127.0.0.1:${PORT:-8080}"

if ! json=$(curl -sf --max-time 2 "$BASE/tasks.json"); then
  echo "○ server down"
  exit 0
fi

open=$(echo "$json" | jq '[.tasks[] | select(.done == false)] | length')
today=$(curl -sf --max-time 2 "$BASE/stats" | jq -r '.completed // 0')
echo "● ${open} open · ${today} done today"
