#!/bin/bash

# @raycast.schemaVersion 1
# @raycast.title Refresh Board
# @raycast.mode silent
# @raycast.icon 🔄
# @raycast.packageName Kindo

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

if out=$(curl -sf --max-time 3 -X POST "$BASE/refresh"); then
  echo "Re-rendered · $(echo "$out" | jq -r .hash)"
else
  echo "Server not responding"
fi
