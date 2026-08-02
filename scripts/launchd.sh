#!/bin/bash
# Install or remove the launchd agent that keeps the server running.
#
# A LaunchAgent (not a Daemon) on purpose: it runs as you, so it can read your
# .env and write into the project directory without permission gymnastics. The
# tradeoff is that it starts at login rather than at boot — fine for a Mac that
# stays logged in, and the honest limitation of hosting this on a laptop.
#
#   ./scripts/launchd.sh install|uninstall|status

set -uo pipefail

LABEL="com.kindo.board"
LEGACY_LABEL="com.lawlozano93.kindo"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
UV="$(command -v uv || echo "$HOME/.local/bin/uv")"
DOMAIN="gui/$(id -u)"

case "${1:-}" in
install)
	[ -x "$UV" ] || { echo "uv not found at $UV"; exit 1; }
	mkdir -p "$HOME/Library/LaunchAgents" "$ROOT/data"

	cat > "$PLIST" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key><string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$UV</string>
		<string>run</string>
		<string>python</string>
		<string>-m</string>
		<string>src.main</string>
	</array>
	<key>WorkingDirectory</key><string>$ROOT</string>
	<key>RunAtLoad</key><true/>
	<!-- Plain KeepAlive, not SuccessfulExit: /restart works by exiting cleanly
	     and relying on launchd to bring it back. -->
	<key>KeepAlive</key><true/>
	<key>ThrottleInterval</key><integer>10</integer>
	<key>StandardOutPath</key><string>$ROOT/data/todo.log</string>
	<key>StandardErrorPath</key><string>$ROOT/data/todo.log</string>
	<key>ProcessType</key><string>Background</string>
</dict>
</plist>
PLIST_EOF

	# Anything started by hand would hold the port.
	pkill -f "src.main" 2>/dev/null
	sleep 1
	# Also clear any agent from before the label was made generic.
	launchctl bootout "$DOMAIN/$LEGACY_LABEL" 2>/dev/null
	rm -f "$HOME/Library/LaunchAgents/$LEGACY_LABEL.plist"
	launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null
	launchctl bootstrap "$DOMAIN" "$PLIST" || { echo "bootstrap failed"; exit 1; }
	echo "installed — starts at login and restarts on crash"
	echo "  $PLIST"
	;;

uninstall)
	launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null
	rm -f "$PLIST"
	echo "removed. The server is stopped and will not start at login."
	;;

status)
	if launchctl print "$DOMAIN/$LABEL" > /dev/null 2>&1; then
		launchctl print "$DOMAIN/$LABEL" | grep -E "^\s+(state|pid|last exit)" | sed 's/^/  /'
	else
		echo "  not installed"
	fi
	;;

*)
	echo "usage: $0 install|uninstall|status"
	exit 1
	;;
esac
