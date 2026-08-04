# Kindle client

Mirrors the Kindle's own filesystem. `extensions/` and `documents/` map to
`/mnt/us/extensions/` and `/mnt/us/documents/`.

## Requirements

A jailbroken Kindle with **KUAL** installed. Nothing else — the client is
busybox, `fbink`, and `curl` or `wget`, all of which a jailbroken device already
has. No Python, no Lua, no KOReader.

## Install

1. Connect the Kindle by USB — it mounts as a drive
2. Copy `extensions/kindo/` into `extensions/` on the Kindle
3. Copy `documents/Kindo.sh` into `documents/`
4. Edit `extensions/kindo/config.sh` and set `SERVER` to your board server
5. Eject properly, then launch from **KUAL → Kindo → Start board**, or tap the
   **Kindo** tile that now appears on the home screen

## The home-screen tile

`documents/Kindo.sh` is a normal shell script whose comment headers the Kindle
hotfix reads:

```sh
# Name: Kindo
# Author: ...
# Icon: data:image/png;base64,...
```

That's enough to register it as a launchable library item with a custom icon —
no Kindlet, no Java, no signing certificate.

## How it stays small

All layout lives on the server. It renders the PNG *and* publishes the hit areas
at `/rows.txt`, so the device computes nothing:

```
__refresh 1368 1430  56  446 0     id top bottom left right done
__rotate  1368 1430 462  610 0
__quit    1368 1430 626 1016 0
```

A tap becomes one line of `awk`. That's what lets a shell script do the job a
Lua runtime was doing — and why rotation is a query parameter rather than a
rewrite.

## Controls

Three buttons in the footer, and nothing else on the panel responds to touch:

| | |
|---|---|
| **Refresh** | poll now, full-flash redraw (also clears ghosting) |
| **⟳** | rotate 0° → 90° → 180° → 270°, remembered across restarts |
| **Quit** | restore the Kindle UI and exit |

All three are safe to press twice. Ticking a task isn't on the panel: a toggle
needs immediate feedback, and on e-ink behind a poll loop a tap that looks
ignored gets repeated — which silently undoes it. Completion lives in Discord
and Raycast.

Rotation is done in software. The Basic 4 reports `canRotate=0` and has no
accelerometer, so the server draws a canvas shaped for the reading orientation
and turns the image to fit the panel.

## Sleep

The power button works normally. `ALLOW_SLEEP=1` (the default) leaves powerd
alone, and the client blanks the panel on the way down.

That blanking exists because e-ink holds its last image with no power, so a
suspended Kindle would otherwise keep displaying the board and look awake. The
board stays visible for a second or two after the press, then goes dark.

Freezing `awesome` appears to stop the power button reaching whatever normally
handles it, so the client calls suspend itself rather than relying on the press.

The first press or touch after sleeping only wakes — it doesn't activate the
button underneath, since a stray press on a dark screen shouldn't quit the board.

Set `ALLOW_SLEEP=0` to keep the board permanently awake. Right for a
mains-powered wall display, wasteful for a device you carry.

## Frontlight

The 2022 base Kindle does have one, driven through powerd.

```sh
BRIGHTNESS=keep   # leave it alone (default)
BRIGHTNESS=0      # off
BRIGHTNESS=8      # dim
```

Whatever the light was set to is saved and restored on exit, so quitting the
board doesn't leave the Kindle mysteriously dark. The valid range is
model-dependent — check `lipc-get-prop com.lab126.powerd flIntensity`.

## Touch

`input_event` on this kernel is 16 bytes — `tv_sec(4) tv_usec(4) type(2)
code(2) value(4)` — decoded with `hexdump -e`. Each field needs its own format
spec: an iteration count like `2/4` silently runs fields together, and an empty
format consumes no bytes at all.

Coordinates commit on `SYN_REPORT`, so a gesture is acted on once it's finished
rather than mid-stream.

## Screen ownership

**Never `stop framework`.** It sends SIGTERM to whatever KUAL launched *and*
trips the system watchdog, which reboots the device.

Instead, the same approach KOReader uses on FW ≥ 5.7.2: disable `pillow` (the
chrome and status bar), `SIGSTOP awesome` (the window manager), and reverse both
on exit. The framebuffer is snapshotted on start and restored on exit, followed
by one full flashing refresh — otherwise the board ghosts under the home screen,
since e-ink holds its last image and the framework only repaints partially.

## Troubleshooting

`extensions/kindo/kindo.log` records every fetch, draw, tap and rotation.

**Capability probe** in the KUAL menu checks the tools the client needs, decodes
a live touch capture, and writes a report to `kindo.log` — run it first if
something misbehaves on a device other than a Kindle Basic 4.

If the script is ever killed with `-9` the cleanup trap won't fire and the UI
stays hidden. Holding power for ~20 seconds reboots and always recovers it.
