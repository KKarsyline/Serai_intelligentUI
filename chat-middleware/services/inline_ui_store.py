"""Durable presentation snapshots. Chat history and branching keep their own transactions."""

import hashlib
import json


class CardNotFound(LookupError):
    pass


class InvalidCardAction(ValueError):
    pass


class CardConflict(ValueError):
    def __init__(self, card):
        self.card = card


async def ensure(db):
    await db.execute("""CREATE TABLE IF NOT EXISTS inline_ui_cards(
        message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
        card_id TEXT NOT NULL, payload TEXT NOT NULL,
        PRIMARY KEY(message_id,card_id))""")

    await db.execute("""CREATE TABLE IF NOT EXISTS inline_ui_state_receipts(
        message_id TEXT NOT NULL, card_id TEXT NOT NULL, operation_id TEXT NOT NULL,
        digest TEXT NOT NULL, PRIMARY KEY(message_id,card_id,operation_id),
        FOREIGN KEY(message_id,card_id) REFERENCES inline_ui_cards(message_id,card_id) ON DELETE CASCADE)""")


def has_cards(content):
    return isinstance(content, list) and any(
        isinstance(b, dict) and b.get("has_inline_ui") for b in content
    )


def dump(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


async def checkpoint(db, message_id, cards):
    if not cards:
        return
    await ensure(db)
    for card in cards:
        rows = await db.execute_fetchall(
            "SELECT payload FROM inline_ui_cards WHERE message_id=? AND card_id=?",
            (message_id, card["id"]),
        )
        if rows:
            old = json.loads(rows[0][0])
            if old["revision"] >= card["revision"]:
                continue
            if old["state_revision"]:
                card = {
                    **card,
                    "state": {**card["state"], **old["state"]},
                    "state_revision": old["state_revision"],
                }
        await db.execute(
            """INSERT INTO inline_ui_cards(message_id,card_id,payload) VALUES (?,?,?)
            ON CONFLICT(message_id,card_id) DO UPDATE SET payload=excluded.payload""",
            (message_id, card["id"], dump(card)),
        )


def card_capability(logic_version, host_version):
    return 2 if host_version == 1 and logic_version == 1 else logic_version


def _legacy_tables(card, *, supports_header):
    """Project authored tables to rows older serai intelligentUI renderers already display.

    Keep the authored component in storage for later updates. Repeated rows and
    cells resolve relative to the current item, including locally derived data.
    """
    components = card["components"]
    wide = {
        n["id"] for n in components if n.get("id") and n.get("component") == "Table" and (
            (n.get("header") and not supports_header) or isinstance(n.get("rows"), dict) or
            len(n.get("header", [])) not in (0, 2) or
            any(len(row) != 2 for row in n.get("rows", []))
        )
    }
    if not wide:
        return card

    used = {n.get("id") for n in components}
    result = []

    def add(key, kind, **fields):
        while key in used:
            key += "_"
        used.add(key)
        result.append({"id": key, "component": kind, **fields})
        return key

    def cells_row(key, cells, presentation):
        children = [add(f"{key}_{i}", "Text", text=value) for i, value in enumerate(cells)]
        return add(key, children=children, **presentation)

    for node in components:
        key = node.get("id")
        if key not in wide:
            result.append(node)
            continue
        start = len(result)
        rows = node["rows"]
        header = node.get("header", [])
        # An older renderer cannot measure a matrix. Its existing horizontal
        # list keeps every literal or late-bound cell reachable on a phone.
        visible = len(header) or (max(map(len, rows), default=0) if isinstance(rows, list) else 2)
        layout = {"kind": "List", "direction": "horizontal"}
        if supports_header:
            layout["visible"] = min(3, max(1, visible))
        children = []
        if header:
            children.append(cells_row(key + "_header", header, layout))
        if isinstance(rows, dict):
            cell = add(key + "_cell", "Text", text={"@path": "."})
            line = add(key + "_row", children={"path": ".", "componentId": cell}, **layout)
            body = {"path": rows["@path"], "componentId": line}
            if children:
                children.append(add(key + "_body", "Column", children=body))
            else:
                children = body
        else:
            children.extend(cells_row(f"{key}_row_{i}", cells, layout) for i, cells in enumerate(rows))
        root = {k: v for k, v in node.items() if k not in ("rows", "header")}
        result.insert(start, {**root, "component": "Column", "children": children})
    return {**card, "components": result}


def project_card(card):
    from services.inline_ui import SERAI_CATALOG_ID, SERAI_CATALOG_V1, client_catalog, native_table_matrix

    target = client_catalog.get()
    source = card.get("catalog_id")
    if any(node.get("component") == "Table" for node in card.get("components", ())):
        if target == SERAI_CATALOG_ID and native_table_matrix.get():
            return card if source else {**card, "catalog_id": SERAI_CATALOG_ID}
        card = _legacy_tables(card, supports_header=source == SERAI_CATALOG_ID)
        if not source:
            return _basic_card(card)
    if not source or source == target or target == SERAI_CATALOG_ID:
        return card
    if source == SERAI_CATALOG_ID:
        card = _v1_card(card)
    return card if target == SERAI_CATALOG_V1 else _basic_card(card)


def _v1_card(card):
    """Lower only v2 definitions. Keep IDs and bindings so existing actions still resolve."""
    from services.inline_ui import SERAI_CATALOG_V1

    from services.inline_ui import _format
    known_icons = _format(None).catalogs[0].components["Icon"].schema["properties"]["name"]["anyOf"][0]["enum"]
    used = {node.get("id") for node in card["components"]}
    nodes = []

    def allocate(prefix):
        while prefix in used:
            prefix += "_"
        used.add(prefix)
        return prefix

    from services.inline_visual_values import visual_node
    for stored in card["components"]:
        node = visual_node(stored)
        name, key = node["component"], node.get("id")
        if not isinstance(key, str) or not key:
            nodes.append(node)
            continue
        if name == "Icon" and isinstance(node.get("name"), str) and node["name"] not in known_icons:
            nodes.append({**node, "name": {"palette": "edit", "motion_photos_on": "photo", "storage": "folder"}.get(node["name"], "info")})
        elif name == "Text" and node.get("variant") in {"h1", "h2", "h3", "h4", "h5"}:
            nodes.append({k: v for k, v in node.items() if k not in ("role", "variant")})
        elif name == "Button" and node.get("variant") == "destructive":
            nodes.append({**node, "variant": "default"})
        elif name == "ChoicePicker" and node.get("displayStyle") == "menu":
            nodes.append({k: v for k, v in node.items() if k != "displayStyle"})
        elif name == "Frame":
            nodes.append({"id": key, "component": "Column", "children": [node["child"]]})
        elif name == "Overlay":
            nodes.append({"id": key, "component": "Column", "children": [node["base"], node["layer"]]})
        elif name == "Chart":
            data = node["data"]
            if isinstance(data, dict):
                row = allocate(key + "_row")
                label, value = allocate(row + "_label"), allocate(row + "_value")
                nodes.extend([
                    {"id": key, "component": "Column", "children": {"path": data["@path"], "componentId": row}},
                    {"id": row, "component": "Row", "children": [label, value], "justify": "spaceBetween"},
                    {"id": label, "component": "Text", "text": {"@path": "0"}},
                    {"id": value, "component": "Text", "text": {"@path": "1"}},
                ])
            else:
                nodes.append({"id": key, "component": "Table", "rows": [[label, str(value)] for label, value in data]})
        elif name == "Table" and "header" in node:
            header, body = allocate(key + "_header"), allocate(key + "_body")
            label, value = allocate(header + "_a"), allocate(header + "_b")
            nodes.extend([
                {"id": key, "component": "Column", "children": [header, body]},
                {"id": header, "component": "Row", "children": [label, value], "justify": "spaceBetween"},
                {"id": label, "component": "Text", "text": node["header"][0]},
                {"id": value, "component": "Text", "text": node["header"][1]},
                {"id": body, "component": "Table", "rows": node["rows"]},
            ])
        else:
            omit = {"Text": ("role",), "Card": ("style",), "List": ("visible", "snap")}.get(name, ())
            nodes.append({k: v for k, v in node.items() if k not in omit} if omit else node)
    return {**card, "components": nodes, "catalog_id": SERAI_CATALOG_V1}


def _basic_card(card):
    # Earlier apps understand every other v1 component. Preserve buttons,
    # component IDs, placement and revisions on this read-only projection.
    used_ids = {node.get("id") for node in card["components"]}
    nodes = []
    for node in card.get("components", []):
        if node.get("component") != "Table":
            nodes.append(node)
            continue
        rows = node.get("rows", [])
        if isinstance(rows, dict) and isinstance(rows.get("@path"), str):
            # Basic's item template resolves relative to each row, also when
            # this table itself lives inside a repeated review or section.
            prefix = node["id"] + "_pair"
            while any(prefix + suffix in used_ids for suffix in ("", "_key", "_value")):
                prefix += "_"
            label, value = prefix + "_key", prefix + "_value"
            used_ids.update((prefix, label, value))
            nodes.extend([
                {"id": node["id"], "component": "Column", "children": {"path": rows["@path"], "componentId": prefix}},
                {"id": prefix, "component": "Row", "children": [label, value], "justify": "spaceBetween"},
                {"id": label, "component": "Text", "text": {"@path": "0"}},
                {"id": value, "component": "Text", "text": {"@path": "1"}},
            ])
            continue
        lines = ["　".join(pair) for pair in rows if isinstance(pair, list)
                 and len(pair) == 2 and all(isinstance(cell, str) for cell in pair)] if isinstance(rows, list) else []
        nodes.append({"id": node["id"], "component": "Text", "text": "\n".join(lines)})
    result = {**card, "components": nodes}
    result.pop("catalog_id", None)
    return result


def event_for_client(event, logic_version):
    if event.get("event") == "inline_ui":
        card = event["card"]
        supported = for_client([card], logic_version)
        if not supported:
            return {**event, "card": {**card, "state": {}, "components": [
                {"id": "root", "component": "Text", "text": card["summary"]}
            ], "catalog_id": None}}
        if supported[0] is not card:
            return {**event, "card": supported[0]}
    if "inline_cards" in event or "inline_source_updates" in event:
        result = dict(event)
        if "inline_cards" in event:
            result["inline_cards"] = for_client(event["inline_cards"], logic_version)
        if "inline_source_updates" in event:
            result["inline_source_updates"] = [
                {**update, "card": projected} for update in event["inline_source_updates"]
                for projected in for_client([update["card"]], logic_version)
            ]
        return result
    return event


def for_client(cards, logic_version):
    def supports(card):
        if logic_version == 2:
            return True
        for node in card.get("components", []):
            if logic_version != 1 and node.get("id") == "serai_logic":
                return False
            event = (node.get("action") or {}).get("event") or {}
            if event.get("name") in ("serai_speak", "serai_export"):
                return False
        return True
    return [project_card(card) for card in cards if supports(card)]


async def cards_for_messages(storage, ids):
    result = {}
    if ids:
        marks = ",".join("?" for _ in ids)
        exists = await storage._conn.execute_fetchall(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='inline_ui_cards'"
        )
        if exists:
            rows = await storage._conn.execute_fetchall(
                f"SELECT message_id,payload FROM inline_ui_cards WHERE message_id IN ({marks}) ORDER BY rowid",
                tuple(ids),
            )
            for mid, raw in rows:
                result.setdefault(mid, []).append(json.loads(raw))
    return result


async def source_card(db, cid, mid, key):
    # Follow only the active chain in the source message's own channel.
    rows = await db.execute_fetchall(
        """WITH RECURSIVE path(id) AS (
        SELECT ch.active_leaf_message_id FROM channels ch JOIN messages src ON src.channel_id=ch.id
        WHERE src.id=? AND src.conversation_id=? AND src.role='assistant'
        UNION SELECT m.parent_message_id FROM messages m JOIN path p ON p.id=m.id WHERE m.parent_message_id IS NOT NULL)
        SELECT c.payload FROM inline_ui_cards c JOIN path p ON p.id=c.message_id
        WHERE c.message_id=? AND c.card_id=?""",
        (mid, cid, mid, key),
    )
    if not rows:
        raise CardNotFound(key)
    return json.loads(rows[0][0])


async def update_state(storage, cid, mid, key, base, operation, state):
    if len(dump(state).encode()) > 32768:
        raise InvalidCardAction("state too large")
    async with storage.transaction() as db:
        await ensure(db)
        card = await source_card(db, cid, mid, key)
        digest = hashlib.sha256(
            json.dumps(
                [base, state], sort_keys=True, ensure_ascii=False, allow_nan=False
            ).encode()
        ).hexdigest()
        seen = await db.execute_fetchall(
            "SELECT digest FROM inline_ui_state_receipts WHERE message_id=? AND card_id=? AND operation_id=?",
            (mid, key, operation),
        )
        if seen:
            if seen[0][0] != digest:
                raise InvalidCardAction("operation id reused for a different edit")
            return card
        if card["state_revision"] != base:
            raise CardConflict(card)
        card.update(state=state, state_revision=base + 1)
        await db.execute(
            "UPDATE inline_ui_cards SET payload=? WHERE message_id=? AND card_id=?",
            (dump(card), mid, key),
        )
        await db.execute(
            "INSERT INTO inline_ui_state_receipts VALUES(?,?,?,?)",
            (mid, key, operation, digest),
        )
        return card


async def update_source(storage, cid, source, card):
    mid = source["source_message_id"]
    async with storage.transaction() as db:
        current = await source_card(db, cid, mid, card["id"])
        if (current["state_revision"], current["revision"]) != (
            source["card"]["state_revision"],
            source["card"]["revision"],
        ):
            raise CardConflict(current)
        revised = {
            **card,
            "revision": current["revision"] + 1,
            "state_revision": current["state_revision"]
            + int(card["state"] != current["state"]),
        }
        await db.execute(
            "UPDATE inline_ui_cards SET payload=? WHERE message_id=? AND card_id=?",
            (dump(revised), mid, card["id"]),
        )
        return {"source_message_id": mid, "card": revised}


async def action_text(storage, cid, action, *, attachments=()):
    async with storage.transaction() as db:
        await ensure(db)
        card = await source_card(db, cid, action.source_message_id, action.card_id)
    from services.inline_ui import CANVAS_SUBMIT, resolve_event

    if action.name == CANVAS_SUBMIT:
        # A PNG is an immutable tap-time picture. Subsequent strokes can save independently.
        if action.card_revision != card["revision"]:
            raise CardConflict(card)
    elif card["state_revision"] != action.state_revision:
        raise CardConflict(card)
    component = next(
        (c for c in card["components"] if c.get("id") == action.component_id), {}
    )
    event = (
        await resolve_event(card, component)
        if component.get("action", {}).get("event")
        else {}
    )
    context = event.get("context", {})
    label = event.get("userMessage")
    if (
        component.get("component") == "Text"
        and component.get("text") == "serai:drawing"
    ):
        region = next(
            (
                r
                for r in card["state"].get("drawing", [])
                if isinstance(r, dict) and r.get("id") == action.context.get("region")
            ),
            {},
        )
        event = {"name": region.get("action")}
        context = {"region": region.get("id"), "value": region.get("value")}
        label = region.get("label")
    if (
        not event.get("name")
        or event["name"] in {"serai_state", "serai_run", "serai_copy", "serai_speak", "serai_export"}
        or event["name"] != action.name
        or context != action.context
    ):
        raise InvalidCardAction("unknown or stale card action")
    # The visible label and the model share one immutable, user-role click receipt.
    label = label if isinstance(label, str) and label else action.name
    if action.name == CANVAS_SUBMIT:
        target_id = context.get("target")
        target = next((c for c in card["components"] if c.get("id") == target_id), {})
        canvas = target.get("text")
        if component.get("component") != "Button" or not (
            target.get("component") == "Image"
            or target.get("component") == "Text" and isinstance(canvas, str) and canvas.startswith("serai:canvas:/")
        ):
            raise InvalidCardAction("the selected picture is unavailable")
        if len(attachments) != 1 or attachments[0].get("kind") != "image" or attachments[0].get("mime_type") != "image/png":
            raise InvalidCardAction("a submitted picture needs one PNG attachment")
        # Deliver the image through the usual vision input, keeping IDs and drawing state out of the prompt.
        return label, None
    return label + ("\n" + dump(context) if context else ""), {
        "source_message_id": action.source_message_id,
        "card": card,
    }


async def apply_source_card(storage, cid, stream, source, card):
    if stream.source_conflict:
        return None
    try:
        stream.source_applied = await update_source(
            storage, cid, stream.source_applied or source, card
        )
    except CardConflict as exc:
        stream.source_conflict = True
        stream.source_applied = {
            "source_message_id": source["source_message_id"],
            "card": exc.card,
        }
    except CardNotFound:
        stream.source_conflict = True
        return None
    return stream.source_applied
