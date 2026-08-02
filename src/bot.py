"""Discord gateway client. Turns messages and reactions into task state."""

from __future__ import annotations

import logging
from collections.abc import Callable

import discord
from discord import app_commands

from . import config
from .db import Store

log = logging.getLogger("todo.bot")

LAST_SEEN = "last_seen_message_id"


def _intents() -> discord.Intents:
    """Only what we use. Fewer intents means less cached and less memory."""
    intents = discord.Intents.none()
    intents.guilds = True
    intents.guild_messages = True
    intents.guild_reactions = True
    intents.message_content = True
    return intents


class TodoBot(discord.Client):
    def __init__(self, store: Store, board=None, on_change: Callable[[], None] | None = None):
        super().__init__(
            intents=_intents(),
            chunk_guilds_at_startup=False,
            member_cache_flags=discord.MemberCacheFlags.none(),
        )
        self.store = store
        self.board = board
        self.on_change = on_change or (board.refresh if board else (lambda: None))
        self.tree = app_commands.CommandTree(self)
        self.owner_id: int | None = None
        self._warned_empty = False
        self._commands_ready = False

    # -- helpers -------------------------------------------------------------

    def _ours(self, message_id_channel: int) -> bool:
        return message_id_channel == config.CHANNEL_ID

    def _changed(self) -> None:
        self.on_change()

    def _is_self(self, user_id: int | None) -> bool:
        return self.user is not None and user_id == self.user.id

    def _record(self, message: discord.Message) -> bool:
        """Store a message as a task. Returns False if it wasn't usable."""
        content = message.content.strip()
        if not content:
            if not self._warned_empty:
                self._warned_empty = True
                log.warning(
                    "Message %s had empty content. If this happens for every message, "
                    "the MESSAGE CONTENT intent is not enabled in the developer portal.",
                    message.id,
                )
            return False
        self.store.upsert(
            message.id, message.channel.id, content, message.created_at.isoformat(timespec="seconds")
        )
        return True

    def _apply_reactions(self, message: discord.Message) -> None:
        """Derive task state from a message's reactions.

        `reaction.me` lets us subtract our own pre-added tick without fetching the
        user list — otherwise reconciliation would cost an API call per reaction.
        """
        done = priority = deleted = False
        for reaction in message.reactions:
            emoji = str(reaction.emoji)
            humans = reaction.count - (1 if reaction.me else 0)
            if emoji == config.DONE and humans > 0:
                done = True
            elif emoji == config.DONE_VIA_KINDLE and reaction.me:
                done = True
            elif emoji == config.PRIORITY and humans > 0:
                priority = True
            elif emoji == config.DELETE and humans > 0:
                deleted = True

        self.store.set_done(message.id, done)
        self.store.set_flag(message.id, "priority", priority)
        self.store.set_flag(message.id, "deleted", deleted)

    async def _ensure_tick(self, message: discord.Message) -> None:
        """Pre-add the tick so completing a task is one tap, not two."""
        if any(str(r.emoji) == config.DONE and r.me for r in message.reactions):
            return
        try:
            await message.add_reaction(config.DONE)
        except discord.HTTPException as exc:
            log.warning("Could not add tick to %s: %s", message.id, exc)

    # -- lifecycle -----------------------------------------------------------

    async def on_ready(self) -> None:
        log.info("Connected as %s", self.user)
        await self.reconcile()
        self._changed()
        await self.setup_commands()

    async def setup_commands(self) -> None:
        """Register and sync slash commands, scoped to the one guild.

        Guild-scoped sync appears immediately; a global sync can take up to an
        hour to propagate, which makes it useless during development.
        """
        if self._commands_ready:
            return
        channel = self.get_channel(config.CHANNEL_ID)
        if channel is None or self.board is None:
            return

        guild = channel.guild
        self.owner_id = config.OWNER_ID or guild.owner_id
        log.info("commands restricted to user %s", self.owner_id)

        from .commands import register

        register(self.tree, self, self.board)
        self.tree.copy_global_to(guild=guild)
        await self.tree.sync(guild=guild)
        self._commands_ready = True
        log.info("synced %s slash command(s) to %s", len(self.tree.get_commands()), guild.name)

    async def reconcile(self) -> None:
        """Replay anything that happened while we were offline.

        Reads *after* the last message we saw rather than a fixed-size window —
        with a window, a long enough downtime silently drops tasks off the front.
        """
        channel = self.get_channel(config.CHANNEL_ID)
        if channel is None:
            log.error(
                "Channel %s not found. Check DISCORD_CHANNEL_ID and that the bot "
                "has been invited to that server.",
                config.CHANNEL_ID,
            )
            return

        last_seen = self.store.meta_get(LAST_SEEN)
        if last_seen:
            kwargs = {"after": discord.Object(id=int(last_seen)), "limit": None, "oldest_first": True}
        else:
            kwargs = {"limit": config.BACKFILL_LIMIT, "oldest_first": True}
            log.info("First run — backfilling up to %s messages", config.BACKFILL_LIMIT)

        seen = 0
        newest = int(last_seen) if last_seen else 0
        async for message in channel.history(**kwargs):
            newest = max(newest, message.id)
            if self._is_self(message.author.id):
                continue
            if not self._record(message):
                continue
            self._apply_reactions(message)
            await self._ensure_tick(message)
            seen += 1

        if newest:
            self.store.meta_set(LAST_SEEN, newest)
        log.info("Reconciled %s message(s)", seen)

    # -- events --------------------------------------------------------------

    async def on_message(self, message: discord.Message) -> None:
        if not self._ours(message.channel.id):
            return
        # Filter our own messages by id, not `author.bot` — webhook posts from
        # Raycast and Shortcuts also arrive with bot=True and must get through.
        if self._is_self(message.author.id):
            return
        if not self._record(message):
            return
        await self._ensure_tick(message)
        self.store.meta_set(LAST_SEEN, message.id)
        self._changed()

    async def on_raw_reaction_add(self, payload: discord.RawReactionActionEvent) -> None:
        await self._reaction(payload, added=True)

    async def on_raw_reaction_remove(self, payload: discord.RawReactionActionEvent) -> None:
        await self._reaction(payload, added=False)

    async def _reaction(self, payload: discord.RawReactionActionEvent, added: bool) -> None:
        if not self._ours(payload.channel_id):
            return
        if self._is_self(payload.user_id):
            return
        if self.store.get(payload.message_id) is None:
            return

        emoji = str(payload.emoji)
        if emoji == config.DONE:
            self.store.set_done(payload.message_id, added)
        elif emoji == config.PRIORITY:
            self.store.set_flag(payload.message_id, "priority", added)
        elif emoji == config.DELETE:
            self.store.set_flag(payload.message_id, "deleted", added)
        else:
            return
        self._changed()

    async def on_raw_message_edit(self, payload: discord.RawMessageUpdateEvent) -> None:
        if not self._ours(payload.channel_id):
            return
        content = (payload.data or {}).get("content", "").strip()
        existing = self.store.get(payload.message_id)
        if not content or existing is None:
            return
        self.store.upsert(
            payload.message_id, payload.channel_id, content, existing["created_at"]
        )
        self._changed()

    async def on_raw_message_delete(self, payload: discord.RawMessageDeleteEvent) -> None:
        if not self._ours(payload.channel_id):
            return
        if self.store.get(payload.message_id) is None:
            return
        self.store.set_flag(payload.message_id, "deleted", True)
        self._changed()

    # -- called by the Kindle endpoint (phase 2) -----------------------------

    async def set_done_from_device(self, message_id: int, done: bool) -> tuple[bool, str | None]:
        """Toggle a task from the Kindle and mirror it into Discord.

        Returns (ok, warning). A warning means the local state changed but
        Discord didn't fully agree — worth surfacing, because reconciliation
        would otherwise silently undo it on the next restart.
        """
        if self.store.get(message_id) is None:
            return False, None
        self.store.set_done(message_id, done)
        self._changed()

        channel = self.get_channel(config.CHANNEL_ID)
        if channel is None:
            self.store.outbox_add(message_id, "done" if done else "undone")
            return True, "channel unavailable"

        try:
            message = await channel.fetch_message(message_id)
        except discord.HTTPException as exc:
            log.warning("Set %s done=%s locally; fetch failed: %s", message_id, done, exc)
            self.store.outbox_add(message_id, "done" if done else "undone")
            return True, "could not reach Discord"

        if done:
            # We can't edit someone else's message, so device-side completion
            # shows as a second, distinct tick rather than matching the one you'd
            # add by hand in Discord.
            try:
                await message.add_reaction(config.DONE_VIA_KINDLE)
            except discord.HTTPException as exc:
                log.warning("Could not tick %s in Discord: %s", message_id, exc)
                return True, "could not tick in Discord"
            return True, None

        # Un-completing has to clear every tick, including ones other people
        # added. Removing someone else's reaction needs Manage Messages.
        warning = None
        for reaction in message.reactions:
            if str(reaction.emoji) not in (config.DONE, config.DONE_VIA_KINDLE):
                continue
            try:
                async for user in reaction.users():
                    if user.id == self.user.id and str(reaction.emoji) == config.DONE:
                        continue  # keep our pre-added tick as the tap target
                    await message.remove_reaction(reaction.emoji, user)
            except discord.Forbidden:
                warning = "needs Manage Messages to untick in Discord"
                log.warning("Missing Manage Messages; %s stays ticked in Discord", message_id)
            except discord.HTTPException as exc:
                warning = "partial Discord update"
                log.warning("Could not untick %s: %s", message_id, exc)
        return True, warning
