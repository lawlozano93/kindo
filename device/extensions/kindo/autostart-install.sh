#!/bin/sh
# Enable Kindo on boot.
#
# Writes an upstart job to /etc/init on the root partition. This is the only
# part of Kindo that touches anything outside /mnt/us, and a malformed job here
# can affect booting — hence the guards below, which are not optional:
#
#   * the job tests that run.sh exists and, if it doesn't, stops itself instead
#     of failing repeatedly during boot
#   * an uninstaller is written to /mnt/us *before* the job is installed, so a
#     recovery path exists even if KUAL is unreachable
#
# Approach follows meepcat55/Kindle-KOReader-On-Boot, which is proven on this
# family of devices.

DIR="$(dirname "$0")"
TARGET=/mnt/us/extensions/kindo/run.sh
JOB=/etc/init/kindo.conf
LOG="$DIR/kindo.log"

# The framework takes roughly 90s to come up, and awesome must be fully loaded
# before we try to take the screen from it. Too short and the board starts
# against a half-built UI. Device-dependent; 75–85s is the working range.
DELAY=85

say() { echo "$*"; echo "$(date '+%H:%M:%S') autostart: $*" >> "$LOG"; }

if [ ! -x "$TARGET" ]; then
	say "ABORT: $TARGET missing or not executable"
	exit 1
fi

# Recovery script first, so it exists no matter what happens next.
cat > /mnt/us/kindo-autostart-remove.sh <<'REMOVER'
#!/bin/sh
# Disable Kindo on boot. Run from KUAL, or via `sh /mnt/us/kindo-autostart-remove.sh`.
mntroot rw
rm -f /etc/init/kindo.conf
mntroot ro
echo "Kindo autostart removed. Reboot to apply."
REMOVER
chmod +x /mnt/us/kindo-autostart-remove.sh
say "wrote /mnt/us/kindo-autostart-remove.sh"

mntroot rw || { say "ABORT: could not remount root rw"; exit 1; }

cat > "$JOB" <<CONF
start on started lab126_gui
stop on stopping lab126_gui

pre-start script
  # If the client is missing, stop this job rather than let it fail on every
  # boot. Without this guard a deleted script can interfere with booting.
  test -x $TARGET || { stop; exit 1; }
  # Wait for the framework and awesome to finish loading before taking over.
  /bin/sleep ${DELAY}s
end script

exec $TARGET --child
CONF

mntroot ro
say "installed $JOB (delay ${DELAY}s)"
echo
echo "Kindo will start on boot. Reboot to test."
echo "To undo: KUAL -> Kindo -> Disable autostart"
