"""Run the README's reading card against the native demo, using local SQLite."""
import asyncio
import json
import os

import uvicorn
from fastapi import HTTPException

from api.v1.chat import create_app


READING_REPLY = '''今天想一起读哪一段？
<a2ui>
surface("reading")
$/passage = ""
title = Text("一起读")
body = Column([title])
root = Card(body)
</a2ui>
<a2ui>
surface("reading")
field = TextField(label="贴一段原文", value=$/passage, variant="longText")
share = Button(Text("从这里读起"), action=Event("read_together", {passage: $/passage}, userMessage="从这里读起"))
body = Column([title, field, share])
</a2ui>'''


async def authorize(request, conversation_id):
    if conversation_id != "reading-demo" or not request.client or request.client.host not in {"127.0.0.1", "::1"}:
        raise HTTPException(403, "Local reading demo only")


async def stream_text(turn):
    if turn.request.ui_action is None:
        # Two blocks let the native host show the heading before the controls.
        for start in range(0, len(READING_REPLY), 18):
            yield READING_REPLY[start:start + 18]
            await asyncio.sleep(0.03)
        return

    # The gateway has already resolved the event against the stored source card.
    _, _, context = turn.messages[-1]["content"].partition("\n")
    passage = json.loads(context)["passage"]
    yield f"收到你选择的原文：{passage}"


if __name__ == "__main__":
    app = create_app(stream_text, database=os.getenv("READING_DEMO_DB", "reading-demo.sqlite3"),
                     authorize=authorize)
    uvicorn.run(app, host="127.0.0.1", port=8765, proxy_headers=False)
