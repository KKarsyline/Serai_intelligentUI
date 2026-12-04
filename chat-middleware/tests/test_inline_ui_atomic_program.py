import pytest
from services.inline_ui import InlineUIStream

HEAD = '<a2ui>\nsurface("voice")\ntitle = Text("Voice card")\nbody = Column([title])\nroot = Card(body)\n</a2ui>'
SOURCE = '({derive(s){return {answer:s.word}},actions:{flip(s){return {back:!s.back}}}})'

def texts(events, node_id):
    return [node["text"] for kind, card in events if kind in ("card", "source_card")
            for node in card["components"] if node["id"] == node_id]

@pytest.mark.parametrize("step", [1, 3, 13, 500])
def test_program_literal_is_published_whole_while_prose_and_labels_stream(step):
    s = InlineUIStream("test")
    result = s.feed("before" + HEAD, 0)
    assert texts(result, "title")[-1] == "Voice card"
    s.feed('<a2ui>\nsurface("voice")\n  serai_logic  = Text( "',0)
    for i in range(0,len(SOURCE),step):
        assert not texts(s.feed(SOURCE[i:i+step],0),"serai_logic")
    committed = s.feed('")\n',0)
    assert texts(committed,"serai_logic") == [SOURCE]
    result = s.feed('title = Text("Next',0)
    assert texts(result,"title")[-1] == "Next"
    result = s.feed(' word")\nbody = Column([title,serai_logic])\n</a2ui>after',0) + s.finish(0)
    nodes = {n["id"]:n for n in s.cards[0]["components"]}
    assert nodes["title"]["text"] == "Next word"
    assert nodes["serai_logic"]["text"] == SOURCE
    assert "after" == "".join(v for k,v in result if k == "text")

def test_replacing_rule_retains_last_complete_definition():
    s = InlineUIStream()
    s.feed(HEAD,0)
    s.feed('<a2ui>\nsurface("voice")\nserai_logic = Text("old")\nbody = Column([title,serai_logic])\n</a2ui>',0)
    events = s.feed('<a2ui>\nsurface("voice")\nserai_logic = Text("repl',0)
    assert not texts(events,"serai_logic")
    assert next(n['text'] for n in s.cards[0]['components'] if n['id']=='serai_logic')=='old'
    events = s.feed('acement")</a2ui>',0)+s.finish(0)
    assert texts(events,"serai_logic")[-1]=='replacement'
