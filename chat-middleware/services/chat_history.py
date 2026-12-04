"""SQLite reference storage for an application's chat messages, cards and SSE cursor."""

import asyncio
import json
from contextlib import asynccontextmanager

import aiosqlite

from services import inline_ui_store as cards


class History:
    def __init__(self, path):
        self.path = path
        self.lock = asyncio.Lock()

    async def open(self):
        self._conn = await aiosqlite.connect(self.path)
        self._conn.row_factory = aiosqlite.Row
        await self._conn.executescript("""
            PRAGMA foreign_keys=ON;
            CREATE TABLE IF NOT EXISTS channels(
                id TEXT PRIMARY KEY, active_leaf_message_id TEXT);
            CREATE TABLE IF NOT EXISTS messages(
                id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, channel_id TEXT NOT NULL,
                parent_message_id TEXT, role TEXT NOT NULL, content TEXT NOT NULL DEFAULT '',
                attachment_ids TEXT NOT NULL DEFAULT '[]',
                created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ','now')));
            CREATE TABLE IF NOT EXISTS runs(
                id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, request_id TEXT NOT NULL,
                digest TEXT NOT NULL, assistant_id TEXT NOT NULL, ended INTEGER NOT NULL DEFAULT 0,
                UNIQUE(conversation_id, request_id));
            CREATE UNIQUE INDEX IF NOT EXISTS active_chat ON runs(conversation_id) WHERE ended=0;
            CREATE TABLE IF NOT EXISTS events(
                run_id TEXT NOT NULL REFERENCES runs(id), seq INTEGER NOT NULL, payload TEXT NOT NULL,
                PRIMARY KEY(run_id,seq));
        """)
        async with self.transaction() as db:
            await cards.ensure(db)
            for row in await db.execute_fetchall(
                "SELECT id, assistant_id FROM runs WHERE ended=0"
            ):
                await self.append(
                    db,
                    row["id"],
                    {
                        "event": "error",
                        "message": "Chat interrupted",
                        "assistant_message_id": row["assistant_id"],
                    },
                )
                await db.execute("UPDATE runs SET ended=1 WHERE id=?", (row["id"],))

    async def close(self):
        await self._conn.close()

    @asynccontextmanager
    async def transaction(self):
        async with self.lock:
            await self._conn.execute("BEGIN IMMEDIATE")
            try:
                yield self._conn
                await self._conn.commit()
            except BaseException:
                await self._conn.rollback()
                raise

    async def append(self, db, run_id, event):
        await db.execute(
            """INSERT INTO events(run_id,seq,payload)
            SELECT ?,COALESCE(MAX(seq),0)+1,? FROM events WHERE run_id=?""",
            (run_id, json.dumps(event, ensure_ascii=False), run_id),
        )

    async def lineage(self, db, conversation_id, leaf):
        return [
            dict(row)
            for row in await db.execute_fetchall(
                """
            WITH RECURSIVE chain AS (
                SELECT *,0 AS depth FROM messages WHERE id=? AND conversation_id=?
                UNION ALL SELECT m.*,c.depth+1 FROM messages m JOIN chain c
                    ON m.id=c.parent_message_id AND m.conversation_id=c.conversation_id)
            SELECT id,conversation_id,channel_id,parent_message_id,role,content,attachment_ids,created_at
            FROM chain ORDER BY depth DESC""",
                (leaf, conversation_id),
            )
        ]
