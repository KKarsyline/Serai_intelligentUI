"""Compile the ordinary assistant's visible A2UI stream into chat presentation events."""

from __future__ import annotations

import asyncio
from concurrent.futures import ThreadPoolExecutor
from contextvars import ContextVar
from fastapi import Header
import re
import copy
from functools import lru_cache
import json
import os

TURN_INSTRUCTION = 'serai intelligentUI is available for this turn. 获取在这条 serai intelligentUI 回复中生成图形或交互界面的写法。在表达、解释信息、进行教学、值得一起玩的东西时可以主动使用；适合直接聊时直接回复。'

NAME = "prepare_inline_ui"
DESCRIPTION = (
    "获取在这条 serai intelligentUI 回复中生成交互界面的写法。点选能帮 [user name] 表达、拖动能帮助理解，"
    "或想到值得一起玩的东西时可以主动使用；适合直接聊时直接回复。"
)
API_TOOL = {
    "type": "function",
    "function": {
        "name": NAME,
        "description": DESCRIPTION,
        "parameters": {
            "type": "object",
            "properties": {},
            "additionalProperties": False,
        },
    },
}
PHOTO_NAME = "find_card_photo"
PHOTO_TOOL = {"type":"function","function":{
    "name":PHOTO_NAME,
    "description":"Find a real photograph for the current answer or card. Search by subject and return verified HTTPS image URLs with photographer, source and license.",
    "parameters":{"type":"object","properties":{"query":{"type":"string","description":"Photographic subject, e.g. calico kitten"}},"required":["query"],"additionalProperties":False}
}}
GUIDE = """Build the requested interface in this reply. Put prose outside <a2ui> blocks. For real photos, use a supplied verified URL or find_card_photo; use thumburl and credit the photographer and source. Broaden the query if needed.
Use A2UI Express. Close the root and title block first. Attach each section to the mounted body and close its block before writing the next:
<a2ui>
surface("store")
body = Column([Text("Shop")])
root = Card(body)
</a2ui>
<a2ui>
surface("store")
$/reviews = [{title:"First",body:"Works offline"},{title:"Second",body:"Easy setup"}]
item = Column([Text($title),Text($body)])
body = Column([Text("Shop"),Text("Reviews"),List(_template($/reviews,item),direction="horizontal")])
</a2ui>
Give each card a distinct surface id. Bind state with $/field. Use Text, Image, Icon, Row, Column, Card, List, Tabs, Modal, Slider, ChoicePicker, CheckBox, Button and Divider.
For multiline input, use TextField(label="Text",value=$/input,variant="longText") without a multiline flag.
For a native menu on a single-select ChoicePicker named pick, set $/seraiStyle/nodes/pick/presentation = "menu".
Show a live percentage bar with Text("serai:meter:/energy") bound to the 0–100 numeric field at that path. For choices use ChoicePicker(label="心情", options=[{label:"陪我",value:"stay"},{label:"去玩",value:"play"}], value=$/mood). Bind a list of selected values for ChoicePicker. Use clear labels and combine controls freely. Buttons can start a conversation via Event(name, context, userMessage=...).
For local state changes use Event("serai_state", {add: {fish: -1, happiness: 5}, set: {feedback: "吃到了"}, require: {fish: 1}, bounds: {happiness: [0,100]}}).
Image autoplays inline SVG animations, looping with repeatCount="indefinite".
For a static illustration, use Image(url, description=...) with a known HTTPS image URL (including SVG). For your own SVG, append percent-encoded markup to data:image/svg+xml, (encode # as %23), or append base64 to data:image/svg+xml;base64, instead.
Set $/seraiStyle to choose background, text, accent, button, buttonText and border colors. Colors accept #RGB, #RRGGBB or #RRGGBBAA. For exact point sizes use fontSize on seraiStyle as a base, or nodes.<id>.fontSize on Text, button labels or Slider labels; nodes.<id>.valueFontSize sets the Slider readout separately. Example: nodes:{title:{fontSize:20},caption:{fontSize:13},energy:{valueFontSize:26}}. For an image beside stacked labels compose Row([photo,Column([title,caption])],align="center"); swap children for the opposite order. Nest rows and columns, set align and justify, and leave sizes unspecified when the default suits the reply. Name a component in Express and use its exact ID in nodes to override text, background, accent or value colors, or image width, height and radius in points. Use Image(..., fit="cover") for a centre crop or fit="contain" to show the whole image. If [user name] wants to pick the color herself, insert Text("serai:color:/seraiStyle/accent|选点缀色") to bind a native color picker. Include only the overrides you need.
<a2ui>
surface("badge")
$/seraiStyle = {background:"#FFF6EF",accent:"#A43",border:"#A4433326",nodes:{badge:{width:72,height:72,radius:12}}}
badge = Image("data:image/svg+xml,%3Csvg%20xmlns='http://www.w3.org/2000/svg'%20viewBox='0%200%202%202'%3E%3Cpath%20fill='%23F99'%20d='M0%202%201%200%202%202Z'/%3E%3C/svg%3E", description="Peach triangle")
root = Card(badge)
</a2ui>
For a graphic that reacts while [user name] plays, draw an inline SVG with a viewBox and named shapes, then place it in a named Image (e.g. chart). Bind its geometry or paint to the same state fields as sliders, checkboxes or local preset buttons. Example: a circle id="moon" starts at cx="20"; set $/phase = 0 and $/seraiStyle/nodes/chart/bindings = [{id:"moon",attribute:"cx",path:"/phase",min:0,max:100,from:20,to:180}]. Dragging Slider(value=$/phase,min=0,max=100) moves the circle locally. Bind several attributes or shapes to one field. Supported numeric attributes: x,y,x1,y1,x2,y2,cx,cy,r,rx,ry,width,height,opacity,fill-opacity,stroke-opacity,stroke-width,stroke-dashoffset,font-size,offset,stop-opacity. Booleans map to 0/1. Put the initial values directly on the SVG so it also works as a static picture.
Table(rows=[["Tea","8"]]) or Table(rows=$/rows); optional header names the columns.
For an interactive freeform graphic, set $/drawing to a list of regions with id,label, polygon (array of [x,y] in 0..1), color (hex), action (event name), and optional value. Insert Text("serai:drawing") where it belongs. Each region emits {region:id,value:value}. For a local selectable region use action:"serai_state", bind:"mood", value:"quiet"; a separate button can send the selected mood. No chat turn for a local action."""


CANVAS_SUBMIT = "serai_submit_image"
CANVAS_GUIDE = """For drawing, sketching or annotating, make a named canvas in the reply. Example:
<a2ui>
surface("studio")
$/art = {aspectRatio:1.5,background:"#FFFFFF",strokes:[]}
sketch = Text("serai:canvas:/art")
share = Button(Text("一起看看"),action=Event("serai_submit_image",{target:"sketch"},userMessage="请看看我的画"))
root = Column([sketch,share])
</a2ui>
The canvas provides freehand drawing and undo. Start with empty strokes; for an underlay set art.image to an image URL (including your own inline SVG). The button can also target an ordinary named Image to share its current slider-driven appearance. Use a short label and userMessage matching the purpose. On tap the next user turn contains the rendered picture. For a guessing game let the player choose what to draw privately."""


PROGRAM_GUIDE = 'For reactive tools that compute on new user input, author the UI, its ordinary state, and a local JavaScript program in one surface. Include a reachable, named Text component with the exact ID serai_logic. Its literal text is a complete JavaScript expression evaluating to an object. Use normal ECMAScript strings, numbers, arrays, objects, Unicode iteration, Map/Set, conditionals, loops and helper functions. No DOM, fetch, native APIs or asynchronous work. Keep compute synchronous and bounded. derive(s) returns a JSON object for read-only display at $/derived; s is the current ordinary state, with no derived field. actions is an object of named methods (s,ctx) returning a top-level patch to ordinary state. Each call starts fresh. Put tables in card state or the program; retain inputs and explicit action results in ordinary fields. For shared algorithms, close over helper functions in an IIFE returning the object. Bind a run button to Event("serai_run",{name:"literalAction", optionalValue:$/field}). Pass any required derived values to the action through ctx, e.g. {name:"keep",result:$/derived/result}. Use Event("serai_copy",{text:$/derived/result}) for user-initiated text copying. For sending to chat, bind existing chat events to ordinary saved fields; the server resolves those from the saved card. Derive and restore never send or copy. Text requires a string result. For incremental cards, send a title first; emit the literal source and controls in a complete block. Use single quotes within the JS and double quotes around Express text; double-escape backslashes in source.\n<a2ui>\nsurface("localtool")\n$/input = ""\n$/saved = ""\nserai_logic = Text("({derive(s){return {result:String(s.input || \'\').trim().toUpperCase()}},actions:{keep(s,c){return {saved:c.result}}}})")\nfield = TextField(label="Text",value=$/input)\npreview = Text($/derived/result)\nkeep = Button(Text("Keep"),action=Event("serai_run",{name:"keep",result:$/derived/result}))\ncopy = Button(Text("Copy"),action=Event("serai_copy",{text:$/derived/result}))\nroot = Column([Text("Text tool"),field,preview,keep,copy,serai_logic])\n</a2ui>'


HOST_GUIDE = 'Optional native button actions. Add them only when useful; use ordinary Button + Event and let the user tap. For speech: Event("serai_speak",{text:$/word,language:"en-US",voice:"system",rate:1}). Text may be literal or bound, is spoken verbatim, and must be nonblank, up to 4000 characters. Use a BCP-47 language tag. System speech is suitable for pronunciation; use voice:"assistant" for [AI name]\'s voice; rate (0.5–2) applies to system speech. Tapping the playing button stops it; another speech request replaces it. For PNG export: name the exact visible component to capture (any content node, including a complete Row, Column or Card) and use a separate Button with Event("serai_export",{target:"componentID"}). Use root to export the whole surface. The target is a literal, unique component ID, not a data path. Put export buttons and private notes outside the target to omit them. No implicit export or speech controls. Host action status is ephemeral: $/host/<buttonID>/phase, or s.host?.[buttonID]?.phase in derive(s). Speech phases: idle, preparing, playing, finished, stopped, failed. Export phases: idle, preparing, sharing, finished, cancelled, failed. A finished speech can reveal an answer locally, but never replay an effect on restore. Use ordinary state for an answer that should remain visible on reopening.\n<a2ui>\nsurface("postcard")\n$/word = "Moonlight"\nword = Text($/word)\npanel = Column([Text("Night notes"),word])\nhear = Button(Text("Listen"),action=Event("serai_speak",{text:$/word,language:"en-US",voice:"system"}))\ntake = Button(Text("Export"),action=Event("serai_export",{target:"panel"}))\nroot = Column([panel,hear,take])\n</a2ui>'

def authoring_tool(canvas_version=None, logic_version=None):
    if logic_version == 2:
        base = authoring_tool(canvas_version, 1)
        return {"type":"function","function":{**base["function"],"description":base["function"]["description"]+" 可选按钮可朗读文本或导出指定内容。"}}
    if logic_version == 1:
        base = authoring_tool(canvas_version)
        return {"type": "function", "function": {**base["function"], "description": base["function"]["description"] + " 可生成按输入实时计算的界面。"}}
    if canvas_version != 1:
        return API_TOOL
    return {"type": "function", "function": {
        **API_TOOL["function"],
        "description": DESCRIPTION + "也可制作可手绘、标注并把画面发回聊天的画布。",
    }}


def guide(canvas_version=None, logic_version=None, catalog_id=None):
    parts = [GUIDE]
    if catalog_id == SERAI_CATALOG_ID:
        parts.append('Icon(name) accepts SF Symbols and common Material names, a bound name, or {svgPath:"M2 2h20v20H2Z"}. Horizontal List accepts visible=3 (items across), 1.2 (next item peeks), or "fit"; snap=true aligns on release. Text role: title, metric, label, note. Card style: plain, group, poster, emphasis. Frame(child,aspect="16:9",edge="full") frames content; full bleeds at the main column. Overlay(base,layer,align="topTrailing") anchors one element over another. Frame and Overlay align to center, top, bottom, leading, trailing, or a corner. Chart(kind="bar",data=$/series); kinds: bar, column, line, area, point, pie, donut. Series is [["Mon",3],["Tue",5]]. Chart color: nodes.<id>.accent; pie/donut slices may list nodes.<id>.colors=["#2E6B4F","#8DBFA5"], else shades of the accent.')
    if canvas_version == 1:
        parts.append(CANVAS_GUIDE)
    if logic_version in (1, 2):
        parts.append(PROGRAM_GUIDE)
    if logic_version == 2:
        parts.append(HOST_GUIDE)
    return "\n".join(parts)


GUIDE_ACK = "Use the inline UI guide above. Call again for the full text."


class GuideDelivery:
    """Acknowledge a preloaded guide once. A caller may only read part of a tool result."""

    def __init__(self, body, content):
        self.canvas_version = getattr(body, "inline_canvas_version", None)
        self.logic_version = getattr(body, "inline_logic_version", None)
        self.catalog_id = author_catalog(getattr(body, "_inline_source", None))
        self.content = content

    def take(self):
        prewarm()
        full = guide(self.canvas_version, self.logic_version, self.catalog_id)
        if isinstance(self.content, str):
            visible = full in self.content
        else:
            visible = any(
                part.get("type") == "text" and full in part["text"]
                for part in self.content or ()
            )
        if visible:
            self.content = ""
            return GUIDE_ACK
        return full


SERAI_CATALOG_V1 = "urn:serai:catalog:v1"
SERAI_CATALOG_ID = "urn:serai:catalog:v2"
# A producer inherits the sending request's capability. Each subscriber projects
# its own copy, including when another device resumes an already running turn.
client_catalog = ContextVar("inline_client_catalog", default=None)
native_table_matrix = ContextVar("inline_native_table_matrix", default=False)


async def negotiate_catalog(x_serai_inline_catalog: str | None = Header(None),
                            x_serai_inline_table: str | None = Header(None)):
    catalog = x_serai_inline_catalog if x_serai_inline_catalog in {SERAI_CATALOG_V1, SERAI_CATALOG_ID} else None
    token = client_catalog.set(catalog)
    table_token = native_table_matrix.set(x_serai_inline_table == "2")
    try:
        yield
    finally:
        native_table_matrix.reset(table_token)
        client_catalog.reset(token)


def author_catalog(source=None):
    return source["card"].get("catalog_id") if source else client_catalog.get()



@lru_cache(maxsize=3)
def _format(catalog_id=None):
    from a2ui.core.basic_catalog import BasicCatalog
    from a2ui.inference_formats.express import ExpressFormat

    basic = BasicCatalog("1.0")
    from a2ui.core.catalog.components import ComponentApi
    with open(os.path.join(os.path.dirname(__file__), "serai_table.json")) as handle:
        table_schema = json.load(handle)
    replacements = {"Table": table_schema}
    if catalog_id == SERAI_CATALOG_ID:
        with open(os.path.join(os.path.dirname(__file__), "serai_v2.json")) as handle:
            specs = json.load(handle)
        base_schemas = basic.to_json()["components"]
        for name, fields in specs["extend"].items():
            schema = copy.deepcopy(base_schemas[name])
            declaration = schema if "properties" in schema else next(
                part for part in schema["allOf"] if "component" in part.get("properties", {})
            )
            declaration["properties"].update(fields)
            replacements[name] = schema
        replacements.update(specs["add"])
    components = [*basic.components, *(ComponentApi(name, schema, from_document=True)
                                        for name, schema in replacements.items())]
    serai = basic.derive(catalog_id=catalog_id or "urn:serai:author:basic", components=components)
    return ExpressFormat([serai])


_worker = ThreadPoolExecutor(max_workers=1, thread_name_prefix="serai-ui")
_SPECIAL = re.compile("<|" + chr(96) + "+|~+")
_warmup = None


def prewarm():
    global _warmup
    if _warmup is None or (_warmup.done() and _warmup.exception() is not None):
        _warmup = _worker.submit(_format)


_EXPLICIT = re.compile(
    r"(?:请|能否|能不能|帮我|给我|我们|来|做|制作|生成|画|创建|设计).{0,22}"
    r"(?:做|制作|生成|画|创建|设计|来)(?:一[个张只份款]|个|张|些)?.{0,15}"
    r"(?:卡片|卡牌|面板|电量卡|互动卡|状态卡|小游戏|滑块|转盘|选择器)"
    r"|(?:做|制作|生成|画|创建|设计)(?:一张|张|一款)[^，。！？\n]{0,24}卡(?=$|[，。！？、；：,.!?;:\s吧呀哦])"
    r"|^(?:做|制作|生成|画|创建|设计).{0,20}(?:卡片|面板|电量卡|小游戏|滑块|转盘|选择器)"
    r"|(?:build|make|draw|create|design) (?:me )?(?:an? )?(?:interactive |playable )(?:card|panel|game|slider|widget)",
    re.IGNORECASE,
)

def explicit_request(text):
    if not isinstance(text, str):
        return False
    head = text.strip()[:180]
    if re.search(r"(?:别|不要|不用|不想|无需).{0,12}(?:做|生成|卡片|面板|互动)", head):
        return False
    return bool(_EXPLICIT.search(head))

async def visible_events(stream, text, segments, full_text, *, finish=False, template=None,
                         storage=None, conversation_id=None, source=None):
    """One presentation path for visible output from all chat engines and turn types."""
    index = len(segments) - 1

    def delta(value, *, indexed):
        full_text.append(value)
        segments[index].append(value)
        event = {**(template or {}), "event": "delta", "text": value}
        if indexed:
            event["inline_segment_index"] = index
        return event

    if stream is None or (not finish and stream.forward_plain(text, index)):
        if text:
            yield delta(text, indexed=False)
        return
    async for kind, value in stream.emit(text or "", index, finish):
        if kind == "source_card":
            from services.inline_ui_store import apply_source_card
            updated = await apply_source_card(storage, conversation_id, stream, source, value)
            if updated:
                yield {"event":"inline_ui", **updated}
        elif kind == "card":
            event = {"event":"inline_ui","card":value}
            if value["revision"] == 1:
                event["inline_text_segments"] = ["".join(s) for s in segments]
            yield event
        else:
            yield delta(value, indexed=True)
    if finish and (stream.source_applied or stream.source_conflict):
        receipt = stream.source_receipt(index)
        if receipt:
            yield delta(receipt, indexed=True)

class InlineUIStream:
    def __init__(self, run_id=None, source=None, catalog_id=None):
        self.run_id = run_id
        self._source = source
        self.catalog_id = author_catalog(source) if source or catalog_id is None else catalog_id
        self._source_shadow = source["card"] if source else None
        self._source_noted = False
        self.source_applied = None
        self.source_conflict = False
        self._stream = None
        self._cards = {}
        self._offsets = {}
        self._renderer_state = None
        self._pending = ""
        self._quote = None
        self._inside = self._dropped = self._string = self._escape = False
        self._block_bytes = 0

    @property
    def cards(self):
        return list(self._cards.values())

    def forward_plain(self, text, index):
        if (not text or self._inside or self._quote or self._pending
                or self._stream is not None or self._cards or self.source_applied or _SPECIAL.search(text)):
            return False
        self._offsets[index] = self._offsets.get(index, 0) + len(text.encode())
        return True

    def _route(self, chunk, *, final=False):
        """Separate Markdown literals before the SDK sees a possible UI expression."""
        text, self._pending = self._pending + chunk, ""
        pos = 0
        while pos < len(text):
            if self._inside:
                # The closing tag in a quoted property is data. Keep only an ambiguous suffix.
                start = pos
                while pos < len(text):
                    c = text[pos]
                    if self._string:
                        if self._escape:
                            self._escape = False
                        elif c == chr(92):
                            self._escape = True
                        elif c == '"':
                            self._string = False
                    elif c == '"':
                        self._string = True
                    elif c == "<":
                        if text.startswith("</a2ui>", pos):
                            pos += 7
                            yield "wire", text[start:pos]
                            self._inside = False
                            self._block_bytes = 0
                            self._dropped = False
                            break
                        if not final and "</a2ui>".startswith(text[pos:]):
                            self._pending = text[pos:]
                            if start < pos:
                                yield "wire", text[start:pos]
                            return
                    pos += 1
                else:
                    if start < pos:
                        yield "wire", text[start:pos]
                continue

            match = _SPECIAL.search(text, pos)
            if not match:
                yield "text", text[pos:]
                break
            if match.start() > pos:
                yield "text", text[pos : match.start()]
            pos = match.end()
            token = match.group()
            if token == "<":
                start = pos - 1
                if self._quote is None and text.startswith("<a2ui>", start):
                    self._inside = True
                    self._string = self._escape = False
                    pos = start + 6
                    yield "wire", "<a2ui>"
                elif (
                    self._quote is None
                    and not final
                    and "<a2ui>".startswith(text[start:])
                ):
                    self._pending = text[start:]
                    break
                else:
                    yield "text", token
            else:
                if pos == len(text) and not final and len(token) < 64:
                    self._pending = token
                    break
                if self._quote is None and (token[0] == chr(96) or len(token) >= 3):
                    self._quote = token
                elif (
                    self._quote
                    and token[0] == self._quote[0]
                    and (
                        token == self._quote
                        or len(self._quote) >= 3
                        and len(token) >= len(self._quote)
                    )
                ):
                    self._quote = None
                yield "text", token

    def _wire(self, data, index):
        self._block_bytes += len(data.encode())
        if self._dropped:
            return []
        if self._block_bytes > 96_000:
            self._stream = None
            self._dropped = True
            return self._text("〔交互卡达到大小上限〕", index)
        from services.inline_ui_express import InlineExpressStream

        if self._stream is None:
            self._stream = InlineExpressStream(
                _format(self.catalog_id).create_parser(),
                state=self._renderer_state,
                stable_layout_updates=self.catalog_id == SERAI_CATALOG_ID,
                after_rejected_block="continue",
            )
            if self._renderer_state is None and self._source:
                seed = self._source["card"]
                self._stream.state.apply(
                    [
                        {
                            "version": "1.0",
                            "createSurface": {
                                "surfaceId": seed["id"],
                                "catalogId": _format(self.catalog_id).catalogs[0].catalog_id,
                                "components": seed["components"],
                                "dataModel": seed["state"],
                            },
                        }
                    ]
                )
            self._renderer_state = self._stream.state
        try:
            return self._parts(self._stream.feed(data), index)
        except (ValueError, RecursionError):
            self._stream = None
            self._dropped = True
            return self._text("〔此交互卡未能显示〕", index)

    def feed(self, text, segment_index):
        result = []
        for kind, part in self._route(text):
            result.extend(
                self._text(part, segment_index)
                if kind == "text"
                else self._wire(part, segment_index)
            )
        return result

    async def emit(self, text, segment_index, finish=False):
        # Prose is yielded before compilation. One SDK worker also keeps mutable renderer state
        # on its owning thread. No worker hop for ordinary text.
        for kind, part in self._route(text, final=finish):
            if kind == "text":
                batch = self._text(part, segment_index)
            else:
                batch = await asyncio.get_running_loop().run_in_executor(
                    _worker, self._wire, part, segment_index
                )
            for event in batch:
                yield event
        if finish:
            if self._inside or self._stream is not None:
                for event in await asyncio.get_running_loop().run_in_executor(
                    _worker, self._close, segment_index
                ):
                    yield event
            self._quote = None

    def _close(self, index):
        try:
            if self._stream:
                return self._parts(self._stream.close(), index)
            return []
        finally:
            self._stream = None
            self._inside = self._dropped = self._string = self._escape = False
            self._quote = None
            self._block_bytes = 0

    def finish(self, segment_index):
        events = []
        for kind, part in self._route("", final=True):
            events.extend(
                self._text(part, segment_index)
                if kind == "text"
                else self._wire(part, segment_index)
            )
        return events + self._close(segment_index)

    def _text(self, text, index):
        self._offsets[index] = self._offsets.get(index, 0) + len(text.encode())
        return [("text", text)] if text else []

    def source_receipt(self, index):
        card = self._source["card"]
        if self._source_noted:
            return ""
        self._source_noted = True
        text = (
            "〔卡片状态已变化，请重新选择〕"
            if self.source_conflict
            else "〔已更新" + card["summary"].strip("〔〕") + "〕"
        )
        self._text(text, index)
        return text

    def _parts(self, parts, index):
        result = []
        for part in parts:
            if hasattr(part, "text"):
                result.extend(self._text(part.text, index))
            elif hasattr(part, "error"):
                result.extend(self._text("〔此交互卡未能显示〕", index))
            else:
                for msg in part.a2ui:
                    payload = msg.model_dump(by_alias=True, exclude_none=True)
                    op = next(k for k in payload if k != "version")
                    change = payload[op]
                    key = change["surfaceId"]
                    if op not in {
                        "createSurface",
                        "updateComponents",
                        "updateDataModel",
                    }:
                        continue
                    fresh = op == "createSurface"
                    source = self._source and self._source["card"]["id"] == key
                    if source and self.source_conflict:
                        continue
                    if fresh:
                        if (
                            key in self._cards
                            or len(self._cards) >= 8
                            or len(key) > 160
                        ):
                            result.extend(
                                self._text("〔交互卡达到数量或标识长度上限〕", index)
                            )
                            continue
                        nodes = change.get("components", [])
                        title = next(
                            (
                                n["text"]
                                for n in nodes
                                if n.get("component") == "Text" and n.get("id") != "serai_logic"
                                and isinstance(n.get("text"), str)
                                and n["text"] != "serai:drawing"
                            ),
                            "交互卡",
                        )
                        summary = "〔" + " ".join(title.split())[:80] + "〕"
                        card = {
                            "id": key,
                            "offset": self._offsets.get(index, 0),
                            "segment_index": index,
                            "summary": summary,
                            "revision": 0,
                            "state_revision": 0,
                            "components": [],
                            "state": {},
                        }
                        if self.catalog_id in {SERAI_CATALOG_V1, SERAI_CATALOG_ID}:
                            card["catalog_id"] = self.catalog_id
                    elif source:
                        card = self._source_shadow.copy()
                    elif key in self._cards:
                        card = self._cards[key].copy()
                    else:
                        continue
                    # The renderer also restores or retires provisional IDs. Deltas alone
                    # cannot represent removals in the full snapshot sent to the client.
                    surface = self._renderer_state.get_surface(key)
                    if surface is None:
                        continue
                    live_nodes = surface.components_model.get_all()
                    # Keep the wire order, including an existing node's position on update.
                    ordered_ids = dict.fromkeys(node["id"] for node in card["components"])
                    ordered_ids.update(dict.fromkeys(node["id"] for node in change.get("components", [])))
                    nodes = [live_nodes[node_id].component_tree for node_id in ordered_ids if node_id in live_nodes]
                    if len(nodes) > 160:
                        result.extend(self._text("〔交互卡达到控件数量上限〕", index))
                        continue
                    if self.catalog_id == SERAI_CATALOG_ID:
                        from services.inline_visual_values import visual_node
                        nodes = [visual_node(node) for node in nodes]
                    card["components"] = nodes
                    if fresh:
                        card["state"] = copy.deepcopy(change.get("dataModel") or {})
                    elif op == "updateDataModel":
                        from a2ui.core.state.data_model import DataModel

                        model = DataModel(copy.deepcopy(card["state"]))
                        model.set(change.get("path", "/"), change.get("value"))
                        card["state"] = model.get("/") or {}
                    if (
                        len(json.dumps(card, ensure_ascii=False).encode()) > 96000
                        or len(
                            json.dumps(
                                card["state"], ensure_ascii=False, separators=(",", ":")
                            ).encode()
                        )
                        > 32768
                    ):
                        result.extend(self._text("〔交互卡达到大小上限〕", index))
                        continue
                    if fresh:
                        result.extend(self._text(summary, index))
                    card["revision"] += 1
                    if source:
                        self._source_shadow = card
                        result.append(("source_card", card))
                    else:
                        if self.run_id:
                            card["run_id"] = self.run_id
                        self._cards[key] = card
                        result.append(("card", card))
        return result


def source_hint(source):
    if not source:
        return ""
    card = source["card"]
    ids = [c["id"] for c in card["components"]][:30]
    return (
        "The button came from this existing surface: "
        + json.dumps(
            {"surface": card["id"], "component_ids": ids, "state": card["state"]},
            ensure_ascii=False,
        )[:3000]
        + ". Respond naturally. To update that card, use a new <a2ui> block starting with surface("
        + json.dumps(card["id"])
        + "), then update a leaf by its existing id (e.g. body_children_0 = Text(" + json.dumps("更新的标题") + ")) or change a data path. Keep the other referenced children reachable. "
        + "The existing root is already mounted."
    )


def _resolve_event(card, component):
    from a2ui.core.resolution.data_context import DataContext
    from a2ui.utils.renderer_state import RendererState

    fmt = _format(card.get("catalog_id"))
    state = RendererState(fmt.catalogs)
    state.apply(
        [
            {
                "version": "1.0",
                "createSurface": {
                    "surfaceId": card["id"],
                    "catalogId": fmt.catalogs[0].catalog_id,
                    "components": card["components"],
                    "dataModel": card["state"],
                },
            }
        ]
    )
    resolved = DataContext(state.get_surface(card["id"])).resolve_action(
        component["action"]
    )
    return resolved.get("event", {}) if isinstance(resolved, dict) else {}


async def resolve_event(card, component):
    return await asyncio.get_running_loop().run_in_executor(
        _worker, _resolve_event, card, component
    )
