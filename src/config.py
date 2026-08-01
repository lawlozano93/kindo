"""Environment config. Fails loudly at startup rather than mysteriously later."""

from __future__ import annotations

import os
import sys
from pathlib import Path

from dotenv import load_dotenv

ROOT = Path(__file__).resolve().parent.parent

load_dotenv(ROOT / ".env")


def _require(name: str) -> str:
    value = os.getenv(name, "").strip()
    if not value:
        sys.exit(f"{name} is missing from .env — copy .env.example and fill it in")
    return value


def _require_int(name: str) -> int:
    raw = _require(name)
    if not raw.isdigit():
        sys.exit(f"{name} must be a number, got {raw!r}")
    return int(raw)


DISCORD_TOKEN = _require("DISCORD_TOKEN")
CHANNEL_ID = _require_int("DISCORD_CHANNEL_ID")
WEBHOOK_URL = os.getenv("DISCORD_WEBHOOK_URL", "").strip()

# Who may run slash commands. Defaults to the server owner, which is you.
_owner = os.getenv("OWNER_ID", "").strip()
OWNER_ID = int(_owner) if _owner.isdigit() else None

HOST = os.getenv("HOST", "0.0.0.0")
PORT = int(os.getenv("PORT", "8080"))

BOARD_WIDTH = int(os.getenv("BOARD_WIDTH", "1072"))
BOARD_HEIGHT = int(os.getenv("BOARD_HEIGHT", "1448"))

DB_PATH = ROOT / os.getenv("DB_PATH", "data/todo.db")

# How far back to read on a first run, when there's no last_seen_message_id yet.
BACKFILL_LIMIT = int(os.getenv("BACKFILL_LIMIT", "500"))

DONE = "\N{WHITE HEAVY CHECK MARK}"
DONE_VIA_KINDLE = "\N{BALLOT BOX WITH CHECK}\N{VARIATION SELECTOR-16}"
PRIORITY = "\N{FIRE}"
DELETE = "\N{WASTEBASKET}\N{VARIATION SELECTOR-16}"
