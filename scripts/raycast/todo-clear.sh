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
# Resolve the repo from this script's own location, so the checkout can live
# anywhere. Raycast runs script commands in place, so $0 is reliable.
KINDO_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
set -a; . "$KINDO_DIR/.env" 2>/dev/null; set +a
BASE="http://127.0.0.1:${PORT:-8080}"

if ! out=$(curl -sf --max-time 5 -X POST "$BASE/clear" \
	-H "Content-Type: application/json" \
	--data-raw "$(jq -n --arg s "$1" '{scope: $s}')"); then
	echo "Server not responding"
	exit 1
fi

n=$(echo "$out" | jq -r '.cleared')
echo "Cleared ${n} task$([ "$n" = 1 ] || echo s) — archived, stats unaffected"
