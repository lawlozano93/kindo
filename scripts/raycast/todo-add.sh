#!/bin/bash

# @raycast.schemaVersion 1
# @raycast.title Add Todo
# @raycast.mode silent
# @raycast.icon ✅
# @raycast.packageName Kindo
# @raycast.argument1 { "type": "text", "placeholder": "Task" }

# Posts into Discord rather than straight to the server, so Discord stays the
# single source of truth and the task is reactable like any other.

set -euo pipefail
set -a; . "$HOME/kindle/.env"; set +a

if [ -z "${DISCORD_WEBHOOK_URL:-}" ]; then
  echo "DISCORD_WEBHOOK_URL not set in ~/kindle/.env"; exit 1
fi

# jq builds the JSON — string interpolation breaks on quotes and apostrophes,
# which real tasks are full of.
curl -sf -X POST "$DISCORD_WEBHOOK_URL" \
  -H "Content-Type: application/json" \
  --data-raw "$(jq -n --arg c "$1" '{content: $c}')" > /dev/null

echo "Added: $1"
