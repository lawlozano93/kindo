# Kindo device settings. Edit this file, not run.sh.

# CHANGE THIS to wherever the board server runs. `ipconfig getifaddr en0` on a
# Mac, `hostname -I` on Linux. Set a DHCP reservation for it — if the address
# moves on a lease renewal the board silently stops updating.
SERVER="http://192.168.1.100:8080"

# Seconds between polls. Each poll is a few bytes unless the board changed,
# so this is cheaper than it looks.
INTERVAL=60

# Give up on a request after this long.
TIMEOUT=10

# Consecutive failures before the board is marked stale on screen.
STALE_AFTER=5

# Full-flash refresh every Nth redraw, to clear accumulated ghosting.
FLASH_EVERY=10

# Stop the Kindle UI while the board runs.
#
# Needed in practice: with the UI running, the home screen redraws over the
# board and its tiles stay live, so taps hit the library instead of the board.
#
# Stopping it also removes KUAL, so the quit gesture below is the way back.
STOP_UI=1

# Taps within QUIT_WINDOW seconds that quit the board and restore the UI.
# Single taps still refresh; this only fires on a deliberate burst.
QUIT_TAPS=3
QUIT_WINDOW=5

# Fallback panel size, used only if the geometry can't be detected. The client
# normally asks fbink and follows rotation automatically.
BOARD_W=1072
BOARD_H=1448
