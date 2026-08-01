"""Phase 0 verifier — confirms the Discord side is wired up before you run the bot.

Read-only: validates the webhook by fetching it rather than posting, so running
this never puts a test message in your channel.

    make check
"""

from __future__ import annotations

import src  # noqa: F401  — must precede aiohttp; see src/__init__.py

import asyncio
import re
import sys

import aiohttp
import discord

from src import config

PASS, FAIL = "\033[32m  ok  \033[0m", "\033[31m fail \033[0m"

_failed = False


def ok(msg: str) -> None:
    print(f"[{PASS}] {msg}")


def bad(msg: str, fix: str = "") -> None:
    global _failed
    _failed = True
    print(f"[{FAIL}] {msg}")
    if fix:
        for line in fix.splitlines():
            print(f"         {line}")


async def check_webhook() -> None:
    if not config.WEBHOOK_URL:
        bad(
            "DISCORD_WEBHOOK_URL is empty",
            "Channel Settings → Integrations → Webhooks → New Webhook → Copy Webhook URL\n"
            "(only needed for Raycast and Shortcuts capture — the bot works without it)",
        )
        return

    match = re.search(r"/webhooks/(\d+)/([\w-]+)", config.WEBHOOK_URL)
    if not match:
        bad("DISCORD_WEBHOOK_URL doesn't look like a webhook URL")
        return

    async with aiohttp.ClientSession() as session:
        async with session.get(config.WEBHOOK_URL) as resp:
            if resp.status != 200:
                bad(f"Webhook rejected with HTTP {resp.status} — it may have been deleted")
                return
            data = await resp.json()

    if int(data["channel_id"]) != config.CHANNEL_ID:
        bad(
            f"Webhook posts to channel {data['channel_id']}, but DISCORD_CHANNEL_ID "
            f"is {config.CHANNEL_ID}",
            "Tasks sent from Raycast would land in a channel the bot isn't watching.",
        )
        return

    ok(f"Webhook valid — posts to the same channel ({data.get('name', 'webhook')})")


class Probe(discord.Client):
    async def on_ready(self) -> None:
        ok(f"Token valid — logged in as {self.user}")
        ok("MESSAGE CONTENT intent enabled")

        channel = self.get_channel(config.CHANNEL_ID)
        if channel is None:
            bad(
                f"Channel {config.CHANNEL_ID} not visible",
                "Either DISCORD_CHANNEL_ID is wrong, or the bot isn't in that server.\n"
                "Check: Developer Mode on → right-click the channel → Copy Channel ID",
            )
            await self.close()
            return

        ok(f"Channel found — #{channel.name} in {channel.guild.name}")

        perms = channel.permissions_for(channel.guild.me)
        needed = {
            "view_channel": "read the channel",
            "read_message_history": "reconcile past messages",
            "add_reactions": "pre-add the tick",
            "send_messages": "post /preview",
            "attach_files": "attach the board image to /preview",
        }
        missing = [f"{name} (needed to {why})" for name, why in needed.items() if not getattr(perms, name)]
        if missing:
            bad("Missing channel permissions:", "\n".join(f"- {m}" for m in missing))
        else:
            ok("Channel permissions look right")

        await self.close()


async def main() -> None:
    print("\nChecking Discord setup\n")
    ok(".env loaded")

    intents = discord.Intents.none()
    intents.guilds = True
    intents.message_content = True

    probe = Probe(intents=intents, chunk_guilds_at_startup=False)
    try:
        await asyncio.wait_for(probe.start(config.DISCORD_TOKEN), timeout=30)
    except discord.PrivilegedIntentsRequired:
        bad(
            "MESSAGE CONTENT intent is not enabled",
            "developers/applications → your app → Bot → Privileged Gateway Intents\n"
            "→ turn on MESSAGE CONTENT INTENT → Save",
        )
    except discord.LoginFailure:
        bad("DISCORD_TOKEN was rejected", "Reset the token in the portal and update .env")
    except asyncio.TimeoutError:
        bad("Timed out connecting to Discord")
    finally:
        if not probe.is_closed():
            await probe.close()

    await check_webhook()

    print()
    if _failed:
        print("Some checks failed — fix the above, then run `make check` again.\n")
        sys.exit(1)
    print("All good. Run `make run` to start the bot.\n")


if __name__ == "__main__":
    asyncio.run(main())
