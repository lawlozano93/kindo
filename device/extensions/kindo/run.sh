#!/bin/sh
# Kindo — the lean client.
#
# No Lua, no KOReader. Needs only busybox, fbink, and curl or wget.
#
# All layout lives on the server: it draws the PNG and publishes the hit areas
# at /rows.txt, so this script never computes a position. A tap becomes
# "(x,y) -> which id?", which is one line of awk.

DIR="$(dirname "$0")"
. "$DIR/config.sh"

STATE=/tmp/kindo
LOG="$DIR/kindo.log"
PIDFILE="$STATE/pid"

# fbink isn't bundled: upstream only publishes source, and the prebuilt Kindle
# binaries are forum attachments whose redistribution would drag GPL obligations
# into an MIT project. Every route to KUAL installs one of these copies anyway.
# Drop your own build at $DIR/bin/fbink and it wins.
for candidate in "$DIR/bin/fbink" /mnt/us/libkh/bin/fbink /mnt/us/koreader/fbink \
	/mnt/us/extensions/MRInstaller/bin/KHF/fbink /usr/bin/fbink; do
	[ -x "$candidate" ] && { FBINK="$candidate"; break; }
done

log() { echo "$(date '+%H:%M:%S') $*" >> "$LOG"; }

if [ "$1" = "stop" ]; then
	[ -f "$PIDFILE" ] && kill "$(cat "$PIDFILE")" 2> /dev/null
	exit 0
fi

# KUAL runs us inside the framework's process tree; detach so nothing we do to
# the UI can take us down with it.
if [ "$1" != "--child" ]; then
	if command -v setsid > /dev/null 2>&1; then
		setsid sh "$0" --child > /dev/null 2>&1 &
	else
		nohup sh "$0" --child > /dev/null 2>&1 &
	fi
	exit 0
fi

mkdir -p "$STATE"
rm -f "$STATE/tap" "$STATE/quit"
: > "$LOG"
echo $$ > "$PIDFILE"

if [ -z "$FBINK" ]; then
	# Reaches KUAL's own output, not just the log — otherwise this looks like
	# the board simply failing to start for no reason.
	echo "Kindo: fbink not found."
	echo "Install MRPI (it ships fbink), or drop a build at extensions/kindo/bin/fbink"
	log "FATAL: no fbink on any known path"
	exit 1
fi
log "starting, fbink=$FBINK server=$SERVER"

# ------------------------------------------------------------------ transport

fetch() { # url outfile
	if command -v curl > /dev/null 2>&1; then
		curl -sf --max-time "$TIMEOUT" -o "$2" "$1"
	else
		wget -q -T "$TIMEOUT" -O "$2" "$1"
	fi
}

post() { # path json
	if command -v curl > /dev/null 2>&1; then
		curl -sf --max-time "$TIMEOUT" -X POST -H "Content-Type: application/json" \
			-d "$2" "$SERVER$1" > /dev/null
	else
		wget -q -T "$TIMEOUT" --post-data="$2" \
			--header="Content-Type: application/json" -O /dev/null "$SERVER$1"
	fi
}

draw() {
	if [ "$1" = "flash" ]; then
		"$FBINK" -q -f -g file="$STATE/board.png"
	else
		"$FBINK" -q -g file="$STATE/board.png"
	fi
}

# Current panel geometry, accounting for rotation. The server does all layout,
# so supporting orientation is just telling it the shape we're currently in.
panel_size() {
	# fbink -e prints its state as shell-assignable vars and honours rotation.
	geo="$("$FBINK" -e 2>&1)"
	w="$(echo "$geo" | sed -n 's/.*viewWidth=\([0-9][0-9]*\).*/\1/p' | head -1)"
	h="$(echo "$geo" | sed -n 's/.*viewHeight=\([0-9][0-9]*\).*/\1/p' | head -1)"
	if [ -z "$w" ] || [ -z "$h" ]; then
		# Older builds only print it in prose.
		w="$(echo "$geo" | sed -n 's/.*fb info: \([0-9][0-9]*\)x[0-9].*/\1/p' | head -1)"
		h="$(echo "$geo" | sed -n 's/.*fb info: [0-9][0-9]*x\([0-9][0-9]*\).*/\1/p' | head -1)"
	fi
	if [ -z "$w" ] || [ -z "$h" ] && [ -r /sys/class/graphics/fb0/virtual_size ]; then
		s="$(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null)"
		w="${s%,*}"
		h="${s#*,}"
	fi
	case "$w$h" in
		*[!0-9]* | "") echo "$BOARD_W $BOARD_H" ;;
		*) echo "$w $h" ;;
	esac
}

# ------------------------------------------------------------ screen ownership
#
# Never `stop framework`: it SIGTERMs whatever KUAL launched and trips the
# system watchdog, which reboots the device. Take the screen the way KOReader
# does on FW >= 5.7.2 instead, and give it back on exit.

AWESOME_STOPPED=no
PILLOW_OFF=no

FB_DUMP=/var/tmp/kindo-fb.dump

take_screen() {
	# Snapshot the panel so we can put back exactly what was there. Without this
	# the board ghosts under the home screen after quitting — e-ink holds the
	# last image, and the framework only does partial refreshes when it repaints.
	cat /dev/fb0 > "$FB_DUMP" 2> /dev/null

	lipc-set-prop com.lab126.pillow disableEnablePillow disable 2> /dev/null && PILLOW_OFF=yes
	# Disabling pillow alone doesn't stop the clock repainting.
	killall -STOP awesome 2> /dev/null && AWESOME_STOPPED=yes
	log "screen taken (pillow=$PILLOW_OFF awesome=$AWESOME_STOPPED)"
}

release_screen() {
	# Restore the snapshot while we still own the panel, then force one full
	# flashing refresh to clear our pixels before handing control back.
	[ -s "$FB_DUMP" ] && cat "$FB_DUMP" > /dev/fb0 2> /dev/null
	"$FBINK" -q -f -s > /dev/null 2>&1 || "$FBINK" -q -f -c > /dev/null 2>&1

	[ "$AWESOME_STOPPED" = yes ] && killall -CONT awesome 2> /dev/null
	[ "$PILLOW_OFF" = yes ] && {
		lipc-set-prop com.lab126.pillow disableEnablePillow enable 2> /dev/null
		lipc-set-prop com.lab126.appmgrd start app://com.lab126.booklet.home 2> /dev/null
	}
	rm -f "$FB_DUMP"
	log "screen released"
}

cleanup() {
	log "exiting"
	[ -n "$WATCH_PID" ] && kill "$WATCH_PID" 2> /dev/null
	[ -n "${POWER_PID:-}" ] && kill "$POWER_PID" 2> /dev/null
	lipc-set-prop com.lab126.powerd preventScreenSaver 0 2> /dev/null
	fl_restore
	release_screen
	rm -f "$PIDFILE"
	exit 0
}
trap cleanup INT TERM HUP

# ------------------------------------------------------------------- touch
#
# An input_event on this kernel is 16 bytes: tv_sec(4) tv_usec(4) type(2)
# code(2) value(4). Each field needs its own hexdump spec — an iteration count
# like `2/4` silently runs the fields together, and an empty format consumes
# nothing at all.
#
# type 3 = EV_ABS, code 53 = ABS_MT_POSITION_X, 54 = ABS_MT_POSITION_Y.

find_touch() {
	awk '
		/^I:/           { dev = "" }
		/^H: Handlers=/ { dev = ""
		                  if (match($0, /event[0-9]+/)) dev = substr($0, RSTART, RLENGTH) }
		/^B: ABS=/      { split($0, a, "=")
		                  if (dev != "" && a[2] + 0 != 0) { print "/dev/input/" dev; exit } }
	' /proc/bus/input/devices 2>/dev/null
}

# The power key is the input device with keys but no absolute axes.
find_power() {
	awk 'BEGIN { RS = "" }
		/KEY=/ && !/ABS=[1-9a-f]/ {
			if (match($0, /event[0-9]+/)) { print "/dev/input/" substr($0, RSTART, RLENGTH); exit }
		}' /proc/bus/input/devices 2>/dev/null
}

# Paint the panel black so sleep looks like sleep. e-ink holds its last image,
# so without this the board simply stays up while the device is suspended.
paint_black() {
	dd if=/dev/zero of=/dev/fb0 bs="${SIZE% *}" count="${SIZE#* }" 2> /dev/null
	"$FBINK" -q -f -s > /dev/null 2>&1 || "$FBINK" -q -f -c > /dev/null 2>&1
}

# --- frontlight -------------------------------------------------------------
# The 2022 base Kindle does have a frontlight, driven through powerd.

FL_SAVED=""

fl_get() { lipc-get-prop com.lab126.powerd flIntensity 2> /dev/null; }
fl_set() { lipc-set-prop -i com.lab126.powerd flIntensity "$1" 2> /dev/null; }

fl_apply() {
	case "${BRIGHTNESS:-}" in
		"" | keep) return 0 ;;
		*[!0-9]*) log "BRIGHTNESS must be a number, got '$BRIGHTNESS'"; return 0 ;;
	esac
	FL_SAVED="$(fl_get)"
	fl_set "$BRIGHTNESS" && log "frontlight $FL_SAVED -> $BRIGHTNESS"
}

fl_restore() {
	[ -n "$FL_SAVED" ] && fl_set "$FL_SAVED"
}

# Suspending explicitly, because with awesome frozen the power button no longer
# reaches whatever normally handles it — the press is seen, but nothing acts.
suspend_device() {
	if command -v powerd_test > /dev/null 2>&1; then
		powerd_test -s > /dev/null 2>&1 && return 0
	fi
	lipc-set-prop -i com.lab126.powerd deviceSuspend 1 2> /dev/null
}

watch_power() {
	dev="$(find_power)"
	[ -z "$dev" ] && { log "no power key found; sleep blanking disabled"; return; }
	log "watching power key on $dev"
	while :; do
		dd if="$dev" bs=16 count=1 of="$STATE/pk.raw" 2> /dev/null || continue
		# type 1 = EV_KEY, value 1 = press. Ignore the release.
		if hexdump -e '1/4 "%u " 1/4 "%u " 1/2 "%u " 1/2 "%u " 1/4 "%d\n"' \
			"$STATE/pk.raw" 2> /dev/null | awk '$3 == 1 && $5 == 1 { found = 1 }
				END { exit !found }'; then
			touch "$STATE/power"
		fi
	done
}

watch_taps() {
	dev="$(find_touch)"
	[ -z "$dev" ] && { log "no touch device; taps disabled"; return; }
	log "watching $dev"

	while :; do
		# Read the gesture in two steps rather than streaming the device into a
		# pipe. Piping hexdump straight from /dev/input looks tidier, but its
		# stdout is then fully buffered — roughly 4KB, or ~160 events — so the
		# first several taps produce nothing at all and then arrive in a burst.
		#
		# Instead: block for the first event, sweep up the rest of the gesture,
		# then decode a finite file, which flushes when hexdump exits.
		dd if="$dev" bs=16 count=1 of="$STATE/ev.head" 2> /dev/null || continue
		timeout 1 dd if="$dev" bs=16 count=64 of="$STATE/ev.tail" 2> /dev/null
		cat "$STATE/ev.head" "$STATE/ev.tail" > "$STATE/ev.raw" 2> /dev/null
		rm -f "$STATE/ev.tail"

		hexdump -e '1/4 "%u " 1/4 "%u " 1/2 "%u " 1/2 "%u " 1/4 "%d\n"' \
			"$STATE/ev.raw" 2> /dev/null |
			awk -v out="$STATE/tap" '
				$3 == 3 && $4 == 53 { x = $5 }
				$3 == 3 && $4 == 54 { y = $5 }
				# Keep the last complete pair in the gesture, so a drag resolves
				# to where the finger lifted rather than where it landed.
				$3 == 0 && $4 == 0 && x != "" && y != "" { lx = x; ly = y }
				END { if (lx != "") print lx, ly > out }
			'
		# No debounce sleep: the sweep above already drained the rest of the
		# gesture, so the extra second only added latency.
	done
}

# --------------------------------------------------------------------- start

take_screen
# Leave powerd alone when sleep is allowed, so the power button and the idle
# timeout behave the way they normally would.
[ "${ALLOW_SLEEP:-1}" = "1" ] || lipc-set-prop com.lab126.powerd preventScreenSaver 1 2> /dev/null
fl_apply
"$FBINK" -q -c
"$FBINK" -q -m -y -1 "Kindo starting…"

watch_taps &
WATCH_PID=$!

if [ "${ALLOW_SLEEP:-1}" = "1" ]; then
	watch_power &
	POWER_PID=$!
fi

# How finely we can check for a tap while idling. busybox only supports
# fractional sleep when built with it, so probe once rather than assume.
if sleep 0.2 2> /dev/null; then
	TICK=0.2
	TICKS=$((INTERVAL * 5))
else
	TICK=1
	TICKS="$INTERVAL"
fi
log "tap polling every ${TICK}s"
SIZE="$(panel_size)"
ROT_FILE="$DIR/rotation"
ROT="$(cat "$ROT_FILE" 2>/dev/null)"
case "$ROT" in 0|90|180|270) ;; *) ROT=0 ;; esac
# The Basic 4 reports canRotate=0 and has no accelerometer, so orientation can
# never change underneath us — it only changes when the button is pressed.
GEO="w=${SIZE% *}&h=${SIZE#* }&rotate=$ROT"
log "panel geometry: $SIZE rotate=$ROT"

last_hash=""
last_size=""
fails=0
draws=0
stale=0

while :; do
	forced=0
	want_flash=0
	tapped=""

	if [ -f "$STATE/tap" ]; then
		tapped="$(cat "$STATE/tap" 2>/dev/null)"
		rm -f "$STATE/tap"
	fi

	# --- sleep ---------------------------------------------------------------
	# The device already suspends fine; e-ink just holds the board on screen, so
	# a sleeping Kindle looks awake. Blank it on the way down and repaint on the
	# way back up.
	if [ -f "$STATE/power" ]; then
		rm -f "$STATE/power"
		if [ "${asleep:-0}" = 1 ]; then
			asleep=0
			forced=1
			want_flash=1
			log "woke (power)"
		else
			asleep=1
			log "sleeping — blanking panel"
			paint_black
			suspend_device
		fi
	fi

	# The first touch after sleeping only wakes: acting on it would mean a stray
	# press on a dark screen hitting whatever button happened to be under it.
	if [ "${asleep:-0}" = 1 ] && [ -n "$tapped" ]; then
		tapped=""
		asleep=0
		forced=1
		want_flash=1
		log "woke (touch)"
	fi

	if [ -n "$tapped" ] && [ -f "$STATE/rows.txt" ]; then
		tx="${tapped% *}"
		ty="${tapped#* }"
		hit="$(awk -v x="$tx" -v y="$ty" \
			'$2 <= y && y < $3 && $4 <= x && x < $5 { print $1, $6; exit }' \
			"$STATE/rows.txt")"
		id="${hit% *}"
		was_done="${hit#* }"

		case "$id" in
			"") ;; # tapped empty space
			__quit)
				"$FBINK" -q -c
				"$FBINK" -q -m -y -1 "Kindo stopped"
				cleanup
				;;
			__refresh)
				forced=1
				want_flash=1
				"$FBINK" -q -m -y -1 "refreshing…"
				;;
			__rotate)
				ROT=$(( (ROT + 90) % 360 ))
				echo "$ROT" > "$ROT_FILE"
				GEO="w=${SIZE% *}&h=${SIZE#* }&rotate=$ROT"
				forced=1
				want_flash=1
				log "rotate -> $ROT"
				"$FBINK" -q -m -y -1 "rotating…"
				;;
			*)
				# Task rows are no longer tappable; only the footer acts.
				;;
		esac
	fi

	# Follow rotation. The hash covers content only, so a turned device would
	# otherwise keep showing a correctly-hashed image of the wrong shape.

	# After a tap we already know the board changed, so skip the /hash probe and
	# go straight to the image — one fewer round trip on the path you feel.
	if [ "${skip_hash:-0}" = 1 ]; then
		skip_hash=0
		new_hash="changed"
		fails=0
		got_hash=1
	elif fetch "$SERVER/hash" "$STATE/hash" 2> /dev/null; then
		new_hash="$(cat "$STATE/hash" 2> /dev/null)"
		fails=0
		got_hash=1
	else
		got_hash=0
	fi

	if [ "$got_hash" = 1 ]; then
		if [ "$new_hash" != "$last_hash" ] || [ "$forced" = 1 ]; then
			if fetch "$SERVER/dash.png?$GEO" "$STATE/board.new"; then
				mv "$STATE/board.new" "$STATE/board.png"
				fetch "$SERVER/rows.txt?$GEO" "$STATE/rows.txt"
				last_hash="$new_hash"
				stale=0
			fi
		fi
	else
		fails=$((fails + 1))
		if [ "$fails" -ge "$STALE_AFTER" ] && [ "$stale" = 0 ]; then
			"$FBINK" -q -m -y -1 "offline — board may be stale"
			stale=1
		fi
	fi

	# Redraw every cycle, not only on change: anything that clears the panel
	# would otherwise leave it blank until a task happened to change.
	if [ -f "$STATE/board.png" ] && [ "${asleep:-0}" != 1 ]; then
		draws=$((draws + 1))
		if [ "${want_flash:-0}" = 1 ] || [ $((draws % FLASH_EVERY)) -eq 0 ]; then
			draw flash
		else
			draw
		fi
	fi

	# Short slices so a tap is picked up promptly rather than at the next poll.
	# A single touch can straddle two reads, so the watcher occasionally emits
	# the same gesture twice. Two toggles cancel out, which looks exactly like
	# "tapping does nothing" — drop anything that landed while we were busy.
	if [ "${toggled:-0}" = 1 ]; then
		if [ -f "$STATE/tap" ]; then
			log "dropped duplicate tap: $(cat "$STATE/tap" 2>/dev/null)"
			rm -f "$STATE/tap"
		fi
		toggled=0
	fi

	i=0
	while [ "$i" -lt "$TICKS" ]; do
		[ -f "$STATE/tap" ] && break
		[ -f "$STATE/quit" ] && break
		sleep "$TICK"
		i=$((i + 1))
	done
done
