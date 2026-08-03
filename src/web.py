"""HTTP surface for the Kindle.

Serves both a rendered PNG and raw JSON so the client architecture stays open —
a shell script with fbink today, a KOReader plugin later, same server.
"""

from __future__ import annotations

import errno
import json
import logging
from collections.abc import Awaitable, Callable
from datetime import datetime, timedelta

from aiohttp import web

from . import config
from .db import Store
from .render import content_hash, render, row_map

log = logging.getLogger("todo.web")

LAST_POLL = "last_kindle_poll"
LAST_CHANGE = "last_change"


class Board:
    """Holds the rendered board, re-rendering only when content actually changes.

    Cached per panel size: the Kindle can rotate, and since the device does no
    layout of its own it just asks for whatever geometry it currently has.
    """

    def __init__(self, store: Store):
        self.store = store
        self.hash: str = ""
        self._cache: dict[tuple[int, int, int], bytes] = {}
        self.refresh()

    def refresh(self, force: bool = False) -> bool:
        tasks = self.store.board()
        new_hash = content_hash(tasks)
        if new_hash == self.hash and not force:
            return False

        self.hash = new_hash
        self._cache.clear()
        self.store.meta_set(LAST_CHANGE, datetime.now().strftime("%H:%M"))
        log.info("board changed — %s task(s), hash %s", len(tasks), self.hash)
        return True

    def png_for(self, width: int, height: int, rotate: int = 0) -> bytes:
        """Render lazily per size and rotation, so an unused one costs nothing."""
        key = (width, height, rotate)
        if key not in self._cache:
            self._cache[key] = render(
                self.store.board(),
                width,
                height,
                changed_at=self.store.meta_get(LAST_CHANGE),
                rotate=rotate,
            )
            log.info("rendered %sx%s rot=%s", width, height, rotate)
        return self._cache[key]

    @property
    def png(self) -> bytes:
        return self.png_for(config.BOARD_WIDTH, config.BOARD_HEIGHT)


def build_app(
    board: Board, set_done: Callable[[int, bool], Awaitable[tuple[bool, str | None]]]
) -> web.Application:
    app = web.Application()

    def seen_kindle(request: web.Request) -> None:
        """Record that something fetched the board — surfaced by /status later.

        A Kindle that has silently stopped polling is the likeliest failure in
        this system, and nothing else would reveal it.
        """
        board.store.meta_set(LAST_POLL, datetime.now().isoformat(timespec="seconds"))

    async def get_hash(request: web.Request) -> web.Response:
        seen_kindle(request)
        return web.Response(text=board.hash, content_type="text/plain")

    def rotation(request: web.Request) -> int:
        try:
            r = int(request.query.get("rotate", 0)) % 360
        except ValueError:
            return 0
        return r if r in (0, 90, 180, 270) else 0

    def geometry(request: web.Request) -> tuple[int, int]:
        """Panel size the client is asking for, defaulting to the configured one.

        The device reports its own dimensions so rotation needs no server config
        and no device-side layout — it just asks for the shape it currently has.
        """
        try:
            w = int(request.query.get("w", config.BOARD_WIDTH))
            h = int(request.query.get("h", config.BOARD_HEIGHT))
        except ValueError:
            return config.BOARD_WIDTH, config.BOARD_HEIGHT
        # Bounded so a stray query can't ask us to render something enormous.
        if not (200 <= w <= 4000 and 200 <= h <= 4000):
            return config.BOARD_WIDTH, config.BOARD_HEIGHT
        return w, h

    async def get_png(request: web.Request) -> web.Response:
        seen_kindle(request)
        w, h = geometry(request)
        rot = rotation(request)
        # ETag includes geometry and rotation: the same tasks turned sideways are
        # a different image, and a content-only tag would serve a stale one.
        etag = f"{board.hash}-{w}x{h}r{rot}"
        if request.headers.get("If-None-Match") == etag:
            return web.Response(status=304)
        return web.Response(
            body=board.png_for(w, h, rot),
            content_type="image/png",
            headers={"ETag": etag, "Cache-Control": "no-cache"},
        )

    async def get_tasks(request: web.Request) -> web.Response:
        seen_kindle(request)
        rows = board.store.board()
        payload = [
            {
                "id": str(r["message_id"]),
                "text": r["content"],
                "done": bool(r["done"]),
                "priority": bool(r["priority"]),
            }
            for r in rows
        ]
        return web.Response(
            text=json.dumps({"hash": board.hash, "tasks": payload}, ensure_ascii=False),
            content_type="application/json",
        )

    async def post_complete(request: web.Request) -> web.Response:
        try:
            data = await request.json()
            message_id = int(data["message_id"])
            done = bool(data.get("done", True))
        except (ValueError, KeyError, TypeError, json.JSONDecodeError):
            raise web.HTTPBadRequest(text='expected {"message_id": <int>, "done": <bool>}')

        ok, warning = await set_done(message_id, done)
        if not ok:
            raise web.HTTPNotFound(text="unknown task")
        return web.json_response({"ok": True, "done": done, "hash": board.hash, "warning": warning})

    async def post_clear(request: web.Request) -> web.Response:
        try:
            scope = (await request.json()).get("scope", "all")
        except json.JSONDecodeError:
            scope = "all"
        try:
            n = board.store.clear(scope)
        except ValueError as exc:
            raise web.HTTPBadRequest(text=str(exc))
        board.refresh()
        log.info("cleared %s task(s), scope=%s", n, scope)
        return web.json_response({"cleared": n, "scope": scope, "hash": board.hash})

    async def get_stats(request: web.Request) -> web.Response:
        today = datetime.now().date()
        if month := request.query.get("month"):
            start = datetime.strptime(month, "%Y-%m").date().replace(day=1)
            nxt = (start.replace(day=28) + timedelta(days=4)).replace(day=1)
            end = min(nxt - timedelta(days=1), today)
            return web.json_response(board.store.stats_range(start.isoformat(), end.isoformat()))
        if days := request.query.get("days"):
            start = today - timedelta(days=int(days) - 1)
            return web.json_response(board.store.stats_range(start.isoformat(), today.isoformat()))
        day = request.query.get("day", today.isoformat())
        return web.json_response({"date": day, **board.store.stats_day(day)})

    async def post_refresh(request: web.Request) -> web.Response:
        board.refresh(force=True)
        return web.json_response({"ok": True, "hash": board.hash})

    async def get_rows(request: web.Request) -> web.Response:
        """Row geometry as plain text: `id top bottom done`, one per line.

        Deliberately not JSON — the lean client is a shell script, and awk reads
        this in one line where parsing JSON would need a dependency.
        """
        seen_kindle(request)
        w, h = geometry(request)
        rows = row_map(board.store.board(), w, h, rotation(request))
        body = "".join(f"{r[0]} {r[1]} {r[2]} {r[3]} {r[4]} {r[5]}\n" for r in rows)
        return web.Response(text=body, content_type="text/plain")

    app.router.add_get("/rows.txt", get_rows)
    app.router.add_post("/refresh", post_refresh)
    app.router.add_post("/clear", post_clear)
    app.router.add_get("/stats", get_stats)
    app.router.add_get("/hash", get_hash)
    app.router.add_get("/dash.png", get_png)
    app.router.add_get("/tasks.json", get_tasks)
    app.router.add_post("/complete", post_complete)
    return app


async def serve(app: web.Application) -> web.AppRunner:
    runner = web.AppRunner(app, access_log=None)
    await runner.setup()
    # 0.0.0.0 not 127.0.0.1 — otherwise it works in your browser but the Kindle
    # gets connection refused.
    site = web.TCPSite(runner, config.HOST, config.PORT)
    try:
        await site.start()
    except OSError as exc:
        if exc.errno != errno.EADDRINUSE:
            raise
        await runner.cleanup()
        # Two live instances both react to messages and both write the same
        # SQLite file, so fail loudly rather than letting a second one linger.
        raise SystemExit(
            f"Port {config.PORT} is already in use — an instance is probably "
            f"still running.\n  Stop it with:  make stop\n"
            f"  Or see what has it:  lsof -nP -iTCP:{config.PORT} -sTCP:LISTEN"
        ) from None
    log.info("serving on http://%s:%s", config.HOST, config.PORT)
    return runner
