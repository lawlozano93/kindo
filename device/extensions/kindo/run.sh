#!/bin/sh
# Kindo — poll the board server and draw it on the panel.
#
# Runs until stopped. Everything it touches is restored on exit, including the
# Kindle UI, so a crash or a kill leaves the device usable. If it ever doesn't,
# a reboot always recovers.

DIR="$(dirname "$0")"
. "$DIR/config.sh"

FBINK=/mnt/us/libkh/bin/fbink
STATE=/tmp/kindo
LOG=/mnt/us/extensions/kindo/kindo.log
PIDFILE="$STATE/pid"

log() { echo "$(date '+%H:%M:%S') $*" >> "$LOG"; }

# ---------------------------------------------------------------- stop mode

if [ "$1" = "stop" ]; then
	[ -f "$PIDFILE" ] && kill "$(cat "$PIDFILE")" 2>/dev/null
	sleep 1
	"$FBINK" -q -c 2>/dev/null
	"$FBINK" -q -m -y -1 "Kindo stopped" 2>/dev/null
	exit 0
fi

# ------------------------------------------------------- detach from the UI
#
# KUAL runs this script as a child of the Kindle framework, so stopping the
# framework would kill the very process doing the stopping. Re-launch into a
# new session first, then let KUAL's copy exit.

if [ "$1" != "--child" ]; then
	if command -v setsid > /dev/null 2>&1; then
		setsid sh "$0" --child > /dev/null 2>&1 &
	else
		nohup sh "$0" --child > /dev/null 2>&1 &
	fi
	exit 0
fi

mkdir -p "$STATE"
rm -f "$STATE/tap" "$STATE/quit" # stale flags from a previous run
: > "$LOG"

# ------------------------------------------------------------------ helpers

# curl isn't guaranteed on every firmware; busybox wget always is.
fetch() { # url outfile
	if command -v curl > /dev/null 2>&1; then
		curl -sf --max-time "$TIMEOUT" -o "$2" "$1"
	else
		wget -q -T "$TIMEOUT" -O "$2" "$1"
	fi
}

draw() { # "flash" for a full refresh
	if [ "$1" = "flash" ]; then
		"$FBINK" -q -f -g file="$STATE/board.png"
	else
		"$FBINK" -q -g file="$STATE/board.png"
	fi
}

# The touchscreen is whichever input device reports absolute coordinates.
# Names differ across Kindle models, so match on capability, not on name.
find_touch() {
	# Match eventN anywhere on the Handlers line — it may be the first entry
	# ("Handlers=event2") or a later one ("Handlers=kbd event0"), so field
	# position is not reliable.
	awk '
		/^I:/           { dev = "" }
		/^H: Handlers=/ { dev = ""
		                  if (match($0, /event[0-9]+/)) dev = substr($0, RSTART, RLENGTH) }
		/^B: ABS=/      { split($0, a, "=")
		                  if (dev != "" && a[2] + 0 != 0) { print "/dev/input/" dev; exit } }
	' /proc/bus/input/devices 2>/dev/null
}

# Tap anywhere to refresh. Only needs to know that a touch happened, never
# where — so no coordinate parsing, which is what makes this cheap.
watch_taps() {
	dev="$(find_touch)"
	[ -z "$dev" ] && { log "no touch device found; tap-refresh disabled"; return; }
	log "tap-refresh watching $dev"

	count=0
	first=0
	while :; do
		if dd if="$dev" bs=16 count=1 > /dev/null 2>&1; then
			# One physical tap emits dozens of events (position, tracking id,
			# sync). Drain the rest of the gesture so a single touch counts once,
			# instead of instantly reaching the quit threshold on its own.
			if command -v timeout > /dev/null 2>&1; then
				timeout 1 cat "$dev" > /dev/null 2>&1
			fi

			now="$(date +%s)"
			# Reset the burst if the previous taps have aged out.
			if [ $((now - first)) -gt "$QUIT_WINDOW" ]; then
				count=0
				first="$now"
			fi
			count=$((count + 1))

			if [ "$count" -ge "$QUIT_TAPS" ]; then
				log "quit gesture ($count taps)"
				touch "$STATE/quit"
				return
			fi
			touch "$STATE/tap"
			sleep 1 # debounce, or a sleeve brush spams the server
		fi
	done
}

ui_stop() {
	[ "${STOP_UI:-0}" = "1" ] || return 0
	if stop lab126_gui > /dev/null 2>&1; then
		log "stopped lab126_gui"
	elif stop framework > /dev/null 2>&1; then
		log "stopped framework"
	else
		log "WARNING: could not stop the UI; it will draw over the board"
	fi
	# Let the teardown finish blanking the panel before we draw over it.
	sleep 3
}
ui_start() {
	[ "${STOP_UI:-0}" = "1" ] || return 0
	start lab126_gui > /dev/null 2>&1 || start framework > /dev/null 2>&1
}

cleanup() {
	log "shutting down"
	[ -n "$WATCH_PID" ] && kill "$WATCH_PID" 2> /dev/null
	lipc-set-prop com.lab126.powerd preventScreenSaver 0 2> /dev/null
	ui_start
	rm -f "$PIDFILE"
	exit 0
}
trap cleanup INT TERM HUP

# -------------------------------------------------------------------- start

echo $$ > "$PIDFILE"
log "starting, server=$SERVER"

ui_stop
lipc-set-prop com.lab126.powerd preventScreenSaver 1 2> /dev/null
"$FBINK" -q -c
"$FBINK" -q -m -y -1 "Kindo starting — tap $QUIT_TAPS times to quit"

last_hash=""
fails=0
draws=0
stale_shown=0

while :; do
	if [ -f "$STATE/quit" ]; then
		rm -f "$STATE/quit"
		"$FBINK" -q -c
		"$FBINK" -q -m -y -1 "Kindo stopped"
		cleanup
	fi

	forced=0
	if [ -f "$STATE/tap" ]; then
		rm -f "$STATE/tap"
		forced=1
		"$FBINK" -q -m -y -1 "refreshing…"
	fi

	if fetch "$SERVER/hash" "$STATE/hash" 2> /dev/null; then
		new_hash="$(cat "$STATE/hash" 2> /dev/null)"
		fails=0

		if [ "$new_hash" != "$last_hash" ] || [ "$forced" = 1 ]; then
			if fetch "$SERVER/dash.png" "$STATE/board.new"; then
				mv "$STATE/board.new" "$STATE/board.png"
				last_hash="$new_hash"
				stale_shown=0
				log "fetched $new_hash"
			fi
		fi

		# Redraw every cycle, not only on change. The framework blanks the panel
		# as it shuts down, and the screensaver can too — if we only drew on
		# change, the board would stay blank until a task happened to change.
		if [ -f "$STATE/board.png" ]; then
			draws=$((draws + 1))
			# A manual tap always flashes, so one gesture fixes both a stale
			# board and accumulated ghosting.
			if [ "$forced" = 1 ] || [ $((draws % FLASH_EVERY)) -eq 0 ]; then
				draw flash
			else
				draw
			fi
		fi
	else
		fails=$((fails + 1))
		# Never blank the screen. A stale board is useful; an empty one is
		# indistinguishable from "nothing to do", which is the one wrong
		# message a todo list can send.
		if [ "$fails" -ge "$STALE_AFTER" ] && [ "$stale_shown" = 0 ]; then
			"$FBINK" -q -m -y -1 "offline — last update may be stale"
			stale_shown=1
			log "marked stale after $fails failures"
		fi
	fi

	# Start the tap watcher once, after the first successful pass.
	if [ -z "$WATCH_PID" ]; then
		watch_taps &
		WATCH_PID=$!
	fi

	# Sleep in slices so a tap doesn't wait out the whole interval.
	i=0
	while [ "$i" -lt "$INTERVAL" ]; do
		[ -f "$STATE/tap" ] && break
		[ -f "$STATE/quit" ] && break
		sleep 1
		i=$((i + 1))
	done
done
