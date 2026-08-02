"""Discord slash commands.

Slash rather than `!prefix` commands on purpose: they produce no channel message,
so they can't collide with task capture. A `!refresh` typed in the todo channel
would otherwise become a task called "!refresh".

Deliberately no /stop — it's a one-way door with no Discord path back. Process
control lives on the machine (Raycast); Discord controls the board.
"""

from __future__ import annotations

import io
import logging
import os
import sys
from datetime import date, datetime, timedelta

import discord
from discord import app_commands

log = logging.getLogger("todo.cmd")

STARTED_AT = datetime.now()


def _uptime() -> str:
    delta = datetime.now() - STARTED_AT
    hours, rem = divmod(int(delta.total_seconds()), 3600)
    days, hours = divmod(hours, 24)
    if days:
        return f"{days}d {hours}h"
    return f"{hours}h {rem // 60}m" if hours else f"{rem // 60}m"


def _ago(iso: str | None) -> str:
    if not iso:
        return "never"
    delta = datetime.now() - datetime.fromisoformat(iso)
    secs = int(delta.total_seconds())
    if secs < 90:
        return f"{secs}s ago"
    if secs < 5400:
        return f"{secs // 60}m ago"
    return f"{secs // 3600}h ago"


def register(tree: app_commands.CommandTree, bot, board) -> None:
    store = board.store

    async def allowed(interaction: discord.Interaction) -> bool:
        if bot.owner_id and interaction.user.id != bot.owner_id:
            await interaction.response.send_message(
                "This board isn't yours to command.", ephemeral=True
            )
            return False
        return True

    @tree.command(name="status", description="Board and server health")
    async def status(interaction: discord.Interaction) -> None:
        if not await allowed(interaction):
            return
        open_count, done_count = store.counts()
        last_poll = store.meta_get("last_kindle_poll")
        body = (
            f"**{open_count} open** · {done_count} done\n"
            f"uptime {_uptime()} · changed {store.meta_get('last_change') or '—'}\n"
            f"kindle last polled **{_ago(last_poll)}**"
        )
        await interaction.response.send_message(body, ephemeral=True)

    @tree.command(name="preview", description="Post the board as it looks on the Kindle")
    async def preview(interaction: discord.Interaction) -> None:
        if not await allowed(interaction):
            return
        file = discord.File(io.BytesIO(board.png), filename="board.png")
        await interaction.response.send_message(file=file, ephemeral=True)

    @tree.command(name="refresh", description="Force a re-render")
    async def refresh(interaction: discord.Interaction) -> None:
        if not await allowed(interaction):
            return
        board.refresh(force=True)
        await interaction.response.send_message(f"Re-rendered · `{board.hash}`", ephemeral=True)

    @tree.command(name="clear", description="Take tasks off the board (archived, never deleted)")
    @app_commands.describe(scope="What to clear")
    @app_commands.choices(
        scope=[
            app_commands.Choice(name="completed only", value="done"),
            app_commands.Choice(name="everything", value="all"),
        ]
    )
    async def clear(interaction: discord.Interaction, scope: app_commands.Choice[str]) -> None:
        if not await allowed(interaction):
            return
        n = store.clear(scope.value)
        board.refresh()
        left = len(store.board())

        # A bare "0" reads as a failure. Say why it was zero, so a second run
        # can't be mistaken for a broken one.
        if n == 0:
            body = f"Nothing to clear — no {scope.name} on the board."
        else:
            body = (
                f"Cleared **{n}** task{'' if n == 1 else 's'} ({scope.name}) · "
                f"**{left}** left.\n"
                f"-# Archived, not deleted — stats are unaffected."
            )
        await interaction.response.send_message(body, ephemeral=True)

    @tree.command(name="stats", description="How much you're actually getting done")
    @app_commands.describe(period="Time window")
    @app_commands.choices(
        period=[
            app_commands.Choice(name="today", value="today"),
            app_commands.Choice(name="last 7 days", value="week"),
            app_commands.Choice(name="this month", value="month"),
        ]
    )
    async def stats(
        interaction: discord.Interaction, period: app_commands.Choice[str] | None = None
    ) -> None:
        if not await allowed(interaction):
            return
        today = date.today()
        choice = period.value if period else "today"

        if choice == "today":
            s = store.stats_day(today.isoformat())
            body = (
                f"**Today**\n"
                f"created **{s['created']}** · completed **{s['completed']}**\n"
                f"carried in **{s['carried_in']}** · still open **{s['open_at_eod']}**"
            )
        else:
            start = today.replace(day=1) if choice == "month" else today - timedelta(days=6)
            r = store.stats_range(start.isoformat(), today.isoformat())
            label = "This month" if choice == "month" else "Last 7 days"
            spark = " ".join(
                f"{d['date'][-2:]}:{d['completed']}" for d in r["days"][-14:]
            )
            body = (
                f"**{label}** ({r['start']} → {r['end']})\n"
                f"created **{r['created']}** · completed **{r['completed']}** · "
                f"rate **{r['completion_rate']}%**\n"
                f"best day **{r['best_day'] or '—'}**\n"
                f"-# done per day — {spark}"
            )
        await interaction.response.send_message(body, ephemeral=True)

    @tree.command(name="restart", description="Bounce the server process")
    async def restart(interaction: discord.Interaction) -> None:
        if not await allowed(interaction):
            return
        # Under launchd/systemd the parent is init, and a clean exit gets revived.
        # Run from a terminal there's nothing to bring it back, so refuse rather
        # than strand the board with no Discord path to restart it.
        if os.getppid() != 1:
            await interaction.response.send_message(
                "Not running under a supervisor — exiting would leave nothing to "
                "restart me. Use `make run` locally, or finish phase 6 first.",
                ephemeral=True,
            )
            return
        await interaction.response.send_message("Restarting…", ephemeral=True)
        log.info("restart requested via Discord")
        sys.exit(0)
