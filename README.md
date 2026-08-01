<img src="assets/icon/kindo-paper-256.png" width="88" alt="">

# Kindo

A todo board for a jailbroken Kindle, driven entirely from Discord.

Type a message in a Discord channel and it becomes a task. React ✅ and it's done.
A server renders the list to a PNG; the Kindle polls for it and draws it on e-ink,
where it costs nothing to keep on screen.

<img src="assets/board-sample.png" width="330" alt="The rendered board">

---

## Status

**Working:** the Discord bot, task storage, the renderer, the HTTP API, slash
commands, and Raycast integration.

**Not built yet:** the Kindle client itself. Today you can run the server and open
the board in a browser. The KUAL extension that draws it on the device is the next
piece of work — see [SPEC.md](SPEC.md).

So: interesting to read, usable as a Discord-driven todo API, not yet a wall display.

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

- Python 3.12+ and [uv](https://docs.astral.sh/uv/)
- A Discord server you own
- Eventually: a jailbroken Kindle with KUAL and `fbink`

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

### HTTP API

| | | |
|---|---|---|
| `GET` | `/hash` | content fingerprint, a few bytes |
| `GET` | `/dash.png` | the board, 1072×1448 grayscale |
| `GET` | `/tasks.json` | raw task list |
| `GET` | `/stats` | `?day=` · `?days=N` · `?month=YYYY-MM` |
| `POST` | `/complete` | mark done from the device |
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

Fuller reasoning, and everything still to build, is in [SPEC.md](SPEC.md).

## Licence

MIT
