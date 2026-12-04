import asyncio
from copy import deepcopy
from types import SimpleNamespace

import httpx
import pytest
from fastapi import Depends, FastAPI
from fastapi.responses import StreamingResponse

from services import inline_ui as ui
from services import inline_ui_store as store

PAGE = '<a2ui>\nsurface("menu")\n$/prices = [["Tea", "8"]]\nroot = Table(rows=$/prices)\n</a2ui>'


def compile_page():
    stream = ui.InlineUIStream(catalog_id=ui.SERAI_CATALOG_ID)
    for offset in range(0, len(PAGE), 9):
        stream.feed(PAGE[offset:offset + 9], 0)
    stream.finish(0)
    return stream.cards[0]


@pytest.mark.asyncio
async def test_capability_survives_streaming_and_isolated_guide_delivery():
    card = compile_page()
    app = FastAPI(dependencies=[Depends(ui.negotiate_catalog)])

    @app.get("/test")
    async def endpoint():
        delivery = ui.GuideDelivery(SimpleNamespace(), "")
        async def response():
            await asyncio.sleep(0)
            projected = store.event_for_client({"event": "inline_ui", "card": card}, 2)["card"]
            yield projected["components"][0]["component"] + str("Table(rows=" in delivery.take())
        return StreamingResponse(response())

    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        old, new = await asyncio.gather(client.get("/test"), client.get("/test", headers={
            "X-Serai-Inline-Catalog": ui.SERAI_CATALOG_ID, "X-Serai-Inline-Table": "2",
        }))
    assert (old.text, new.text) == ("ColumnTrue", "TableTrue")
    assert ui.client_catalog.get() is None


def test_history_replay_and_source_keep_durable_snapshot():
    card = compile_page()
    original = deepcopy(card)
    source = {"source_message_id": "message", "card": card}
    history = store.for_client([card], 2)[0]
    nodes = history["components"]
    lookup = {n["id"]: n for n in nodes}
    root = lookup["root"]
    assert root["children"]["path"] == "/prices"
    row = lookup[root["children"]["componentId"]]
    assert lookup[row["children"]["componentId"]]["text"] == {"@path": "."}
    assert "catalog_id" not in history
    event = store.event_for_client({"inline_cards": [card], "inline_source_updates": [source]}, 2)
    assert event["inline_cards"] == [history]
    assert event["inline_source_updates"][0]["card"] == history
    context = ui.client_catalog.set(ui.SERAI_CATALOG_ID)
    matrix = ui.native_table_matrix.set(True)
    try:
        assert store.for_client([card], 2)[0] is card
        assert ui.InlineUIStream(source=source).catalog_id == ui.SERAI_CATALOG_ID
        prior = {"source_message_id": "old", "card": history}
        assert ui.InlineUIStream(source=prior).catalog_id is None
        assert "SF Symbols" not in ui.GuideDelivery(SimpleNamespace(_inline_source=prior), "").take()
    finally:
        ui.native_table_matrix.reset(matrix)
        ui.client_catalog.reset(context)
    assert card == original
