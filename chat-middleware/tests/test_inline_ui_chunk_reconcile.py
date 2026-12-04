import unittest

from services.inline_ui import InlineUIStream

INITIAL = """<a2ui>
surface("moments")
$/mode = "brief"
body = Column([Text("First",id="title")])
root = Card(body)
</a2ui>"""
UPDATE = """<a2ui>
surface("moments")
$/mode = "full"
body = Column([Row([Text("Writer",id="handle"), Text("Private",id="stamp")])])
</a2ui>"""
ERROR_MARKER = "〔此交互卡未能显示〕"


def stream_chunks(stream, text, size):
    events = []
    for start in range(0, len(text), size):
        events.extend(stream.feed(text[start : start + size], 0))
    return events


class InlineUIChunkReconcileTests(unittest.TestCase):
    def test_valid_body_replacement_is_chunk_invariant(self):
        reply = "开场 " + INITIAL + UPDATE + " 完。"
        for size in (len(reply), 1, 7, 41):
            with self.subTest(chunk_size=size):
                stream = InlineUIStream()
                events = stream_chunks(stream, reply, size) + stream.finish(0)
                self.assertEqual(
                    "".join(v for k, v in events if k == "text"), "开场 〔First〕 完。"
                )
                (card,) = stream.cards
                self.assertEqual([v for k, v in events if k == "card"][-1], card)
                self.assertEqual(card["state"], {"mode": "full"})
                self.assertEqual(card["offset"], len("开场 ".encode()))
                nodes = {node["id"]: node for node in card["components"]}
                self.assertEqual(nodes["root"]["child"], "body")
                (row_id,) = nodes["body"]["children"]
                self.assertEqual(nodes[row_id]["children"], ["handle", "stamp"])
                self.assertEqual(
                    [nodes[k]["text"] for k in ("handle", "stamp")],
                    ["Writer", "Private"],
                )
                self.assertEqual(
                    set(nodes), {"root", "body", row_id, "handle", "stamp", "title"}
                )

    def test_update_is_visible_before_the_closing_tag_arrives(self):
        stream = InlineUIStream()
        stream.feed(INITIAL, 0)
        before_close = stream_chunks(stream, UPDATE.removesuffix("</a2ui>"), 1)
        live_cards = [card for kind, card in before_close if kind == "card"]
        self.assertTrue(live_cards)
        nodes = {node["id"]: node for node in live_cards[-1]["components"]}
        body = nodes[nodes["root"]["child"]]
        row = nodes[body["children"][0]]
        self.assertEqual(nodes[row["children"][0]]["text"], "Writer")

    def test_dangling_reference_reports_error_and_accepts_later_update(self):
        invalid = """<a2ui>
surface("moments")
body = Column([Text("Unfinished",id="new_title"), missing_child])
</a2ui>"""
        recovered = """<a2ui>
surface("moments")
body = Text("Recovered")
</a2ui>"""
        reply = INITIAL + invalid + " 继续。" + recovered + " 完。"
        for size in (1, len(reply)):
            with self.subTest(chunk_size=size):
                stream = InlineUIStream()
                events = stream_chunks(stream, reply, size) + stream.finish(0)
                self.assertEqual(
                    "".join(v for k, v in events if k == "text"),
                    "〔First〕" + ERROR_MARKER + " 继续。 完。",
                )
                (card,) = stream.cards
                nodes = {node["id"]: node for node in card["components"]}
                self.assertEqual(nodes["root"]["child"], "body")
                self.assertEqual(nodes["body"]["text"], "Recovered")
