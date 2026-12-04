from copy import deepcopy
from services import inline_ui as ui
from services import inline_ui_store as store


def sample():
    return {"id":"s","catalog_id":ui.SERAI_CATALOG_ID,"state":{"rows":[["Tea",8]],"series":[["A",1],["B",2]]},"components":[
        {"id":"root","component":"Column","children":["list","text","card","table","frame","overlay","chart","boundChart"]},
        {"id":"list","component":"List","visible":"fit","snap":True,"direction":"horizontal"},
        {"id":"text","component":"Text","role":"metric","text":"8"},
        {"id":"card","component":"Card","style":"poster","child":"text"},
        {"id":"table","component":"Table","header":["Item","Price"],"rows":{"@path":"/rows"}},
        {"id":"frame","component":"Frame","child":"photo","aspect":"4:3","edge":"full","align":"center"},
        {"id":"overlay","component":"Overlay","base":"photo","layer":"badge","align":"topRight"},
        {"id":"chart","component":"Chart","kind":"bar","data":[["A",1]]},
        {"id":"boundChart","component":"Chart","kind":"line","data":{"@path":"/series"}},
        {"id":"photo","component":"Image","url":"https://example.com/p.jpg"},
        {"id":"badge","component":"Text","text":"NEW"}]}


def project(card, target):
    token=ui.client_catalog.set(target)
    try: return store.project_card(card)
    finally: ui.client_catalog.reset(token)


def by_id(card): return {n["id"]:n for n in card["components"]}


def test_catalog_projection_matrix_and_no_mutation():
    v2=sample(); original=deepcopy(v2)
    # Basic cards and v1 cards are already understood by v2 clients.
    legacy = {"id":"plain","components":[{"id":"root","component":"Text","text":"History"}]}
    assert project(legacy,ui.SERAI_CATALOG_ID) is legacy
    v1={**legacy,"catalog_id":ui.SERAI_CATALOG_V1}
    assert project(v1,ui.SERAI_CATALOG_ID)["components"] == v1["components"]
    # Matching v2 reader gets the durable payload untouched.
    matrix = ui.native_table_matrix.set(True)
    try:
        assert project(v2,ui.SERAI_CATALOG_ID) is v2
    finally:
        ui.native_table_matrix.reset(matrix)
    # v2 to v1 strips additions and retains bound Table data/header once.
    v1out=project(v2,ui.SERAI_CATALOG_V1); n=by_id(v1out)
    assert "visible" not in n["list"] and "snap" not in n["list"]
    assert "role" not in n["text"] and "style" not in n["card"]
    assert n["table"]["component"]=="Column"
    headrow=n[n["table"]["children"][0]]
    assert len(headrow["children"])==2
    body=n[n["table"]["children"][1]]
    assert body["children"]["path"] == "/rows"
    assert n[body["children"]["componentId"]]["children"]["path"] == "."
    assert n["frame"]["children"]==["photo"]
    assert n["overlay"]["children"]==["photo","badge"]
    assert n["chart"]["component"]=="Table" and "header" not in n["chart"]
    assert n["boundChart"]["component"]=="Column"
    # v2 to Basic keeps bindings as relative template rows and readable literal chart text.
    basic=project(v2,None); b=by_id(basic)
    assert "catalog_id" not in basic
    assert b["table"]["component"]=="Column"
    assert b["boundChart"]["component"]=="Column"
    assert b["chart"]["component"]=="Text" and "A" in b["chart"]["text"]
    all_ids=[x["id"] for x in basic["components"]]
    assert len(all_ids)==len(set(all_ids))
    assert v2==original


def test_header_generated_ids_avoid_collisions_and_bad_ids_do_not_raise():
    card=sample()
    card["components"].extend([
        {"id":"table_header","component":"Text","text":"collision"},
        {"id":"table_header_a","component":"Text","text":"collision"},
        {"id":"", "component":"Text","text":"empty id"},
        {"component":"Text","text":"missing id"},
    ])
    out=project(card,ui.SERAI_CATALOG_V1)
    ids=[n.get("id") for n in out["components"] if isinstance(n.get("id"),str) and n.get("id")]
    assert len(ids)==len(set(ids))
    assert any(n.get("id")=="" for n in out["components"])
    assert any("id" not in n for n in out["components"])
