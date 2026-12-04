from copy import deepcopy

import pytest

from services import inline_ui as ui
from services import inline_ui_store as store


def compile_card(source):
    stream = ui.InlineUIStream(catalog_id=ui.SERAI_CATALOG_ID)
    events = []
    for i in range(0, len(source), 7):
        events.extend(stream.feed(source[i:i + 7], 0))
    events.extend(stream.finish(0))
    assert not any(kind == "text" and "未能显示" in text for kind, text in events)
    return stream.cards[0]


@pytest.mark.parametrize("catalog", [ui.SERAI_CATALOG_ID, ui.SERAI_CATALOG_V1, None])
def test_bound_wide_table_survives_live_history_and_followup(catalog):
    source = '''<a2ui>
surface("week")
stats_cell=Text("Existing name")
stats=Table(header=["Category","Time","Share"],rows=$/derived/rows)
root=Column([stats_cell,stats])
</a2ui>'''
    card = compile_card(source)
    original = deepcopy(card)
    token = ui.client_catalog.set(catalog)
    try:
        live = store.event_for_client({"event": "inline_ui", "card": card}, 2)["card"]
        assert live == store.for_client([card], 2)[0]
        snapshot = store.event_for_client({"inline_cards": [card], "inline_source_updates": [{"card": card}]}, 2)
        assert snapshot["inline_cards"][0] == live == snapshot["inline_source_updates"][0]["card"]
    finally:
        ui.client_catalog.reset(token)
    nodes = {n["id"]: n for n in live["components"]}
    assert len(nodes) == len(live["components"])
    header, body = (nodes[key] for key in nodes["stats"]["children"])
    assert [nodes[key]["text"] for key in header["children"]] == ["Category", "Time", "Share"]
    assert body["children"]["path"] == "/derived/rows"
    row = nodes[body["children"]["componentId"]]
    assert row["children"]["path"] == "."
    assert nodes[row["children"]["componentId"]]["text"] == {"@path": "."}
    assert card == original
    assert next(n for n in card["components"] if n["id"] == "stats")["component"] == "Table"


def test_literal_rows_with_more_cells_than_headers_and_two_column_native_table():
    card = compile_card('''<a2ui>
surface("week")
wide=Table(header=["Name","Time"],rows=[["Essay","60","30%","note"],["Other","10"]])
pair=Table(rows=[["Version","1.0"]])
root=Column([wide,pair])
</a2ui>''')
    token = ui.client_catalog.set(ui.SERAI_CATALOG_ID)
    try:
        nodes = {n["id"]: n for n in store.project_card(card)["components"]}
    finally:
        ui.client_catalog.reset(token)
    assert nodes["pair"]["component"] == "Table"
    assert [[nodes[key]["text"] for key in nodes[row]["children"]]
            for row in nodes["wide"]["children"]] == [["Name","Time"],["Essay","60","30%","note"],["Other","10"]]


@pytest.mark.parametrize("width", [1, 3, 5, 12, 41])
def test_native_table_preserves_all_literal_cells_without_headers(width):
    import json
    rows = [[str(i) for i in range(width)], ["tail"], []]
    card = compile_card('<a2ui>\nsurface("other")\nroot=Table(rows=' + json.dumps(rows) + ')\n</a2ui>')
    target = ui.client_catalog.set(ui.SERAI_CATALOG_ID)
    matrix = ui.native_table_matrix.set(True)
    try:
        result = store.project_card(card)
        assert result is card
        assert next(n for n in result["components"] if n["id"] == "root")["rows"] == rows
    finally:
        ui.native_table_matrix.reset(matrix)
        ui.client_catalog.reset(target)


@pytest.mark.parametrize("sender", [None, ui.SERAI_CATALOG_V1, ui.SERAI_CATALOG_ID])
def test_each_sender_can_author_a_wide_table_for_older_readers(sender):
    token = ui.client_catalog.set(sender)
    try:
        stream = ui.InlineUIStream()
        events = stream.feed('<a2ui>\nsurface("page")\nroot=Table(rows=[["a","b","c","d","e"]])\n</a2ui>', 0) + stream.finish(0)
        assert not any(k == "text" and "未能显示" in v for k, v in events)
        projected = store.project_card(stream.cards[0])
        nodes = projected["components"]
        assert [n["text"] for n in nodes if n["component"] == "Text"] == list("abcde")
        assert not any(n["component"] == "Table" for n in nodes)
        if sender != ui.SERAI_CATALOG_ID:
            from a2ui.core.basic_catalog import BasicCatalog
            basic = BasicCatalog("1.0")
            for node in nodes:
                properties = basic.components[node["component"]].schema["properties"]
                assert set(node) <= set(properties)
    finally:
        ui.client_catalog.reset(token)
