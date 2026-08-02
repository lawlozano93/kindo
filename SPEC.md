# Kindle Todo Board — Spec

A wall-mounted e-ink todo list. Tasks go in via Discord (or Raycast/Shortcuts →
Discord webhook), get rendered server-side to a PNG, and display on a jailbroken
Kindle. Completion works from Discord reactions and, later, from tapping the Kindle.

---

## 1. Goals

- Send a Discord message → it appears on the Kindle within ~60s
- React ✅ in Discord → task shows as done on the Kindle
- Tap the task on the Kindle → marks done, reflected back in Discord
- Quick capture from Mac (Raycast) and phone (Shortcuts) without opening Discord
- Runs for days on a charge

## 2. Non-goals (v1)

- Drag-to-reorder (Discord messages are chronological and fixed)
- Multiple users / auth beyond a URL token
- Due dates, recurring tasks, reminders
- Offline task *creation* on the Kindle

---

## 3. Hardware & environment

| Thing | Value |
|---|---|
| Device | Kindle 11th gen (2022 basic), 6" 300ppi |
| Firmware | 5.18.5.0.1, jailbroken (WinterBreak + hotfix) |
| Screen | 1072 × 1448, grayscale, no frontlight |
| Server (now) | macOS, local, `caffeinate -s`, static DHCP lease |
| Server (later) | Raspberry Pi on LAN, or Oracle Cloud Always Free |

**Portability rule:** all config via `.env`, no absolute paths. Moving hosts =
copy folder + `uv sync` + set env.

---

## 4. Architecture

```
Raycast ──webhook──┐
Shortcuts ─webhook─┼──→ Discord channel ──gateway──→ bot
You typing ────────┘                                  │
                                                      ▼
                                                   SQLite
                                                      │
                                              ┌───────┴───────┐
                                         render PNG      serve JSON
                                              │               │
                                              └──── HTTP ─────┘
                                                      │
                                                   Kindle
                                            (poll /hash, fetch on change)
```

Single Python process: discord.py and aiohttp share one asyncio event loop.
No IPC, no separate services. ~120MB RSS.

**Discord is the source of truth.** SQLite is a queryable mirror, reconciled
against channel history on every startup.

---

## 5. Data model

```sql
CREATE TABLE tasks (
  message_id   INTEGER PRIMARY KEY,  -- Discord snowflake; sorts chronologically
  channel_id   INTEGER NOT NULL,
  content      TEXT    NOT NULL,
  done         INTEGER NOT NULL DEFAULT 0,
  priority     INTEGER NOT NULL DEFAULT 0,
  deleted      INTEGER NOT NULL DEFAULT 0,
  created_at   TEXT    NOT NULL,     -- ISO8601 UTC
  completed_at TEXT
);

CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE outbox (              -- Kindle completions awaiting Discord write
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  message_id INTEGER NOT NULL,
  action TEXT NOT NULL,
  created_at TEXT NOT NULL
);
```

Using the Discord message ID as PK means no ID mapping and free chronological ordering.

---

## 6. Discord behaviour

### Emoji scheme

| Emoji | Meaning | Who adds it |
|---|---|---|
| ✅ | Done | Bot pre-adds as tap target; **a non-bot reaction marks it done** |
| ☑️ | Done, completed from the Kindle | Bot, on `POST /complete` |
| 🔥 | Priority — sorts to top | You |
| 🗑️ | Hide from board | You |

Removing ✅ un-completes the task. Free undo, no extra code.

### Events

- [x] `on_message` → insert task, bot auto-reacts ✅
- [x] `on_raw_reaction_add` → apply emoji meaning
- [x] `on_raw_reaction_remove` → reverse it
- [x] `on_raw_message_edit` → update task text
- [x] `on_raw_message_delete` → soft-delete task
- [x] `on_ready` → reconcile: fetch recent channel history, rebuild state

> **Use the `raw` variants.** Non-raw events only fire for messages in the bot's
> cache, so anything sent before the bot started would silently do nothing.

---

## 7. HTTP API

| Method | Path | Returns |
|---|---|---|
| `GET` | `/hash` | Content hash, plain text, a few bytes |
| `GET` | `/dash.png` | Rendered 1072×1448 PNG |
| `GET` | `/tasks.json` | Raw task list for a smart client |
| `POST` | `/complete` | `{"message_id": ...}` → mark done |
| `POST` | `/clear` | `{"scope": "all"\|"done"}` → archive off the board |
| `GET` | `/stats` | `?day=` / `?days=N` / `?month=YYYY-MM` |

Serving **both** `dash.png` and `tasks.json` means the client architecture stays
open — dumb shell script now, KOReader plugin later, same server.

If the server is ever publicly reachable, prefix all paths with a 32-char random
token (`/d/<token>/dash.png`). Otherwise the todo list is world-readable.

---

## 8. Rendering

- 1072 × 1448, grayscale PNG, pure black on white — no gradients or soft shadows
- ~15–18 rows fit comfortably
- Header: date, `updated as of HH:MM` beneath it, **open** count at the right
- Row: checkbox glyph + text, single line, ellipsis on overflow
- Age badge (`2d`) right-aligned on open tasks older than today — carry-over is
  automatic, this is what makes it *visible*
- Priority tasks sort to top
- Completed: filled box + strikethrough, greyed, below a hairline rule.
  Kept visible 24h, then archived off the board
- `updated HH:MM` bottom-left — doubles as the stale marker from §9
- Empty state: something nicer than a blank screen

> **Emoji are Discord-side only.** On a 16-level grayscale panel 🔥 and ✅ render
> as near-identical gray smudges. The Kindle needs its own visual language:
> priority = left rule + medium weight, done = filled box + strikethrough. Both
> read cleanly in pure black. Never draw the emoji themselves.

---

## 9. Carry-over, clearing, and stats

### Carry-over is the default

The board has no concept of a day — a task sits there until it's ticked. So an
unfinished task carries to tomorrow with no code at all. The `2d` age badge is
the only addition: it makes a task quietly rotting for a week actually say so.

### Clearing archives, never deletes

`archived_at` takes a task off the board while leaving the row intact.

- [x] `clear(scope="done")` — sweep off completed items
- [x] `clear(scope="all")` — wipe the board, including open tasks
- [ ] **Discord only.** No clear-all gesture on the Kindle: it's destructive, e-ink
      has no room for a confirmation step, and an accidental sleeve-brush that
      wipes the board is a far worse failure than having to reach for your phone.

Deleting instead of archiving would silently rewrite history for every day the
task was alive, which breaks the stats below.

### Stats are derived, not recorded

Because every task carries `created_at` and `completed_at`, "how many were open at
the end of any given day" is a query:

> created before midnight, and not completed before midnight

- [x] `stats_day(date)` — created, completed, open at end of day, carried in
- [x] `stats_range(start, end)` — per-day rows, totals, completion rate, best day
- [x] Days bucket in **local** time — "what did I get done today" means your day
- [ ] `/stats` and `/stats month` slash commands (phase 4)
- [ ] Optional end-of-day digest posted to Discord

**Why not a nightly rollup job:** a snapshot table gives you nothing before the day
you install it, loses any day the server was off at midnight, and can't be
corrected afterwards. Derived stats are retroactively correct — build the reporting
next month and today's numbers are still right.

---

## 10. Kindle client

### v1 — dumb poller (shell + fbink)

- [ ] KUAL extension at `/mnt/us/extensions/todo/` (`menu.json` + `run.sh`)
- [ ] Stop the Kindle framework on launch so it can't redraw over the board
- [ ] Poll `/hash` every 60s; only fetch the PNG when it changes
- [ ] `fbink -g file=...` to draw
- [ ] Full refresh every 10th redraw to clear ghosting; partial otherwise
- [ ] Keep powerd from suspending (`lipc-set-prop`)
- [ ] Restore framework cleanly on exit
- [ ] **Tolerate the server being down** — on a failed poll, keep the last image on
      screen and back off. Never blank the board. After ~5 consecutive failures,
      draw a small stale marker in the header so you can tell "nothing to do" from
      "nothing is reaching me"

### Manual refresh — tap anywhere

Forces an immediate poll *and* a full (non-partial) redraw, so one gesture fixes
both "this looks stale" and "the screen is getting ghosty".

**This is much cheaper than tap-to-complete** — you only need to detect *that* a
touch happened, not *where*. No coordinate parsing, no row mapping. A blocking
read of one event is enough:

```sh
while :; do
  dd if=/dev/input/event2 bs=16 count=1 2>/dev/null && touch /tmp/todo.refresh
done &
```

The main loop checks for the flag file each tick and skips its sleep when it's set.

- [ ] Confirm the right event device via `cat /proc/bus/input/devices`
- [ ] Debounce ~2s — a sleeve brushing the screen shouldn't spam the server
- [ ] Force a **full** refresh on manual trigger (partial elsewhere) so it doubles
      as the ghosting fix
- [ ] Brief header flash or `refreshing…` so a tap visibly did something — otherwise
      an unchanged board is indistinguishable from a dead script

> Building this de-risks Phase 5: once you're reading `/dev/input` at all, adding
> coordinate parsing for tap-to-complete is an increment, not a new capability.

### v2 — tap to complete (KOReader plugin, optional)

- [ ] Register touch zones via `InputContainer`
- [ ] Fetch `/tasks.json`, render natively (crisp text, real tap targets)
- [ ] **Optimistic update** — draw ☑ immediately, POST after
- [ ] **Partial refresh of the tapped row only** (~150ms, vs ~1s full-screen flash)
- [ ] **Queue failed POSTs locally**, flush on next successful poll

> Without the local queue, a tap during a WiFi drop looks done, then silently
> reverts on the next refresh. Worst possible failure mode for a todo list.

---

## 11. Input paths

- [ ] Discord webhook created on the channel
- [ ] Raycast script command — `mode silent`, one text argument, hotkey-bound
- [ ] Build JSON with `jq`, not string interpolation (quotes/apostrophes break it)
- [ ] Apple Shortcut doing the same POST → Share Sheet + Siri + Home Screen

> **Webhook messages have `author.bot == True`.** The standard
> `if message.author.bot: return` boilerplate silently drops every task sent from
> Raycast. Check `message.webhook_id is not None` and allow those through.

---

## 12. Running it

### What's actually running

**One Python process.** `ps aux | grep main.py` returns a single line.

| Component | Why it isn't a separate process |
|---|---|
| Web server | aiohttp shares the bot's asyncio event loop |
| Database | SQLite is a file, runs in-process |
| Renderer | Pillow draws directly, no browser or Node |
| Queue | The `outbox` table, no Redis |

A conventional version of this app would be Docker + Postgres + Redis + web +
worker — five processes, 1GB+. This is one process at ~120MB.

### No Docker (for now)

Docker Desktop on macOS runs a full Linux VM — **1–2GB of overhead before your
container starts.** For a single Python process that's a bad trade, and the
opposite of the goal.

If this later moves to a Raspberry Pi, Docker becomes nearly free there (no VM,
containers are just namespaced processes) and is worth reconsidering. Not on the Mac.

### Three ways to run it

| Mode | Command | Survives |
|---|---|---|
| **Dev** | `uv run src/main.py` | nothing — Ctrl-C or close terminal kills it |
| **Background** | `make start` (launchd) | closing the terminal, logout, reboot |
| **Later** | `systemctl` on a Pi | same, on Linux |

Use the dev mode while building. Promote to launchd in Phase 6.

### Control surface

- [ ] `Makefile` wrapping the launchd calls, so on/off is memorable:

```makefile
run:      uv run src/main.py                    # foreground, dev
start:    launchctl bootstrap gui/$(UID) $(PLIST)
stop:     launchctl bootout   gui/$(UID)/$(LABEL)
restart:  launchctl kickstart -k gui/$(UID)/$(LABEL)
status:   launchctl print     gui/$(UID)/$(LABEL)
logs:     tail -f data/todo.log
```

Same four verbs work later on a Pi by swapping launchctl for systemctl — the
Makefile is the stable interface.

### Raycast control

Two more script commands, both thin wrappers over the Makefile above.

- [ ] **`todo-server.sh`** — one entry, dropdown picks the action:

```bash
#!/bin/bash
# @raycast.schemaVersion 1
# @raycast.title Todo Server
# @raycast.mode compact
# @raycast.icon 🖥️
# @raycast.argument1 { "type": "dropdown", "placeholder": "Action", "data": [
#   {"title": "Start", "value": "start"}, {"title": "Stop", "value": "stop"},
#   {"title": "Restart", "value": "restart"}, {"title": "Status", "value": "status"}] }

cd ~/kindle && make "$1"
```

- [ ] **`todo-status.sh`** — `inline` mode renders live in Raycast's root search,
      so status is glanceable without running anything:

```bash
#!/bin/bash
# @raycast.schemaVersion 1
# @raycast.title Todo Board
# @raycast.mode inline
# @raycast.refreshTime 1m
# @raycast.icon ✅

if curl -sf --max-time 2 "$TODO_URL/tasks.json" > /tmp/todo.json; then
  echo "● $(jq '[.[] | select(.done == false)] | length' /tmp/todo.json) open"
else
  echo "○ server down"
fi
```

`/tasks.json` doubles as the health check — no separate endpoint needed.

### Discord control

**The bot *is* the server**, so `start` over Discord is impossible — if it's down,
nothing is listening to hear the command. Rather than build a watchdog (which just
moves the problem to a process that can never be stopped), accept the split:

- **Process control** lives on the machine → Raycast
- **Board control** lives in Discord

Use **slash commands**, not prefix commands. They arrive over the gateway (no HTTP
endpoint needed, since the bot is already connected) and create no channel message,
so they can't collide with task capture. A `!refresh` typed in the todo channel
would otherwise just become a task called "!refresh".

| Command | Does |
|---|---|
| `/status` | uptime, open/done counts, last render, **last Kindle poll** |
| `/preview` | posts the current board PNG into the channel |
| `/refresh` | force re-render and bump the hash |
| `/archive` | clear completed tasks off the board |
| `/restart` | `sys.exit(0)` — launchd's `KeepAlive` revives it |

- [ ] Restrict every command to your own user ID — otherwise anyone in the guild
      can restart your server
- [ ] **No `/stop`.** It's a one-way door with no Discord path back. Raycast owns stop.
- [ ] `/restart` requires plain `KeepAlive: true` in the plist — with
      `SuccessfulExit: false` a clean exit won't be revived. Expect ~10s before it
      returns, from launchd's `ThrottleInterval`
- [ ] Track the last Kindle poll timestamp and show it in `/status` — a silently
      unreachable Kindle is the likeliest failure and nothing else surfaces it

`/preview` is the sleeper feature: see exactly what's on your wall, from anywhere.

### Stopping is lossless

Discord holds every message while the server is down, and startup reconciliation
replays them. Nothing is lost; the board catches up within one poll of restarting.

- [ ] Store `last_seen_message_id` in `meta` and reconcile *after* it, rather than
      fetching a fixed-size window — otherwise a long downtime silently drops tasks
- [ ] `stop` = `launchctl bootout` (session-scoped; comes back at next login).
      For permanent off, `launchctl disable gui/$UID/$LABEL`
- [ ] `KeepAlive` in the plist means `kill` won't stop it — launchd restarts it.
      Stop must go through launchctl

### Memory budget

| Piece | Approx |
|---|---|
| Python interpreter | 15 MB |
| discord.py + aiohttp | 40 MB |
| Pillow | 20 MB idle, brief spike while rendering |
| SQLite | 5 MB |
| **Steady state** | **~120 MB** |

Easy wins, worth doing from the start:

- [ ] `chunk_guilds_at_startup=False` and `MemberCacheFlags.none()` — the member
      cache is the biggest avoidable allocation
- [ ] Request only the intents used: `message_content`, `guilds`, `guild_messages`,
      `guild_reactions`
- [ ] Render in Pillow mode `'L'` (grayscale), not RGBA — 4× less pixel memory,
      and the screen is grayscale anyway
- [ ] Cache the rendered PNG in memory (~100KB), re-render only on change

**CPU is the number that actually matters on a laptop.** The bot idles on a
WebSocket — no polling loop, no busy wait. Rendering fires only when a task
changes: a few times a day, ~50ms each. Effectively 0% CPU, no fan, no measurable
battery cost.

---

## 13. Build order

### Phase 0 — Discord setup ✅ *(you, not me)*
- [x] Create application + bot at `discord.com/developers/applications`
- [x] Enable **MESSAGE CONTENT** privileged intent
- [x] Invite bot: scope `bot`; perms Read Messages, Read Message History, Add Reactions
- [x] Developer Mode → copy channel ID
- [x] Create channel webhook for Raycast
- [x] Paste token / channel ID / webhook URL into `.env` — all six checks green

### Phase 1 — Server core ✅
- [x] `uv` project scaffold, `.env` loading, `.gitignore`
- [x] SQLite schema + queries — `src/db.py`
- [x] Bot connects, all six event handlers — `src/bot.py`
- [x] Startup reconciliation from channel history, keyed on `last_seen_message_id`
- [x] `make check` verifier for the phase 0 setup — `scripts/check_setup.py`

### Phase 2 — Render + serve
- [x] Pillow renderer → PNG — `src/render.py`
- [x] All four endpoints, bound to `0.0.0.0` — `src/web.py`
- [x] Hash changes only when visible content changes (excludes the timestamp —
      otherwise the Kindle re-downloads the full PNG every poll)
- [x] ETag / 304 so an unchanged board costs one tiny request
- [x] **Checkpoint: open `/dash.png` in a browser and see a real board** ✅

### Phase 3 — Kindle client ✅
Built twice. The shell + `fbink` client works but can't own the screen; the Lua
app replaced it and is what actually runs.

- [x] Shell client — KUAL extension, poll loop, `fbink` *(kept as a fallback)*
- [x] **Standalone Lua app** — `device/kindo/`, own launcher and KUAL entry
- [x] Screen ownership without stopping the framework
- [x] Native widget rendering from `/tasks.json` — no server-side PNG
- [x] Tap a row to toggle done, optimistic with rollback
- [x] Refresh / Quit as labelled tap targets
- [x] Auto-refresh on a timer
- [ ] Measure real battery life over a few days

### Phase 4 — Quick capture & control
- [x] Raycast `todo-add.sh` + hotkey
- [x] Raycast `todo-server.sh` (start/stop/restart/status dropdown)
- [x] Raycast `todo-refresh.sh` (force re-render, hotkey-bound)
- [x] Raycast `todo-status.sh` (inline, live in root search)
- [x] Discord slash commands — 6 synced guild-scoped (instant; a global sync can
      take an hour to propagate)
- [x] `/clear` and `/stats` wired to the §9 queries
- [x] `/restart` refuses unless `getppid() == 1` — without a supervisor it would
      be a one-way stop with no Discord path back
- [x] `POST /refresh` endpoint for the Raycast script
- [ ] Apple Shortcut *(you — same webhook POST, gets Share Sheet + Siri)*
- [ ] Add `scripts/raycast/` as a script directory in Raycast settings

### Phase 5 — Tap to complete ✅ *(absorbed into phase 3)*
Deferred as optional, then arrived for free: once the client drew its own widgets
instead of blitting a PNG, rows were already real tap targets. Serving
`/tasks.json` alongside `/dash.png` from the start is what made the pivot cheap.

- [x] Toggle from the device, both directions
- [ ] Re-invite the bot with Manage Messages so unticking clears a human ✅

### Phase 6 — Make it permanent
- [x] `launchd` agent — `scripts/launchd.sh`, `make launchd-install`
- [x] Plain `KeepAlive` (not `SuccessfulExit`) so `/restart` can work by exiting
      cleanly and letting launchd revive it. Verified: `kill -9` came back in ~1s
- [x] A **LaunchAgent**, not a Daemon — runs as you, so it reads `.env` and writes
      the project directory without permission gymnastics. Costs boot-time start:
      it begins at *login*, the honest limit of hosting on a laptop
- [ ] Static DHCP lease so the Kindle's target IP never moves
- [ ] Migrate to a Pi or free-tier VM if you want it up without being logged in

**Docker is not used and isn't planned.** This is one Python process; `launchd`
on macOS and `systemd` on Linux cover it. Docker Desktop on a Mac would add a
1–2 GB Linux VM to supervise 120 MB of Python.
- [x] Kindle autostart — **built, deliberately not enabled**

**Why autostart is off.** It writes an upstart job to `/etc/init` and makes the
board the device's default state from boot: reading then means quitting Kindo
first, and it returns on the next reboot. That's right for a dedicated wall
display and wrong for a Kindle you also read on — which this one is.

The home-screen tile gives the same one-tap access without taking the device
over, and without writing anything outside `/mnt/us`.

`Enable autostart` / `Disable autostart` stay in the KUAL menu for a future
dedicated device. Nothing touches the root partition until one is run.

---

## 14. Gotcha checklist

Things that will each cost an hour if missed:

- [x] **Never stop the Kindle framework.** `stop lab126_gui` sends SIGTERM to
      whatever KUAL launched *and* trips the system watchdog — it rebooted the
      device. Take the screen the way KOReader does on FW ≥ 5.7.2: disable
      `pillow`, `SIGSTOP awesome`, reverse both on exit
- [x] KOReader's modules read globals at **require** time, not call time. Set
      `G_reader_settings` before `require("device")` and run
      `CanvasContext:init(Device)` before the font layer, or it dies inside
      KOReader with errors that never mention your code
- [x] Position a strikethrough from the text widget's measured height. A
      hardcoded offset landed above the glyphs and read as an underline
- [x] Leave a dead gap between adjacent tap targets — a missed tap is
      recoverable, a silently mistapped neighbour is not
- [x] `import src` before `aiohttp` — uv's Python has no CA bundle, and recent
      aiohttp builds its SSL context *at import time*, so setting `SSL_CERT_FILE`
      afterwards silently does nothing. Handled in `src/__init__.py`
- [ ] MESSAGE CONTENT intent enabled — or every message body is empty
- [ ] `raw` reaction events — or pre-startup messages silently don't work
- [ ] `webhook_id` check — or Raycast tasks get dropped by the bot filter
- [ ] Bind `0.0.0.0` not `127.0.0.1` — or it works in your browser but not the Kindle
- [ ] Static IP for the server — or the Kindle loses it on DHCP renewal
- [ ] macOS firewall allows Python — or the connection is silently refused
- [ ] Partial refresh on tap — or every interaction flashes the whole screen
- [ ] Optimistic UI + offline queue — or taps feel broken on flaky WiFi
- [ ] URL token if ever public — or your todo list is on the open internet
- [ ] Kindle stays in airplane mode by default — an OTA could kill the jailbreak

---

## 15. Open sourcing

**Self-hosted, not a hosted bot.** Running one public bot means Discord
verification at 100 servers (identity + published privacy policy), storing every
user's todo list, and hosting image rendering plus bandwidth for everyone forever.
The audience jailbreaks Kindles — they can run a process.

### Let the bot configure itself

Four of the six setup steps are automatable, because the bot already has the
information or the permission:

- [ ] `/setup` in a channel → store `interaction.channel_id`, killing the
      "Developer Mode → right-click → Copy ID" step
- [ ] `/setup` also creates the channel webhook (needs Manage Webhooks) and DMs
      the URL — removes the step *and* the confusion with the Developer Portal's
      unrelated "Webhooks" page
- [ ] Move channel + webhook out of `.env` into the `meta` table, so `.env` holds
      only the token
- [ ] Keep `make check` as the diagnostic, but make failures name the fix

Leaving only what Discord genuinely requires a human for: create the app, copy the
token, enable MESSAGE CONTENT, click the invite link.

### The lean client — dropping the KOReader dependency

The Lua app works but needs KOReader installed: `require("device")` alone drags in
its device detection, input layer, power management and screen abstraction, plus
freetype, harfbuzz and the font tree for text. Vendoring that subset means
shipping most of KOReader — 20–40 MB, and coupled tightly enough to break on
upstream refactors. Wrong trade for "download, copy, run".

**Target package (~1 MB):**

```
kindo/
├── bin/fbink          bundled static ARM build
├── kindo.sh
├── config.sh
└── extensions/kindo/  KUAL entry
```

Requires a jailbroken Kindle with KUAL. Nothing else.

The shell client failed the first time for two reasons, both now solved:

- **Screen ownership** — it tried `stop framework`, which trips the watchdog.
  The correct method (disable `pillow`, `SIGSTOP awesome`) is proven on-device.
- **Touch coordinates** — it could only detect *that* a tap happened.

- [x] `GET /rows.txt` — `id top bottom done`, one line per row. Plain text, not
      JSON: the client is shell, and `awk` reads this in one line
- [x] Server owns all layout. It draws the PNG, so it already knows the geometry —
      the device does no layout maths, just `y -> task id`
- [ ] Parse touch coordinates with busybox `hexdump -e`. An `input_event` on
      32-bit ARM is 16 bytes: `tv_sec`, `tv_usec`, `type`, `code`, `value`
- [ ] Bundle `fbink` (NiLuJe's static ARM build, ~500 KB) so MRPI isn't required
- [ ] Retire the Lua app once this reaches parity; keep it in git history

**Open risk:** whether the Kindle's busybox `hexdump` supports `-e`. If not, the
choice is a small cross-compiled C helper or keeping the KOReader dependency.
Verify before committing to the approach.

### Release checklist

- [ ] A `systemd` unit for Pi/Linux, mirroring `scripts/launchd.sh`
- [ ] Prebuilt KUAL `.zip` as a GitHub release artifact
- [ ] README: portal screenshots, and a GIF of typing in Discord → board updating
- [ ] MIT licence
- [ ] Move this file to `docs/architecture.md` — good design doc, bad front page
- [ ] Audit history for the token before the repo goes public

---

## 16. Open questions

- What's the archive policy for completed tasks — hide after 24h, or a `#done` view?
- One channel or several (`#todo`, `#groceries`, `#work`) as separate boards?
- Does the board show anything besides tasks (date, weather, a count)?
- Do you actually want Phase 5, or is reaching for your phone fine?
