#!/bin/bash

# @raycast.schemaVersion 1
# @raycast.title Clear Board
# @raycast.mode compact
# @raycast.icon 🧹
# @raycast.packageName Kindo
# @raycast.argument1 { "type": "dropdown", "placeholder": "Scope", "data": [{"title": "Completed only", "value": "done"}, {"title": "Everything", "value": "all"}] }

# A dropdown rather than a bare hotkey, deliberately. Every other Kindo command
# is safe to fire by reflex; this one isn't, so it costs one deliberate choice.

set -uo pipefail
# ── If you copied this script out of the repo, set this to your checkout ──────
#    e.g. KINDO_DIR="$HOME/code/kindo"
#    Leave empty when the repo's own scripts/raycast folder is registered with
#    Raycast — it's found automatically then.
KINDO_DIR="${KINDO_DIR:-}"

# Locate the checkout: an explicit override, then two levels up (repo layout),
# then the common default — the scripts may be registered in place or copied
# into a Raycast scripts folder.
for _c in "${KINDO_DIR:-}" "$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)" "$HOME/kindle"; do
  [ -n "$_c" ] && [ -f "$_c/.env" ] && { KINDO_DIR="$_c"; break; }
done
[ -f "${KINDO_DIR:-}/.env" ] && { set -a; . "$KINDO_DIR/.env"; set +a; }
BASE="http://127.0.0.1:${PORT:-8080}"

if ! out=$(curl -sf --max-time 5 -X POST "$BASE/clear" \
	-H "Content-Type: application/json" \
	--data-raw "$(jq -n --arg s "$1" '{scope: $s}')"); then
	echo "Server not responding"
	exit 1
fi

n=$(echo "$out" | jq -r '.cleared')
left=$(curl -sf --max-time 5 "$BASE/tasks.json" | jq '.tasks | length')

# "0" on its own reads like a failure. Say why it was zero.
if [ "$n" = "0" ]; then
  echo "Nothing to clear — the board was already empty"
else
  echo "Cleared ${n} task$([ "$n" = 1 ] || echo s) · ${left:-?} left — archived, stats unaffected"
fi
