from services import inline_ui, inline_ui_store

def compile_card(text):
    stream = inline_ui.InlineUIStream()
    for c in text:
        stream.feed(c, 0)
    stream.finish(0)
    card, = stream.cards
    return card

def test_program_guide_is_opt_in_and_compiles():
    for v in (None, 0):
        assert inline_ui.guide(1, v) == inline_ui.guide(1)
        assert inline_ui.authoring_tool(None, v) == inline_ui.API_TOOL
    markup = "<a2ui>" + inline_ui.PROGRAM_GUIDE.split("<a2ui>")[1]
    card = compile_card(markup)
    nodes = {n["id"]:n for n in card["components"]}
    assert "serai_logic" in nodes["root"]["children"]
    assert nodes["serai_logic"]["text"].startswith("({derive(")
    assert nodes["keep"]["action"]["event"]["context"]["result"] == {"@path":"/derived/result"}
    assert not inline_ui_store.for_client([card], None)
    assert inline_ui_store.for_client([card], 1) == [card]
    assert "serai_logic" not in card["summary"]

    event = {"event": "inline_ui", "seq": 5, "card": card}
    old = inline_ui_store.event_for_client(event, None)
    assert old["seq"] == 5 and old["card"]["components"] == [{"id":"root","component":"Text","text":card["summary"]}]
    assert inline_ui_store.event_for_client(event, 1) == event
    snapshot = {"inline_cards":[card], "inline_source_updates":[{"card":card}]}
    assert inline_ui_store.event_for_client(snapshot, None) == {"inline_cards":[], "inline_source_updates":[]}
