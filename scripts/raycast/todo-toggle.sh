#!/bin/bash

# @raycast.schemaVersion 1
# @raycast.title Toggle Task
# @raycast.mode compact
# @raycast.icon ☑️
# @raycast.packageName Kindo
# @raycast.argument1 { "type": "text", "placeholder": "part of the task", "optional": true }

# Type any part of a task to tick or untick it. Leave it blank to list the board.
#
# Raycast dropdowns are static metadata, so they can't be filled from live data —
# a substring match gets the same effect without leaving the keyboard.

set -uo pipefail

# ── If you copied this script out of the repo, set this to your checkout ──────
#    e.g. KINDO_DIR="$HOME/code/kindo"
KINDO_DIR="${KINDO_DIR:-}"

for _c in "${KINDO_DIR:-}" "$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)" "$HOME/kindle"; do
  [ -n "$_c" ] && [ -f "$_c/.env" ] && { KINDO_DIR="$_c"; break; }
done
[ -f "${KINDO_DIR:-}/.env" ] && { set -a; . "$KINDO_DIR/.env"; set +a; }
BASE="http://127.0.0.1:${PORT:-8080}"

query="${1:-}"

if ! json=$(curl -sf --max-time 5 "$BASE/tasks.json"); then
  echo "Server not responding"; exit 1
fi

# No argument: show the board rather than doing anything.
if [ -z "$query" ]; then
  out=$(echo "$json" | jq -r '.tasks[] | (if .done then "[x] " else "[ ] " end) + .text')
  [ -z "$out" ] && { echo "Board is empty"; exit 0; }
  echo "$out"
  exit 0
fi

matches=$(echo "$json" | jq -c --arg q "$query" \
  '[.tasks[] | select(.text | ascii_downcase | contains($q | ascii_downcase))]')
count=$(echo "$matches" | jq 'length')

if [ "$count" = "0" ]; then
  echo "No task matching \"$query\""; exit 1
fi

# Refuse to guess between several — ticking the wrong task is worse than asking.
if [ "$count" != "1" ]; then
  echo "$count tasks match \"$query\":"
  echo "$matches" | jq -r '.[] | "  " + .text'
  exit 1
fi

id=$(echo "$matches" | jq -r '.[0].id')
text=$(echo "$matches" | jq -r '.[0].text')
done_now=$(echo "$matches" | jq -r '.[0].done')
want=$([ "$done_now" = "true" ] && echo false || echo true)

resp=$(curl -sf --max-time 5 -X POST "$BASE/complete" \
  -H "Content-Type: application/json" \
  --data-raw "$(jq -n --arg i "$id" --argjson d "$want" '{message_id: ($i|tonumber), done: $d}')") || {
    echo "Could not reach the server"; exit 1;
  }

warn=$(echo "$resp" | jq -r '.warning // empty')
mark=$([ "$want" = "true" ] && echo "done" || echo "back on the board")
echo "\"$text\" — $mark${warn:+ · $warn}"
