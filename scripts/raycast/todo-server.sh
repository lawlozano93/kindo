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
DIR="$(cd "$(dirname "$0")/../.." && pwd)"
set -a; . "$DIR/.env" 2>/dev/null; set +a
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
