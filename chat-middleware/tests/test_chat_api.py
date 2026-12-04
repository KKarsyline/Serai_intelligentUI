import json
from uuid import uuid4

from fastapi import HTTPException
from fastapi.testclient import TestClient

from api.v1.chat import create_app
from services import inline_ui as ui
from tests.test_inline_ui import OPEN

HEADERS = {"X-Serai-Inline-Catalog": ui.SERAI_CATALOG_ID, "X-Serai-Inline-Table": "2"}
BASE = "/api/v1"
CAPS = dict(
    inline_ui_version=1,
    inline_host_version=1,
    inline_logic_version=1,
    inline_canvas_version=1,
)


def events(response):
    assert response.status_code == 200, response.text
    return [
        json.loads(s[6:]) for s in response.text.splitlines() if s.startswith("data: ")
    ]


def test_chat_through_one_endpoint(tmp_path):
    from fastapi import Request

    async def authorize(request: Request, cid: str):
        if cid != "test":
            raise HTTPException(403, "Denied")

    calls = []

    async def upstream(turn):
        calls.append(turn)
        assert ui.TURN_INSTRUCTION in turn.instructions
        assert {x["function"]["name"] for x in turn.tools} == {ui.NAME, ui.PHOTO_NAME}
        assert "<a2ui>" in await turn.call_tool(ui.NAME, {})
        if turn.messages[-1]["content"].startswith("Share"):
            yield '<a2ui>\nsurface("demo")\nbody = Text("updated")\n</a2ui>'
        else:
            markup = OPEN.replace(
                "root = Card(body)",
                'share = Button(Text("Share"),action=Event("share",{energy:$/energy},userMessage="Share"))\nroot = Column([body,share])',
            )
            for char in "Before " + markup + " after":
                yield char

    db = tmp_path / "chat.db"
    app = create_app(upstream, database=db, authorize=authorize)
    payload = {
        **CAPS,
        "conversation_id": "test",
        "client_request_id": str(uuid4()),
        "messages": [{"role": "user", "content": "hello"}],
    }
    with TestClient(app, headers=HEADERS) as client:
        send = lambda p: client.post(BASE + "/chat/completions", json=p)
        first = events(send(payload))
        assert first[-1]["event"] == "done"
        card = [e["card"] for e in first if e["event"] == "inline_ui"][-1]
        mid = first[-1]["assistant_message_id"]
        replay = events(send(payload))
        assert first == replay and len(calls) == 1
        assert send({**payload, "messages": []}).status_code == 409
        url = BASE + "/chat/runs/" + first[0]["run_id"] + "/events"
        assert (
            events(client.get(url, params={**CAPS, "after_seq": first[-2]["seq"]}))
            == first[-1:]
        )
        history = BASE + "/conversations/test/messages"
        rows = client.get(history, params=CAPS).json()["items"]
        assert rows[-1]["inline_cards"] == [card] and rows[-1]["content"].endswith(
            " after"
        )
        patch = BASE + "/chat/messages/" + mid + "/inline-ui/demo/state"
        edit = {
            "base_state_rev": 0,
            "conversation_id": "test",
            "operation_id": str(uuid4()),
            "state": {"energy": 79},
        }
        assert client.patch(patch, json=edit).json()["state_revision"] == 1
        assert client.patch(patch, json=edit).status_code == 200
        assert (
            client.patch(patch, json={**edit, "operation_id": str(uuid4())}).status_code
            == 409
        )
        act = {
            "source_message_id": mid,
            "card_id": "demo",
            "component_id": "share",
            "name": "share",
            "context": {"energy": 79},
            "state_revision": 1,
        }
        follow = events(send({**CAPS, "conversation_id": "test", "ui_action": act}))
        assert any(e.get("source_message_id") == mid for e in follow)
        assert calls[-1].messages[-1]["content"] == 'Share\n{"energy":79}'
        rows = client.get(history, params=CAPS).json()["items"]
        assert (
            len(rows) == 4 and rows[1]["inline_cards"][0]["revision"] > card["revision"]
        )
        assert (
            events(
                send(
                    {
                        **CAPS,
                        "conversation_id": "test",
                        "operation": "refresh",
                        "message_id": rows[-1]["id"],
                    }
                )
            )[-1]["event"]
            == "done"
        )
        assert (
            events(
                send(
                    {
                        **CAPS,
                        "conversation_id": "test",
                        "operation": "edit",
                        "message_id": rows[0]["id"],
                        "content": "hello again",
                    }
                )
            )[-1]["event"]
            == "done"
        )
        rows = client.get(history, params=CAPS).json()["items"]
        assert len(rows) == 2 and rows[0]["content"] == "hello again"
        assert send({**payload, "conversation_id": "denied"}).status_code == 403
    with TestClient(app, headers=HEADERS) as client:
        assert client.get(history, params=CAPS).json()["items"] == rows


def test_canvas_uses_host_attachment_and_conversation_access(tmp_path):
    seen = []
    supplied = []

    async def authorize(request, cid):
        if request.headers.get("X-Test-User") != "owner":
            raise HTTPException(403, "Denied")

    async def resolve(request, cid, ids):
        supplied.append((cid, ids))
        return [
            {"id": i, "kind": "image", "mime_type": "image/png", "url": "/images/" + i}
            for i in ids
        ]

    async def stream(turn):
        seen.append(turn)
        if turn.attachments:
            yield "Picture received"
        else:
            yield '<a2ui>\nsurface("board")\n$/art = {strokes:[]}\ncanvas = Text("serai:canvas:/art")\nsend = Button(Text("Send"),action=Event("serai_submit_image",{target:"canvas"},userMessage="Send"))\nroot = Column([canvas,send])\n</a2ui>'

    app = create_app(
        stream,
        database=tmp_path / "images.db",
        authorize=authorize,
        resolve_attachments=resolve,
    )
    with TestClient(app, headers={**HEADERS, "X-Test-User": "owner"}) as client:
        base = {"conversation_id": "images", **CAPS}
        send = lambda body: client.post(
            BASE + "/chat/completions", json={**base, **body}
        )
        first = events(send({"messages": [{"role": "user", "content": "board"}]}))
        last = first[-1]
        card = [e["card"] for e in first if e["event"] == "inline_ui"][-1]
        action = dict(
            source_message_id=last["assistant_message_id"],
            card_id="board",
            component_id="send",
            name="serai_submit_image",
            context={"target": "canvas"},
            state_revision=0,
            card_revision=card["revision"],
        )
        assert send({"ui_action": action}).status_code == 422
        assert not supplied
        reply = events(send({"ui_action": action, "attachment_ids": ["image-a"]}))
        assert (
            reply[-1]["event"] == "done"
            and seen[-1].attachments[0]["url"] == "/images/image-a"
        )
        assert supplied == [("images", ["image-a"])]
        run = client.get(BASE + "/chat/runs/" + last["run_id"], params=CAPS).json()
        assert run["inline_cards"][0]["id"] == "board" and run["status"] == "completed"
        url = BASE + "/chat/runs/" + last["run_id"] + "/events"
        assert (
            client.get(url, headers={"X-Test-User": "someone-else"}).status_code == 403
        )


def test_plain_chat_and_host_media_routes(tmp_path):
    async def allow(request, cid):
        return None

    async def upload(request, file):
        assert await file.read() == b"demo"
        return {
            "id": "image-a",
            "kind": "image",
            "mime_type": "image/png",
            "url": "/files/image-a",
        }

    async def speak(request, text, language):
        assert (text, language) == ("hello", "en")
        return b"audio"

    seen = []

    async def text(turn):
        seen.append(turn)
        yield "plain"

    app = create_app(
        text,
        database=tmp_path / "plain.db",
        authorize=allow,
        upload=upload,
        speak=speak,
    )
    with TestClient(app) as client:
        body = {
            "messages": [
                {"role": "user", "content": "first"},
                {"role": "assistant", "content": "earlier reply"},
                {"role": "user", "content": "continue"},
            ]
        }
        first = events(client.post(BASE + "/chat/completions", json=body))
        assert seen[0].instructions == "" and seen[0].tools == []
        assert [m["content"] for m in seen[0].messages] == [
            "first",
            "earlier reply",
            "continue",
        ]
        assert not any(e["event"] == "inline_ui" for e in first)
        cid = first[0]["conversation_id"]
        assert (
            len(
                client.get(BASE + "/conversations/" + cid + "/messages").json()["items"]
            )
            == 4
        )
        assert (
            client.post(
                BASE + "/upload", files={"file": ("demo.png", b"demo", "image/png")}
            ).json()["id"]
            == "image-a"
        )
        assert (
            client.post(
                BASE + "/voice/card-speech", json={"text": "hello", "language": "en"}
            ).content
            == b"audio"
        )
