#!/bin/bash

# @raycast.schemaVersion 1
# @raycast.title Add Todo
# @raycast.mode silent
# @raycast.icon ✅
# @raycast.packageName Kindo
# @raycast.argument1 { "type": "text", "placeholder": "Task" }

# Posts into Discord rather than straight to the server, so Discord stays the
# single source of truth and the task is reactable like any other.

set -uo pipefail

# ── If you copied this script out of the repo, set this to your checkout ──────
#    e.g. KINDO_DIR="$HOME/code/kindo"
#    Leave empty when the repo's own scripts/raycast folder is registered with
#    Raycast — it's found automatically then.
KINDO_DIR="${KINDO_DIR:-}"

# Locate the checkout. These scripts may be registered in place (repo layout) or
# copied into a Raycast scripts folder, so try an explicit override, then two
# levels up, then the common default.
for _c in "${KINDO_DIR:-}" "$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)" "$HOME/kindle"; do
  [ -n "$_c" ] && [ -f "$_c/.env" ] && { KINDO_DIR="$_c"; break; }
done
[ -f "${KINDO_DIR:-}/.env" ] || { echo "Kindo: .env not found — set KINDO_DIR to your checkout"; exit 1; }
set -a; . "$KINDO_DIR/.env"; set +a

if [ -z "${DISCORD_WEBHOOK_URL:-}" ]; then
  echo "DISCORD_WEBHOOK_URL not set in $KINDO_DIR/.env"; exit 1
fi

# jq builds the JSON — string interpolation breaks on quotes and apostrophes,
# which real tasks are full of.
curl -sf -X POST "$DISCORD_WEBHOOK_URL" \
  -H "Content-Type: application/json" \
  --data-raw "$(jq -n --arg c "$1" '{content: $c}')" > /dev/null

echo "Added: $1"
