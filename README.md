<img src="assets/icon/kindo-paper-256.png" width="88" alt="">

# Kindo

A todo board for a jailbroken Kindle, driven entirely from Discord.

Type a message in a Discord channel and it becomes a task. React ✅ and it's done.
A server renders the list to a PNG; the Kindle polls for it and draws it on e-ink,
where it costs nothing to keep on screen.

<img src="assets/board-sample.png" width="330" alt="The rendered board">

---

## Status

Working end to end on a Kindle Basic 4 (11th gen, FW 5.18.5): tasks go in from
Discord and appear on the device within a minute.

The panel is a **display with three buttons** — Refresh, Rotate, Quit. Completing
a task happens in Discord or Raycast, not on the Kindle. That was a deliberate
retreat: see [Why you can't tick a task on the panel](#why-you-cant-tick-a-task-on-the-panel).

Two pieces:

- **Server** — Discord bot, SQLite, renderer, HTTP API, slash commands
- **[Kindle client](device/)** — a shell script. No Python, no Lua, **no KOReader**

Untested on other Kindle models. The client ships a capability probe that reports
whether a given device has what it needs.

## Why Discord

Discord already has the data model. A message is a task, a reaction is state, and
the mobile app is a capture tool that's already on your phone. Nothing needed
building except the parts that render and display.

It also means input works from anywhere — phone, desktop, Raycast hotkey, Siri
shortcut — without writing a single UI.

## How it works

```
Raycast ──webhook──┐
Shortcuts ─webhook─┼──→ Discord channel ──gateway──→ bot
you typing ────────┘                                  │
                                                      ▼
                                                   SQLite
                                                      │
                                              render PNG · serve JSON
                                                      │
                                                   Kindle
                                          (polls /hash, fetches on change)
```

One Python process — the bot and the web server share an event loop, SQLite is a
file, and the renderer draws with Pillow. About 120 MB resident, effectively 0% CPU
at idle. No Docker, no Postgres, no Redis.

Discord is the source of truth; SQLite is a mirror that's reconciled from channel
history on every start. Stopping the server loses nothing.

## Requirements

- Python 3.12+ and [uv](https://docs.astral.sh/uv/), on something always-on
- A Discord server you own
- A jailbroken Kindle with KUAL

The server has to live somewhere that stays awake — a Pi, a spare box, a free-tier
VM. A Kindle can't host it: Discord's gateway needs a persistent connection, which
is the wrong shape for a device that sleeps aggressively.

## Setup

Create a Discord application at
[discord.com/developers/applications](https://discord.com/developers/applications):

1. **Bot → Reset Token**, copy it
2. **Bot → Privileged Gateway Intents → enable MESSAGE CONTENT**
3. **OAuth2 → URL Generator**: scopes `bot` and `applications.commands`;
   permissions View Channels, Send Messages, Attach Files, Add Reactions,
   Read Message History. Open the generated link and add it to your server.
4. Enable Developer Mode in Discord, right-click your channel → Copy Channel ID
5. Channel Settings → Integrations → Webhooks → New Webhook → copy the URL
   *(optional — only needed for Raycast and Shortcuts capture)*

Then:

```bash
cp .env.example .env   # paste in token, channel id, webhook
make check             # verifies all of the above
make run
```

`make check` validates the token, the intent, channel visibility, per-channel
permissions, and that the webhook points at the same channel — it fetches the
webhook rather than posting, so it won't leave a test message behind.

Open <http://localhost:8080/dash.png> to see the board.

### Keeping it running

```bash
make launchd-install
```

Installs a `launchd` agent: starts at login, restarts on crash, logs to
`data/todo.log`. `make launchd-status` to check it, `make launchd-uninstall` to
remove it. It also enables Discord's `/restart`, which works by exiting cleanly
and letting the supervisor bring it back.

It's a LaunchAgent rather than a Daemon, so it runs as you and can read `.env` —
at the cost of starting at *login* rather than boot. That's the real limit of
hosting this on a laptop; a Pi or a free-tier VM avoids it.

No Docker. This is one Python process, and on macOS `launchd` already supervises
processes — adding Docker Desktop would mean a 1–2 GB Linux VM to babysit 120 MB
of Python.

### On the Kindle

Copy `device/extensions/kindo/` and `device/documents/Kindo.sh` onto the device
over USB, set `SERVER` in `config.sh`, and launch from KUAL — or from the **Kindo**
tile that appears on the home screen. Full detail in [device/README.md](device/).

## Using it

Type in the channel to add a task. The bot pre-adds ✅ so completing is one click.

| Reaction | Effect |
|---|---|
| ✅ | done — click again to undo |
| 🔥 | priority, sorts to top |
| 🗑️ | hide from the board |

Editing a message updates the task. Deleting removes it.

### Slash commands

`/stats` · `/clear` · `/preview` · `/status` · `/refresh` · `/restart`

All replies are ephemeral, and everything is locked to the server owner.

`/preview` posts the rendered board into the channel, so you can see what's on the
wall from anywhere.

### Raycast (optional)

Five script commands in [`scripts/raycast/`](scripts/raycast/). They read your
`.env`, so no credentials are copied into the scripts.

**Option A — register the repo folder (nothing to configure).**
Raycast → Extensions → Script Commands → Script Folders → **+** → point it at
`<your-checkout>/scripts/raycast`. Raycast supports several folders, so this sits
alongside any you already use. The scripts find `.env` two levels up, wherever you
cloned to.

**Option B — copy them into a folder you already have registered.**
Then open each one and set the path at the top:

```bash
KINDO_DIR="$HOME/code/kindo"     # wherever you cloned it
```

Leave it empty for Option A.

**They must be executable**, or Raycast ignores them without a word — they just
never show up:

```bash
chmod +x todo-*.sh
```

Requires `jq`. The iOS equivalent is a Shortcut doing the same webhook POST, which
also gets you Siri and the share sheet.

| Command | Does |
|---|---|
| **Add Todo** | posts to the Discord webhook — bind a hotkey |
| **Toggle Task** | tick/untick by typing part of a task; blank lists the board |
| **Todo Board** | live in Raycast's root search: `● 3 open · 2 done today` |
| **Refresh Board** | force a re-render |
| **Todo Server** | start / stop / restart / status |
| **Clear Board** | completed only, or everything |

Capture goes *through Discord* rather than straight to the server, so Discord
stays the single source of truth and the task is reactable like any other.

Clear Board takes a dropdown rather than a bare hotkey on purpose — every other
command is safe to fire by reflex, and that one isn't.

Requires `jq`. The equivalent on iOS is a Shortcut doing the same webhook POST,
which also gets you Siri and the share sheet.

### HTTP API

| | | |
|---|---|---|
| `GET` | `/hash` | content fingerprint, a few bytes |
| `GET` | `/dash.png` | the board, 1072×1448 grayscale |
| `GET` | `/tasks.json` | raw task list |
| `GET` | `/stats` | `?day=` · `?days=N` · `?month=YYYY-MM` |
| `GET` | `/rows.txt` | hit areas: `id top bottom left right done` |
| `POST` | `/complete` | `{"message_id": …, "done": true\|false}` |
| `POST` | `/clear` | `{"scope": "all"\|"done"}` |
| `POST` | `/refresh` | force a re-render |

The client polls `/hash` and only downloads the PNG when it changes. A todo list is
unchanged most of the time, so this is close to free — which is what makes weeks of
battery life plausible.

Both `/dash.png` and `/tasks.json` exist so the client can be dumb (shell + `fbink`)
or smart (a KOReader plugin rendering natively), without changing the server.

## Design notes

**Stats are derived, not recorded.** Every task carries `created_at` and
`completed_at`, so "how many were open at the end of any day" is a query. That makes
the numbers retroactively correct — no nightly job, nothing lost when the server is
off at midnight. It's also why clearing *archives* rather than deletes.

**Carry-over is free.** The board has no concept of a day; a task sits there until
it's ticked. The age badge (`2d`) just makes that visible.

**No emoji on the panel.** On 16-level grayscale, 🔥 and ✅ collapse into
indistinguishable smudges. Priority is a left rule and bold weight; done is a filled
box and a strikethrough.

**The server owns all layout.** It draws the board, so it already knows where every
control is — and publishes that at `/rows.txt`. The device computes nothing; a tap is
`(x,y) -> which button?`, one line of `awk`. That asymmetry is what let the client
shrink from a Lua app on KOReader's runtime to a shell script with no dependencies —
and later made rotation a query parameter rather than a rewrite.

**Rotation is done in software.** The Basic 4 reports `canRotate=0` and has no
accelerometer, so there's nothing to follow. The server draws on a canvas shaped for
the reading orientation and turns the finished image to fit the panel; hit areas are
transformed to match, so the device still does no maths.

### Why you can't tick a task on the panel

It was built twice — once in Lua, once in shell — and removed both times.

A toggle needs immediate feedback to be safe. On e-ink behind a poll loop there
isn't any: the tap registers, the screen doesn't change for a second or two, so you
tap again — and the second tap undoes the first. The device log caught it exactly:

```
17:17:54  tap -> done=true      ← the completion landed
17:17:57  tap -> done=false     ← three seconds later, undone
```

Faster redraws and an on-screen acknowledgement helped, but the underlying mismatch
stayed: a destructive-if-repeated action behind slow feedback.

Refresh, Rotate and Quit survive because repeating them is harmless.

Fuller reasoning, and everything still to build, is in [SPEC.md](SPEC.md).

## Licence

MIT
