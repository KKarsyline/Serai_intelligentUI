"""Interpret optional v2 visual hints at the snapshot boundary, before every client sees them."""
import re


def _key(value):
    return re.sub(r"[\s_.-]", "", value).casefold()


def _names(standard, **aliases):
    return {**{_key(v): v for v in standard.split()}, **aliases}


_ALIGN = _names("start center end stretch", leading="start", left="start", top="start",
               trailing="end", right="end", bottom="end", middle="center", fill="stretch")
_JUSTIFY = {**_ALIGN, **_names("spaceBetween spaceAround spaceEvenly", between="spaceBetween",
                              around="spaceAround", evenly="spaceEvenly")}
_ANCHOR = _names("topLeading top topTrailing leading center trailing bottomLeading bottom bottomTrailing",
                topleft="topLeading", upperleft="topLeading", topcenter="top", upperright="topTrailing",
                topright="topTrailing", left="leading", centerleft="leading", middle="center",
                right="trailing", centerright="trailing", bottomleft="bottomLeading",
                lowerleft="bottomLeading", bottomcenter="bottom", bottomright="bottomTrailing",
                lowerright="bottomTrailing")
_AXIS = _names("vertical horizontal", x="horizontal", y="vertical", row="horizontal", column="vertical")
_TEXT = _names("title metric label note", headline="title", heading="title", stat="metric",
               value="metric", eyebrow="label", caption="note", footnote="note", subtitle="note")
_VARIANT = _names("caption body h1 h2 h3 h4 h5", title="h1", heading="h2", headline="h2",
                  subtitle="h3", footnote="caption", note="caption")
_FIELDS = {
    "Text": {"variant": _VARIANT, "role": _TEXT},
    "Card": {"style": _names("plain group poster emphasis", flat="plain", section="group", grouped="group",
                             hero="poster", emphasized="emphasis", highlighted="emphasis")},
    "Row": {"align": _ALIGN, "justify": _JUSTIFY},
    "Column": {"align": _ALIGN, "justify": _JUSTIFY},
    "List": {"align": _ALIGN, "direction": _AXIS},
    "Divider": {"axis": _AXIS},
    "Frame": {"align": _ANCHOR, "edge": _names("inset full", bleed="full", fullbleed="full", edgetoedge="full")},
    "Overlay": {"align": _ANCHOR},
    "Image": {"fit": _names("contain cover fill none scaleDown", aspectfit="contain", fit="contain",
                            aspectfill="cover", crop="cover", stretch="fill", original="none"),
              "variant": _names("icon avatar smallFeature mediumFeature largeFeature header", thumbnail="smallFeature",
                                hero="header", banner="header", portrait="avatar", logo="icon")},
    "Button": {"variant": _names("default primary borderless destructive", filled="primary", prominent="primary",
                                 plain="borderless", text="borderless", outline="default", secondary="default",
                                 danger="destructive")},
    "TextField": {"variant": _names("longText shortText number obscured", multiline="longText", textarea="longText",
                                    singleline="shortText", text="shortText", numeric="number", password="obscured",
                                    secure="obscured", securetext="obscured")},
    "ChoicePicker": {"variant": _names("multipleSelection mutuallyExclusive", multi="multipleSelection",
                                       multiselect="multipleSelection", multiple="multipleSelection",
                                       single="mutuallyExclusive", singleselect="mutuallyExclusive"),
                     "displayStyle": _names("checkbox chips menu", dropdown="menu", pill="chips", pills="chips")},
    "Chart": {"kind": _names("bar column line area point pie donut", horizontalbar="bar", barchart="bar",
                             verticalbar="column", linechart="line", trend="line", scatter="point",
                             sector="pie", doughnut="donut")},
}


def visual_node(node):
    kind = node["component"]
    fields = _FIELDS.get(kind)
    if not fields:
        return node
    result = node
    for field, choices in fields.items():
        value = node.get(field)
        if not isinstance(value, str):
            continue
        resolved = choices.get(_key(value))
        if resolved == value:
            continue
        if resolved is None and field == "variant" and kind in ("TextField", "ChoicePicker"):
            # An unknown input mode cannot safely infer how to edit or display the bound value.
            return {"id": node["id"], "component": "Text", "text": node.get("label", "")}
        if result is node:
            result = dict(node)
        if resolved is None:
            if kind == "Chart":
                result[field] = "data"  # Native accessible label/value presentation.
            else:
                result.pop(field, None)
        else:
            result[field] = resolved
    if kind == "List" and isinstance(node.get("visible"), str):
        hint = node["visible"].strip().lower()
        if hint != "fit":
            try:
                count = float(hint)
            except ValueError:
                count = None
            result = dict(result)
            if count is not None and 1 <= count < float("inf"):
                result["visible"] = count
            elif hint in ("auto", "natural", "intrinsic"):
                result["visible"] = "fit"
            else:
                result.pop("visible", None)
    return result
