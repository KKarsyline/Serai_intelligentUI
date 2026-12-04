import asyncio
import base64
import json
import random
import unittest
from urllib.parse import unquote

from services.inline_ui import GUIDE, InlineUIStream

OPEN = '<a2ui>\nsurface("demo")\n$/energy = 65\nbody = Text("电量")\nroot = Card(body)\n</a2ui>'
UPDATE = '<a2ui>\nsurface("demo")\nbody = Slider(label="电量",min=0,max=100,value=$/energy)\n</a2ui>'


def collect(chunks, stream=None):
    stream = stream or InlineUIStream()
    parts = []
    for chunk in chunks:
        parts.extend(stream.feed(chunk, 0))
    parts.extend(stream.finish(0))
    return "".join(v for k, v in parts if k == "text"), [
        v for k, v in parts if k == "card"
    ]


class InlineUIStreamTests(unittest.TestCase):
    def test_named_cards_are_recognized_as_explicit_requests(self):
        from services.inline_ui import explicit_request
        self.assertTrue(explicit_request("给我做一张夜色花园猫咪卡，你来选自己的配色"))
        self.assertFalse(explicit_request("别给我做一张夜色花园猫咪卡。"))
        self.assertFalse(explicit_request("我的银行卡怎么了？"))

    def test_guide_svg_and_named_style_compile(self):
        start = GUIDE.index('<a2ui>\nsurface("badge")')
        block = GUIDE[start : GUIDE.index("</a2ui>", start) + len("</a2ui>")]
        _, cards = collect(list(block))
        card = cards[-1]
        style = card["state"]["seraiStyle"]
        self.assertEqual(style["background"], "#FFF6EF")
        self.assertEqual(style["accent"], "#A43")
        self.assertEqual(style["border"], "#A4433326")
        image = next(node for node in card["components"] if node["component"] == "Image")
        self.assertEqual(style["nodes"][image["id"]], {"width": 72, "height": 72, "radius": 12})
        prefix, encoded = image["url"].split(",", 1)
        self.assertEqual(prefix, "data:image/svg+xml")
        self.assertIn("fill='#F99'", unquote(encoded))
        self.assertEqual(image["description"], "Peach triangle")

    def test_svg_url_forms_survive_basic_catalog_compilation(self):
        drawing = b'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 2 2"><circle r="1"/></svg>'
        for url in (
            "https://example.org/user-asset.svg",
            "data:image/svg+xml;base64," + base64.b64encode(drawing).decode("ascii"),
        ):
            with self.subTest(url=url):
                source = (
                    '<a2ui>\nsurface("avatar")\n'
                    '$/seraiStyle = {text:"#345",button:"#850",buttonText:"#fff",'
                    'nodes:{picture:{text:"#123",background:"#fff",accent:"#A80",value:"#abc"}}}\n'
                    f'picture = Image({json.dumps(url)})\nroot = Card(picture)\n</a2ui>'
                )
                _, cards = collect([source])
                card = cards[-1]
                image = next(node for node in card["components"] if node["id"] == "picture")
                self.assertEqual(image["url"], url)
                style = card["state"]["seraiStyle"]
                self.assertEqual((style["text"], style["button"], style["buttonText"]), ("#345", "#850", "#fff"))
                self.assertEqual(
                    style["nodes"]["picture"],
                    {"text": "#123", "background": "#fff", "accent": "#A80", "value": "#abc"},
                )

    def test_utf8_anchor_across_boundaries(self):
        source = "🐾 前面 " + OPEN + UPDATE + " 后面。"
        rng = random.Random(42)
        for _ in range(12):
            chunks = []
            pos = 0
            while pos < len(source):
                size = rng.randint(1, 31)
                chunks.append(source[pos : pos + size])
                pos += size
            text, cards = collect(chunks)
            self.assertEqual(text, "🐾 前面 〔电量〕 后面。")
            self.assertEqual(cards[-1]["offset"], len("🐾 前面 ".encode()))
            self.assertEqual(cards[-1]["state"], {"energy": 65})
            self.assertEqual(cards[-1]["components"][0]["component"], "Slider")

    def test_markdown_stays_literal(self):
        for fence in [chr(96), chr(96) * 3, "~~~"]:
            with self.subTest(fence=fence):
                text = fence + "\n" + OPEN + "\n" + fence
                self.assertEqual(collect(list(text)), (text, []))

    def test_unfinished_and_oversize_do_not_drop_following_text(self):
        text, cards = collect(["before ", "<a2ui>\nbad syntax"])
        self.assertTrue(text.startswith("before "))
        self.assertFalse(cards)
        text, _ = collect(
            ["<a2ui>\n# comment\n"]
            + ["# " + ("a" * 4080) + "\n"] * 30
            + ["</a2", "ui> after"]
        )
        self.assertTrue(text.endswith(" after"))
        prose = "Markdown " + chr(96) + "title" + chr(96) + " text " * 50000
        self.assertEqual(collect([prose]), (prose, []))

    def test_existing_surface_updates_keep_identity(self):
        _, cards = collect([OPEN])
        source = {"source_message_id": "m", "card": cards[-1]}
        stream = InlineUIStream("new-run", source)

        async def run():
            return [p async for p in stream.emit(UPDATE, 0, True)]

        updates = [c for k, c in asyncio.run(run()) if k == "source_card"]
        self.assertEqual(updates[-1]["id"], "demo")
        self.assertEqual(updates[-1]["revision"], 2)
        self.assertEqual(stream.cards, [])

    def test_first_text_is_available_before_compilation(self):
        async def run():
            stream = InlineUIStream()
            gen = stream.emit("先说话。" + OPEN, 0)
            self.assertEqual(await anext(gen), ("text", "先说话。"))
            self.assertIsNone(stream._stream)
            self.assertTrue([part async for part in gen])

        asyncio.run(run())
