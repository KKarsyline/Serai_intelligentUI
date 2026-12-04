"""One generation endpoint. The host supplies its existing authenticated AI text stream."""

import asyncio
import hashlib
import json
import logging
from contextlib import asynccontextmanager
from dataclasses import dataclass
from uuid import UUID, uuid4
from typing import Literal

from fastapi import Depends, FastAPI, HTTPException, Request, UploadFile
from fastapi.responses import Response, StreamingResponse
from pydantic import BaseModel, ConfigDict, Field

from services import inline_ui as ui, inline_ui_store as cards
from services.chat_history import History
from services.inline_ui_photo import find_photo


class Speech(BaseModel):
    text: str = Field(min_length=1, max_length=4000)
    language: str


class Stop(BaseModel):
    conversation_id: str
    run_id: str | None = None


class Branch(BaseModel):
    conversation_id: str
    target_message_id: str


class CardAction(BaseModel):
    source_message_id: str
    card_id: str
    component_id: str
    name: str
    context: dict = Field(default_factory=dict)
    state_revision: int = Field(ge=0)
    card_revision: int | None = None


class Message(BaseModel):
    role: str
    content: str


class ChatRequest(BaseModel):
    model_config = ConfigDict(extra="allow")
    conversation_id: str | None = None
    operation: Literal["send", "edit", "refresh"] = "send"
    message_id: str | None = None
    expected_leaf_id: str | None = None
    content: str | None = None
    parent_message_id: str | None = None
    client_request_id: UUID = Field(default_factory=uuid4)
    messages: list[Message] = Field(default_factory=list)
    attachment_ids: list[str] = Field(default_factory=list)
    ui_action: CardAction | None = None
    inline_ui_version: int | None = None
    inline_canvas_version: int | None = None
    inline_logic_version: int | None = None
    inline_host_version: int | None = None


class StateEdit(BaseModel):
    conversation_id: str
    base_state_rev: int = Field(ge=0)
    operation_id: UUID
    state: dict


@dataclass
class Turn:
    request: ChatRequest
    messages: list
    attachments: list
    instructions: str
    tools: list
    _guide: ui.GuideDelivery

    async def call_tool(self, name, arguments):
        if name not in {tool["function"]["name"] for tool in self.tools}:
            raise ValueError("Tool unavailable for this turn")
        if name == ui.NAME:
            return self._guide.take()
        return await find_photo(arguments["query"])


def card_error(exc):
    if isinstance(exc, cards.CardConflict):
        return HTTPException(409, {"card": cards.project_card(exc.card)})
    if isinstance(exc, cards.CardNotFound):
        return HTTPException(404, "Card unavailable")
    return HTTPException(422, str(exc))


def create_app(
    stream_text,
    *,
    database,
    authorize,
    resolve_attachments=None,
    upload=None,
    speak=None,
):
    """stream_text(Turn) yields visible strings. authorize(Request, conversation_id) raises on denial."""
    history = History(database)
    tasks = {}

    @asynccontextmanager
    async def lifespan(app):
        await history.open()
        try:
            yield
        finally:
            for task in list(tasks.values()):
                task.cancel()
            await asyncio.gather(*list(tasks.values()), return_exceptions=True)
            await history.close()

    app = FastAPI(lifespan=lifespan, dependencies=[Depends(ui.negotiate_catalog)])
    prefix = "/api/v1"
    log = logging.getLogger(__name__)

    if upload is not None:

        @app.post(prefix + "/upload")
        async def upload_file(request: Request, file: UploadFile):
            return await upload(request, file)

    if speak is not None:

        @app.post(prefix + "/voice/card-speech")
        async def card_speech(request: Request, body: Speech):
            audio = await speak(request, body.text, body.language)
            return Response(content=audio, media_type="audio/mpeg")

    async def produce(run_id, mid, cid, turn, stream, source):
        segments, full_text = [[]], []

        async def record(chunk, finish=False):
            async for event in ui.visible_events(
                stream,
                chunk,
                segments,
                full_text,
                finish=finish,
                storage=history,
                conversation_id=cid,
                source=source,
            ):
                async with history.transaction() as db:
                    if event["event"] == "delta":
                        await db.execute(
                            "UPDATE messages SET content=content||? WHERE id=?",
                            (event["text"], mid),
                        )
                    elif event["event"] == "inline_ui" and not event.get(
                        "source_message_id"
                    ):
                        await cards.checkpoint(db, mid, [event["card"]])
                    await history.append(db, run_id, event)

        terminal = {"event": "done", "assistant_message_id": mid}
        try:
            async for chunk in stream_text(turn):
                await record(chunk)
            await record("", finish=True)
        except asyncio.CancelledError:
            terminal["finish_reason"] = "interrupted"
        except Exception:
            log.exception("Chat stream interrupted")
            terminal = {
                "event": "error",
                "message": "Chat stream interrupted",
                "assistant_message_id": mid,
            }
        finally:
            async with history.transaction() as db:
                await history.append(db, run_id, terminal)
                await db.execute("UPDATE runs SET ended=1 WHERE id=?", (run_id,))

    def subscribe(run_id, cursor, logic):
        async def frames():
            seq = cursor
            while True:
                async with history.transaction() as db:
                    events = await db.execute_fetchall(
                        "SELECT seq,payload FROM events WHERE run_id=? AND seq>? ORDER BY seq LIMIT 128",
                        (run_id, seq),
                    )
                    ended = (
                        await db.execute_fetchall(
                            "SELECT ended FROM runs WHERE id=?", (run_id,)
                        )
                    )[0][0]
                for row in events:
                    seq = row["seq"]
                    payload = cards.event_for_client(json.loads(row["payload"]), logic)
                    payload.update(run_id=run_id, seq=seq)
                    yield f"id: {seq}\ndata: {json.dumps(payload, ensure_ascii=False)}\n\n"
                if not events:
                    if ended:
                        return
                    await asyncio.sleep(0.05)

        return StreamingResponse(
            frames(),
            media_type="text/event-stream",
            headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
        )

    @app.post(prefix + "/chat/interrupt")
    async def interrupt(body: Stop, request: Request):
        await authorize(request, body.conversation_id)
        async with history.transaction() as db:
            rows = await db.execute_fetchall(
                "SELECT id FROM runs WHERE conversation_id=? AND ended=0",
                (body.conversation_id,),
            )
        task = None
        if rows and (body.run_id is None or rows[0][0] == body.run_id):
            task = tasks.get(rows[0][0])
        if task:
            task.cancel()
        return {"ok": True, "interrupted": task is not None}

    @app.post(prefix + "/chat/completions")
    async def chat(body: ChatRequest, request: Request):
        cid = body.conversation_id or "conv_" + str(body.client_request_id)
        await authorize(request, cid)
        logic = cards.card_capability(
            body.inline_logic_version, body.inline_host_version
        )
        rid = str(body.client_request_id)
        digest = hashlib.sha256(
            json.dumps(
                body.model_dump(mode="json", exclude_unset=True), sort_keys=True
            ).encode()
        ).hexdigest()

        async def previous(db):
            rows = await db.execute_fetchall(
                "SELECT id,digest FROM runs WHERE conversation_id=? AND request_id=?",
                (cid, rid),
            )
            if rows and rows[0]["digest"] != digest:
                raise HTTPException(409, "Request id already used with different input")
            return rows[0]["id"] if rows else None

        async with history.transaction() as db:
            run_id = await previous(db)
        if run_id:
            return subscribe(run_id, 0, logic)

        attachment_ids = body.attachment_ids
        rewrite_user = None
        if body.operation != "send":
            if body.ui_action or not body.message_id:
                raise HTTPException(422, "Expected the target message for a rewrite")
            async with history.transaction() as db:
                target = await history.lineage(db, cid, body.message_id)
            if not target:
                raise HTTPException(404, "Rewrite target unavailable")
            if body.operation == "refresh" and target[-1]["role"] == "assistant":
                target.pop()
            if not target or target[-1]["role"] != "user":
                raise HTTPException(422, "Expected a user message")
            rewrite_user = target[-1]
            if (
                "attachment_ids" not in body.model_fields_set
                or body.operation == "refresh"
            ):
                attachment_ids = json.loads(rewrite_user["attachment_ids"])
        attachments = []
        if attachment_ids:
            if resolve_attachments is None:
                raise HTTPException(422, "Attachment resolver required")
            attachments = await resolve_attachments(request, cid, attachment_ids)
            if [item.get("id") for item in attachments] != attachment_ids:
                raise HTTPException(422, "Attachment unavailable")
        source = None
        if body.ui_action:
            try:
                text, source = await cards.action_text(
                    history, cid, body.ui_action, attachments=attachments
                )
            except (
                cards.CardConflict,
                cards.CardNotFound,
                cards.InvalidCardAction,
            ) as exc:
                raise card_error(exc) from exc
        elif body.operation == "refresh":
            text = rewrite_user["content"]
        elif body.operation == "edit" and body.content is not None:
            text = body.content
        elif body.messages and body.messages[-1].role == "user":
            text = body.messages[-1].content
        else:
            raise HTTPException(422, "Expected a user message or card action")

        run_id, uid, mid = (str(uuid4()) for _ in range(3))
        async with history.transaction() as db:
            existing = await previous(db)
            if existing:
                return subscribe(existing, 0, logic)
            if await db.execute_fetchall(
                "SELECT 1 FROM runs WHERE conversation_id=? AND ended=0", (cid,)
            ):
                raise HTTPException(409, "Another reply is running")
            await db.execute("INSERT OR IGNORE INTO channels(id) VALUES(?)", (cid,))
            leaf = (
                await db.execute_fetchall(
                    "SELECT active_leaf_message_id FROM channels WHERE id=?", (cid,)
                )
            )[0][0]
            if body.expected_leaf_id is not None and body.expected_leaf_id != leaf:
                raise HTTPException(409, "Conversation changed")
            if rewrite_user:
                active = await history.lineage(db, cid, leaf)
                if body.message_id not in {msg["id"] for msg in active}:
                    raise HTTPException(409, "Rewrite target outside this branch")
                parent = rewrite_user["parent_message_id"]
            else:
                parent = body.parent_message_id or leaf
            if (
                not leaf
                and not parent
                and body.operation == "send"
                and not body.ui_action
            ):
                for entry in body.messages[:-1]:
                    if entry.role not in {"user", "assistant"}:
                        raise HTTPException(
                            422, "Expected user/assistant conversation history"
                        )
                    original_id = str(uuid4())
                    await db.execute(
                        "INSERT INTO messages(id,conversation_id,channel_id,parent_message_id,role,content) VALUES(?,?,?,?,?,?)",
                        (original_id, cid, cid, parent, entry.role, entry.content),
                    )
                    parent = original_id
            messages = await history.lineage(db, cid, parent)
            if parent and not messages:
                raise HTTPException(404, "Parent message unavailable")
            if body.ui_action:
                if body.ui_action.source_message_id not in {
                    msg["id"] for msg in messages
                }:
                    raise HTTPException(409, "Source card outside this branch")
                try:
                    current = await cards.source_card(
                        db,
                        cid,
                        body.ui_action.source_message_id,
                        body.ui_action.card_id,
                    )
                except cards.CardNotFound as exc:
                    raise card_error(exc) from exc
                version = (
                    "revision"
                    if body.ui_action.name == ui.CANVAS_SUBMIT
                    else "state_revision"
                )
                expected = (
                    body.ui_action.card_revision
                    if version == "revision"
                    else body.ui_action.state_revision
                )
                if current[version] != expected or (
                    source and current["revision"] != source["card"]["revision"]
                ):
                    raise card_error(cards.CardConflict(current))
            if body.operation == "refresh":
                uid = rewrite_user["id"]
            else:
                await db.execute(
                    "INSERT INTO messages(id,conversation_id,channel_id,parent_message_id,role,content,attachment_ids) VALUES(?,?,?,?,'user',?,?)",
                    (uid, cid, cid, parent, text, json.dumps(attachment_ids)),
                )
            await db.execute(
                "INSERT INTO messages(id,conversation_id,channel_id,parent_message_id,role) VALUES(?,?,?,?,'assistant')",
                (mid, cid, cid, uid),
            )
            await db.execute(
                "UPDATE channels SET active_leaf_message_id=? WHERE id=?", (mid, cid)
            )
            await db.execute(
                "INSERT INTO runs(id,conversation_id,request_id,digest,assistant_id) VALUES(?,?,?,?,?)",
                (run_id, cid, rid, digest, mid),
            )
            for kind in ("accepted", "start"):
                await history.append(
                    db,
                    run_id,
                    {"event": kind, "conversation_id": cid, "user_message_id": uid},
                )

        enabled = body.inline_ui_version == 1
        stream = ui.InlineUIStream(run_id, source) if enabled else None
        instructions = ui.TURN_INSTRUCTION if enabled else ""
        catalog = ui.author_catalog(source)
        if enabled and ui.explicit_request(text):
            instructions += "\n" + ui.guide(body.inline_canvas_version, logic, catalog)
        if enabled and source:
            instructions += "\n" + ui.source_hint(source)
        tools = (
            [ui.authoring_tool(body.inline_canvas_version, logic), ui.PHOTO_TOOL]
            if enabled
            else []
        )
        guide = ui.GuideDelivery(
            body.model_copy(update={"inline_logic_version": logic}), instructions
        )
        guide.catalog_id = catalog
        for msg in messages:
            msg["attachment_ids"] = json.loads(msg["attachment_ids"])
        messages.append(
            {"role": "user", "content": text, "attachment_ids": attachment_ids}
        )
        turn = Turn(body, messages, attachments, instructions, tools, guide)
        task = asyncio.create_task(produce(run_id, mid, cid, turn, stream, source))
        tasks[run_id] = task
        task.add_done_callback(lambda finished: tasks.pop(run_id, None))
        return subscribe(run_id, 0, logic)

    @app.patch(prefix + "/chat/messages/{mid}/inline-ui/{card_id}/state")
    async def save_state(mid: str, card_id: str, body: StateEdit, request: Request):
        await authorize(request, body.conversation_id)
        try:
            card = await cards.update_state(
                history,
                body.conversation_id,
                mid,
                card_id,
                body.base_state_rev,
                str(body.operation_id),
                body.state,
            )
        except (cards.CardConflict, cards.CardNotFound, cards.InvalidCardAction) as exc:
            raise card_error(exc) from exc
        return cards.project_card(card)

    @app.get(prefix + "/conversations/{cid}/messages")
    async def read_history(
        cid: str,
        request: Request,
        inline_ui_version: int = 0,
        inline_logic_version: int = 0,
        inline_host_version: int = 0,
        limit: int = 500,
    ):
        await authorize(request, cid)
        async with history.transaction() as db:
            channels = await db.execute_fetchall(
                "SELECT active_leaf_message_id FROM channels WHERE id=?", (cid,)
            )
            messages = (
                await history.lineage(db, cid, channels[0][0]) if channels else []
            )
            messages = messages[-max(1, min(limit, 2000)) :]
            saved = (
                await cards.cards_for_messages(history, [m["id"] for m in messages])
                if inline_ui_version == 1
                else {}
            )
        for msg in messages:
            msg["attachment_ids"] = json.loads(msg["attachment_ids"])
            msg["inline_cards"] = cards.for_client(
                saved.get(msg["id"], []),
                cards.card_capability(inline_logic_version, inline_host_version),
            )
        return {"items": messages}

    @app.post(prefix + "/chat/switch")
    async def switch(
        body: Branch,
        request: Request,
        inline_ui_version: int = 0,
        inline_logic_version: int = 0,
        inline_host_version: int = 0,
    ):
        cid = body.conversation_id
        await authorize(request, cid)
        async with history.transaction() as db:
            if await db.execute_fetchall(
                "SELECT 1 FROM runs WHERE conversation_id=? AND ended=0", (cid,)
            ):
                raise HTTPException(409, "Another reply is running")
            if not await history.lineage(db, cid, body.target_message_id):
                raise HTTPException(404, "Message unavailable")
            await db.execute(
                "UPDATE channels SET active_leaf_message_id=? WHERE id=?",
                (body.target_message_id, cid),
            )
        result = await read_history(
            cid, request, inline_ui_version, inline_logic_version, inline_host_version
        )
        return {**result, "ok": True, "active_leaf_message_id": body.target_message_id}

    async def run_snapshots(cid, run_id, active, logic):
        async with history.transaction() as db:
            runs = await db.execute_fetchall(
                "SELECT r.*,m.content,m.parent_message_id FROM runs r JOIN messages m ON m.id=r.assistant_id "
                "WHERE r.conversation_id=? AND (? IS NULL OR r.id=?) AND (?=0 OR r.ended=0) ORDER BY r.rowid DESC",
                (cid, run_id, run_id, int(active)),
            )
            result = []
            for row in runs:
                latest = (
                    await db.execute_fetchall(
                        "SELECT seq,payload FROM events WHERE run_id=? ORDER BY seq DESC LIMIT 1",
                        (row["id"],),
                    )
                )[0]
                event = json.loads(latest["payload"])
                status = "running"
                if row["ended"]:
                    status = (
                        "failed"
                        if event["event"] == "error"
                        else event.get("finish_reason", "completed")
                    )
                saved = await cards.cards_for_messages(history, [row["assistant_id"]])
                updates = {}
                for entry in await db.execute_fetchall(
                    "SELECT payload FROM events WHERE run_id=? AND json_extract(payload,'$.source_message_id') IS NOT NULL ORDER BY seq",
                    (row["id"],),
                ):
                    update = json.loads(entry[0])
                    updates[(update["source_message_id"], update["card"]["id"])] = (
                        update
                    )
                result.append(
                    cards.event_for_client(
                        {
                            "event": "run_snapshot",
                            "run_id": row["id"],
                            "conversation_id": cid,
                            "user_message_id": row["parent_message_id"],
                            "assistant_message_id": row["assistant_id"],
                            "status": status,
                            "seq": latest["seq"],
                            "content": row["content"],
                            "inline_text_segments": [row["content"]],
                            "inline_cards": saved.get(row["assistant_id"], []),
                            "inline_source_updates": list(updates.values()),
                        },
                        logic,
                    )
                )
            return result

    @app.get(prefix + "/conversations/{cid}/runs")
    async def list_runs(
        cid: str,
        request: Request,
        active: bool = False,
        inline_logic_version: int = 0,
        inline_host_version: int = 0,
    ):
        await authorize(request, cid)
        return {
            "runs": await run_snapshots(
                cid,
                None,
                active,
                cards.card_capability(inline_logic_version, inline_host_version),
            )
        }

    async def authorize_run(request, run_id):
        async with history.transaction() as db:
            rows = await db.execute_fetchall(
                "SELECT conversation_id FROM runs WHERE id=?", (run_id,)
            )
        if not rows:
            raise HTTPException(404, "Run unavailable")
        cid = rows[0][0]
        await authorize(request, cid)
        return cid

    @app.get(prefix + "/chat/runs/{run_id}")
    async def snapshot(
        run_id: str,
        request: Request,
        inline_logic_version: int = 0,
        inline_host_version: int = 0,
    ):
        cid = await authorize_run(request, run_id)
        return (
            await run_snapshots(
                cid,
                run_id,
                False,
                cards.card_capability(inline_logic_version, inline_host_version),
            )
        )[0]

    @app.get(prefix + "/chat/runs/{run_id}/events")
    async def resume(
        run_id: str,
        request: Request,
        after_seq: int = 0,
        inline_logic_version: int = 0,
        inline_host_version: int = 0,
    ):
        await authorize_run(request, run_id)
        return subscribe(
            run_id,
            max(0, after_seq),
            cards.card_capability(inline_logic_version, inline_host_version),
        )

    return app
