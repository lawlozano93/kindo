#!/bin/bash

# @raycast.schemaVersion 1
# @raycast.title Todo Server
# @raycast.mode compact
# @raycast.icon 🖥️
# @raycast.packageName Kindo
# @raycast.argument1 { "type": "dropdown", "placeholder": "Action", "data": [{"title": "Status", "value": "status"}, {"title": "Start", "value": "start"}, {"title": "Stop", "value": "stop"}, {"title": "Restart", "value": "restart"}] }

# Process control lives here rather than in Discord: if the server is down, the
# bot is down too, so there'd be nothing listening to hear a /start.

set -uo pipefail
# ── If you copied this script out of the repo, set this to your checkout ──────
#    e.g. KINDO_DIR="$HOME/code/kindo"
#    Leave empty when the repo's own scripts/raycast folder is registered with
#    Raycast — it's found automatically then.
KINDO_DIR="${KINDO_DIR:-}"

# Locate the checkout: an explicit override, then two levels up (repo layout),
# then the common default.
for _c in "${KINDO_DIR:-}" "$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)" "$HOME/kindle"; do
  [ -n "$_c" ] && [ -f "$_c/.env" ] && { KINDO_DIR="$_c"; break; }
done
[ -f "${KINDO_DIR:-}/.env" ] || { echo "Kindo: .env not found — set KINDO_DIR"; exit 1; }
DIR="$KINDO_DIR"
set -a; . "$DIR/.env"; set +a
BASE="http://127.0.0.1:${PORT:-8080}"

running() { curl -sf --max-time 2 "$BASE/hash" > /dev/null 2>&1; }

start() {
  if running; then echo "Already running"; return; fi
  cd "$DIR" && nohup uv run python -m src.main > "$DIR/data/todo.log" 2>&1 &
  for _ in $(seq 1 20); do sleep 0.5; running && { echo "Started"; return; }; done
  echo "Did not come up — check data/todo.log"
}

case "$1" in
  status)
    if running; then
      echo "Running · $(curl -sf "$BASE/tasks.json" | jq '[.tasks[]|select(.done==false)]|length') open"
    else
      echo "Stopped"
    fi ;;
  start)   start ;;
  stop)    pkill -f "src.main" && echo "Stopped" || echo "Nothing running" ;;
  restart) pkill -f "src.main" 2>/dev/null; sleep 1; start ;;
esac
