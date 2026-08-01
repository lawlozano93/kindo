"""SQLite mirror of the Discord channel.

Discord is the source of truth; this is the queryable copy the renderer reads.
Plain sqlite3 rather than aiosqlite on purpose — every query here is sub-millisecond
at this scale, so blocking the event loop is cheaper than another dependency.
"""

from __future__ import annotations

import sqlite3
from datetime import datetime, timezone
from pathlib import Path

SCHEMA = """
CREATE TABLE IF NOT EXISTS tasks (
  message_id   INTEGER PRIMARY KEY,
  channel_id   INTEGER NOT NULL,
  content      TEXT    NOT NULL,
  done         INTEGER NOT NULL DEFAULT 0,
  priority     INTEGER NOT NULL DEFAULT 0,
  deleted      INTEGER NOT NULL DEFAULT 0,
  created_at   TEXT    NOT NULL,
  completed_at TEXT,
  archived_at  TEXT
);

CREATE TABLE IF NOT EXISTS meta (
  key   TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS outbox (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  message_id INTEGER NOT NULL,
  action     TEXT    NOT NULL,
  created_at TEXT    NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_tasks_board ON tasks (deleted, done, priority DESC);
"""


def now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


class Store:
    def __init__(self, path: Path):
        path.parent.mkdir(parents=True, exist_ok=True)
        self.conn = sqlite3.connect(path, check_same_thread=False)
        self.conn.row_factory = sqlite3.Row
        self.conn.execute("PRAGMA journal_mode=WAL")
        self.conn.executescript(SCHEMA)
        self._migrate()
        self.conn.commit()

    def _migrate(self) -> None:
        """Add columns to databases created by an earlier version."""
        have = {r["name"] for r in self.conn.execute("PRAGMA table_info(tasks)")}
        for column, ddl in (("archived_at", "TEXT"),):
            if column not in have:
                self.conn.execute(f"ALTER TABLE tasks ADD COLUMN {column} {ddl}")

    def close(self) -> None:
        self.conn.close()

    # -- tasks ---------------------------------------------------------------

    def upsert(self, message_id: int, channel_id: int, content: str, created_at: str) -> None:
        """Insert a task, or update its text if we've seen it before.

        Deliberately does not touch done/priority/deleted — those are owned by
        reactions, and an edit shouldn't silently un-complete something.
        """
        self.conn.execute(
            """
            INSERT INTO tasks (message_id, channel_id, content, created_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(message_id) DO UPDATE SET content = excluded.content
            """,
            (message_id, channel_id, content, created_at),
        )
        self.conn.commit()

    def set_done(self, message_id: int, done: bool) -> None:
        self.conn.execute(
            "UPDATE tasks SET done = ?, completed_at = ? WHERE message_id = ?",
            (int(done), now() if done else None, message_id),
        )
        self.conn.commit()

    def set_flag(self, message_id: int, column: str, value: bool) -> None:
        if column not in ("priority", "deleted"):
            raise ValueError(f"refusing to set unknown column {column!r}")
        self.conn.execute(
            f"UPDATE tasks SET {column} = ? WHERE message_id = ?", (int(value), message_id)
        )
        self.conn.commit()

    def get(self, message_id: int) -> sqlite3.Row | None:
        cur = self.conn.execute("SELECT * FROM tasks WHERE message_id = ?", (message_id,))
        return cur.fetchone()

    def board(self, done_within_hours: int = 24) -> list[sqlite3.Row]:
        """Tasks for the board: all open, plus recently completed.

        Priority first, then oldest first — the thing you've been avoiding longest
        sits at the top.
        """
        cur = self.conn.execute(
            """
            SELECT *, CAST(julianday('now') - julianday(created_at) AS INTEGER) AS age_days
            FROM tasks
            WHERE deleted = 0
              AND archived_at IS NULL
              -- julianday(), not a string compare: completed_at is ISO8601 with a
              -- 'T' and an offset, datetime('now') is neither, so comparing them
              -- as text silently readmits long-finished tasks to the board.
              AND (done = 0 OR julianday(completed_at) > julianday('now', ?))
            ORDER BY done ASC, priority DESC, message_id ASC
            """,
            (f"-{done_within_hours} hours",),
        )
        return cur.fetchall()

    def clear(self, scope: str = "all") -> int:
        """Take tasks off the board without destroying them.

        Archiving rather than deleting is what keeps stats retroactively correct —
        a deleted task would silently rewrite history for every day it was alive.
        """
        where = "deleted = 0 AND archived_at IS NULL"
        if scope == "done":
            where += " AND done = 1"
        elif scope != "all":
            raise ValueError(f"unknown clear scope {scope!r}")

        cur = self.conn.execute(f"UPDATE tasks SET archived_at = ? WHERE {where}", (now(),))
        self.conn.commit()
        return cur.rowcount

    def counts(self) -> tuple[int, int]:
        cur = self.conn.execute(
            "SELECT SUM(done = 0) AS open, SUM(done = 1) AS done FROM tasks WHERE deleted = 0"
        )
        row = cur.fetchone()
        return (row["open"] or 0, row["done"] or 0)

    # -- stats ---------------------------------------------------------------

    # Every figure below is derived from created_at / completed_at rather than
    # recorded nightly. That means stats are retroactively correct — you can ask
    # about any past day even though nothing was measuring at the time — and no
    # data is lost when the server happens to be off at midnight.
    #
    # Days are bucketed in local time, since "what did I get done today" means
    # your day, not UTC's.

    def stats_day(self, day: str) -> dict[str, int]:
        """Counts for a single YYYY-MM-DD (local time)."""
        q = self.conn.execute(
            """
            SELECT
              SUM(date(created_at, 'localtime') = :d)                       AS created,
              SUM(done = 1 AND date(completed_at, 'localtime') = :d)        AS completed,
              SUM(date(created_at, 'localtime') <= :d
                  AND (completed_at IS NULL OR date(completed_at,'localtime') > :d)
                  AND (archived_at  IS NULL OR date(archived_at, 'localtime') > :d)) AS open_at_eod,
              SUM(date(created_at, 'localtime') < :d
                  AND (completed_at IS NULL OR date(completed_at,'localtime') >= :d)
                  AND (archived_at  IS NULL OR date(archived_at, 'localtime') >= :d)) AS carried_in
            FROM tasks WHERE deleted = 0
            """,
            {"d": day},
        ).fetchone()
        return {k: (q[k] or 0) for k in ("created", "completed", "open_at_eod", "carried_in")}

    def stats_range(self, start: str, end: str) -> dict:
        """Per-day rows plus totals for an inclusive YYYY-MM-DD range."""
        from datetime import date, timedelta

        d0 = date.fromisoformat(start)
        d1 = date.fromisoformat(end)
        days = []
        while d0 <= d1:
            row = self.stats_day(d0.isoformat())
            row["date"] = d0.isoformat()
            days.append(row)
            d0 += timedelta(days=1)

        created = sum(d["created"] for d in days)
        completed = sum(d["completed"] for d in days)
        return {
            "start": start,
            "end": end,
            "days": days,
            "created": created,
            "completed": completed,
            "completion_rate": round(completed / created * 100) if created else 0,
            "best_day": max(days, key=lambda d: d["completed"])["date"] if days else None,
        }

    # -- meta ----------------------------------------------------------------

    def meta_get(self, key: str) -> str | None:
        cur = self.conn.execute("SELECT value FROM meta WHERE key = ?", (key,))
        row = cur.fetchone()
        return row["value"] if row else None

    def meta_set(self, key: str, value: str) -> None:
        self.conn.execute(
            "INSERT INTO meta (key, value) VALUES (?, ?) "
            "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            (key, str(value)),
        )
        self.conn.commit()

    # -- outbox --------------------------------------------------------------

    def outbox_add(self, message_id: int, action: str) -> None:
        self.conn.execute(
            "INSERT INTO outbox (message_id, action, created_at) VALUES (?, ?, ?)",
            (message_id, action, now()),
        )
        self.conn.commit()

    def outbox_pending(self) -> list[sqlite3.Row]:
        return self.conn.execute("SELECT * FROM outbox ORDER BY id").fetchall()

    def outbox_clear(self, row_id: int) -> None:
        self.conn.execute("DELETE FROM outbox WHERE id = ?", (row_id,))
        self.conn.commit()
