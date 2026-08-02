#!/bin/sh
# Kindo launcher.
#
# Screen ownership follows what KOReader does on this firmware, because that
# approach is proven here and the obvious one is not: stopping the framework
# trips the system watchdog and reboots the device.
#
# Instead we leave the framework running and take the screen from it —
# disable pillow (the chrome and status bar), then SIGSTOP awesome (the window
# manager) so nothing can redraw over us. Both are reversed on exit.

KOREADER_DIR="/mnt/us/koreader"
KINDO_DIR="/mnt/us/kindo"
LOG="$KINDO_DIR/kindo.log"

export LC_ALL="en_US.UTF-8"

log() { echo "$(date '+%H:%M:%S') $*" >> "$LOG"; }

: > "$LOG"
log "starting"

if [ ! -x "$KOREADER_DIR/luajit" ]; then
	log "FATAL: $KOREADER_DIR/luajit missing — KOReader must be installed"
	exit 1
fi

AWESOME_STOPPED="no"
PILLOW_DISABLED="no"

take_screen() {
	log "disabling pillow"
	lipc-set-prop com.lab126.pillow disableEnablePillow disable
	PILLOW_DISABLED="yes"

	# Disabling pillow alone doesn't stop the clock repainting on FW >= 5.7.2,
	# so freeze the window manager outright.
	log "stopping awesome"
	if killall -STOP awesome 2> /dev/null; then
		AWESOME_STOPPED="yes"
	else
		log "WARNING: could not stop awesome; the UI may draw over the board"
	fi
}

give_back_screen() {
	if [ "$AWESOME_STOPPED" = "yes" ]; then
		log "resuming awesome"
		killall -CONT awesome 2> /dev/null
	fi
	if [ "$PILLOW_DISABLED" = "yes" ]; then
		log "enabling pillow"
		lipc-set-prop com.lab126.pillow disableEnablePillow enable
		lipc-set-prop com.lab126.appmgrd start app://com.lab126.booklet.home
	fi
}

cleanup() {
	log "exiting"
	give_back_screen
	exit 0
}
trap cleanup INT TERM HUP EXIT

take_screen

# Inhibit the screensaver while the board is up.
lipc-set-prop com.lab126.powerd preventScreenSaver 1 2> /dev/null

# setupkoenv resolves Lua and FFI paths relative to the working directory, so
# the app has to be run from KOReader's directory even though it lives elsewhere.
cd "$KOREADER_DIR" || exit 1
log "launching kindo.lua"
./luajit "$KINDO_DIR/kindo.lua" >> "$LOG" 2>&1
log "kindo.lua exited ($?)"

lipc-set-prop com.lab126.powerd preventScreenSaver 0 2> /dev/null
