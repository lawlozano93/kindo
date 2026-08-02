#!/bin/sh
# Disable Kindo on boot.

DIR="$(dirname "$0")"
LOG="$DIR/kindo.log"

say() { echo "$*"; echo "$(date '+%H:%M:%S') autostart: $*" >> "$LOG"; }

if [ ! -f /etc/init/kindo.conf ]; then
	say "autostart is not installed"
	exit 0
fi

mntroot rw || { say "ABORT: could not remount root rw"; exit 1; }
rm -f /etc/init/kindo.conf
mntroot ro
rm -f /mnt/us/kindo-autostart-remove.sh

say "removed /etc/init/kindo.conf"
echo "Kindo will no longer start on boot. Reboot to apply."
