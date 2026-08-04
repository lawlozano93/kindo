#!/bin/sh
# Kindo capability probe.
#
# Answers the questions that decide whether the lean shell client is viable,
# and writes them somewhere readable over USB. Run from KUAL, then plug in.

OUT=/mnt/us/kindo/probe.log
mkdir -p /mnt/us/kindo
: > "$OUT"

say() { echo "$*" >> "$OUT"; }

FBINK=/mnt/us/libkh/bin/fbink
screen() { [ -x "$FBINK" ] && "$FBINK" -q -m -y -1 "$*" 2>/dev/null; }

say "=== kindo probe $(date) ==="
say ""

say "-- system --"
say "uname:   $(uname -a 2>&1)"
say "arch:    $(uname -m 2>&1)"
say "busybox: $(busybox 2>&1 | head -1)"
say ""

say "-- tools --"
for t in hexdump awk dd timeout curl wget od cut sed; do
	if command -v "$t" > /dev/null 2>&1; then
		say "  yes  $t  ($(command -v $t))"
	else
		say "  NO   $t"
	fi
done
say ""

# The whole lean-client plan rests on this. busybox is sometimes built without
# hexdump format-string support, in which case we need a compiled helper.
say "-- hexdump -e support (critical) --"
if HD="$(hexdump -e '"%d\n"' -n 4 /dev/zero 2>&1)"; then
	say "  WORKS -> '$HD'"
else
	say "  FAILED -> $HD"
fi
say ""

say "-- input devices --"
cat /proc/bus/input/devices >> "$OUT" 2>&1
say ""

TOUCH="$(awk '
	/^I:/           { dev = "" }
	/^H: Handlers=/ { dev = ""
	                  if (match($0, /event[0-9]+/)) dev = substr($0, RSTART, RLENGTH) }
	/^B: ABS=/      { split($0, a, "=")
	                  if (dev != "" && a[2] + 0 != 0) { print "/dev/input/" dev; exit } }
' /proc/bus/input/devices 2>/dev/null)"
say "autodetected touch device: ${TOUCH:-NONE}"
say ""

say "-- live touch capture --"
if [ -n "$TOUCH" ]; then
	screen "PROBE: tap the screen a few times (5s)"
	say "capturing 5s from $TOUCH — tap now"
	# Keep the raw capture on the USB volume so the struct layout can be worked
	# out off-device rather than guessed at through a format string.
	RAW=/mnt/us/kindo/ev.bin
	timeout 5 dd if="$TOUCH" of="$RAW" bs=16 count=256 2>/dev/null
	SZ="$(wc -c < "$RAW" 2>/dev/null)"
	say "captured ${SZ:-0} bytes -> $RAW"

	say ""
	say "raw bytes (first 24 lines of hexdump -C):"
	hexdump -C "$RAW" 2>&1 | head -24 >> "$OUT"

	say ""
	say "hexdump -e as 16-byte records (sec usec type code value):"
	hexdump -e '2/4 "%u " 2/2 "%u " 1/4 "%d\n"' "$RAW" 2>&1 | head -20 >> "$OUT"

	say ""
	say "hexdump -e as 24-byte records (64-bit time_t layout):"
	hexdump -e '2/8 "%u " 2/2 "%u " 1/4 "%d\n"' "$RAW" 2>&1 | head -20 >> "$OUT"

	screen "PROBE: done — plug in the USB cable"
else
	say "no touch device found; skipping capture"
fi

say ""
say "-- panel geometry / rotation --"
say "fbink -e:"
"$FBINK" -e >> "$OUT" 2>&1
say ""
say "sysfs virtual_size: $(cat /sys/class/graphics/fb0/virtual_size 2>&1)"
say "sysfs rotate:       $(cat /sys/class/graphics/fb0/rotate 2>&1)"
say ""
say "lipc orientation props:"
lipc-get-prop com.lab126.winmgr orientation >> "$OUT" 2>&1
lipc-get-prop com.lab126.winmgr orientationLock >> "$OUT" 2>&1
say ""
say "accelerometer present?"
ls /sys/class/input/ 2>/dev/null | head >> "$OUT"
grep -il "accel\|gyro\|kx[0-9]" /proc/bus/input/devices >> "$OUT" 2>&1
grep -i "Name=" /proc/bus/input/devices >> "$OUT" 2>&1

say ""
say "-- frontlight / power --"
say "flIntensity:   $(lipc-get-prop com.lab126.powerd flIntensity 2>&1)"
say "powerd status: $(lipc-get-prop com.lab126.powerd status 2>&1 | head -3)"
for t in powerd_test lipc-set-prop lipc-get-prop; do
	command -v "$t" > /dev/null 2>&1 && say "  yes  $t" || say "  NO   $t"
done
say "powerd_test usage:"
powerd_test -h >> "$OUT" 2>&1
say ""
say "lipc powerd properties:"
lipc-probe -a com.lab126.powerd >> "$OUT" 2>&1

say ""
say "-- fbink --"
if [ -x "$FBINK" ]; then
	say "found at $FBINK"
	"$FBINK" -V >> "$OUT" 2>&1
else
	say "NOT at $FBINK"
	find /mnt/us -name fbink -type f 2>/dev/null | head -5 >> "$OUT"
fi

say ""
say "=== end ==="
