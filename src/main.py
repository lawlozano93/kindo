"""Entrypoint. Bot and web server share one asyncio loop — one process, no IPC."""

from __future__ import annotations

import asyncio
import logging
import sys

import discord

from . import config
from .bot import TodoBot
from .db import Store
from .web import Board, build_app, serve

log = logging.getLogger("todo")


def setup_logging() -> None:
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s  %(levelname)-7s %(name)s  %(message)s",
        datefmt="%H:%M:%S",
    )
    logging.getLogger("discord").setLevel(logging.WARNING)
    logging.getLogger("aiohttp").setLevel(logging.WARNING)


async def run() -> None:
    store = Store(config.DB_PATH)
    board = Board(store)

    bot = TodoBot(store, board)
    app = build_app(board, set_done=lambda mid, done: bot.set_done_from_device(mid, done))

    runner = await serve(app)
    try:
        await bot.start(config.DISCORD_TOKEN)
    except discord.PrivilegedIntentsRequired:
        sys.exit(
            "MESSAGE CONTENT intent is not enabled.\n"
            "  discord.com/developers/applications → your app → Bot →\n"
            "  Privileged Gateway Intents → enable MESSAGE CONTENT INTENT"
        )
    except discord.LoginFailure:
        sys.exit("DISCORD_TOKEN was rejected. Reset the token in the portal and update .env")
    finally:
        await runner.cleanup()
        if not bot.is_closed():
            await bot.close()
        store.close()


def main() -> None:
    setup_logging()
    try:
        asyncio.run(run())
    except KeyboardInterrupt:
        log.info("stopped")


if __name__ == "__main__":
    main()
