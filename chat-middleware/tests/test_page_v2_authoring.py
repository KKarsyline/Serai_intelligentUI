import pytest
from a2ui.inference_formats.express.compiler import ExpressCompiler
from services import inline_ui as ui


def test_compact_syntax_and_catalog_isolation():
    compiler = ExpressCompiler(ui._format(ui.SERAI_CATALOG_ID).catalogs)
    payload = compiler.compile('''
surface("dashboard")
$/points=[["Mon",4],["Tue",-2]]
icon=Icon({svgPath:"M2 2h20v20H2Z"})
badge=Text("New",role="label")
cover=Frame(Overlay(icon,badge,align="topTrailing"),aspect="3:2",edge="full")
cards=List([Text("A"),Text("B")],direction="horizontal",visible=1.2,snap=true)
prices=Table(rows=[["Tea","8"]],header=["Item","Price"])
plot=Chart(kind="line",data=$/points)
root=Card(Column([cover,cards,prices,plot]),style="plain")
''')
    nodes=payload[0].create_surface.components
    assert any(n["component"]=="Overlay" and n["layer"]=="badge" for n in nodes)
    assert next(n for n in nodes if n["id"]=="cards")["visible"]==1.2
    assert next(n for n in nodes if n["id"]=="plot")["data"]=={"@path":"/points"}
    assert payload[0].create_surface.catalog_id==ui.SERAI_CATALOG_ID
    for old in (None, ui.SERAI_CATALOG_V1):
        with pytest.raises(ValueError):
            ExpressCompiler(ui._format(old).catalogs).compile('root = Frame(Text("x"),aspect=2)')


def test_guides_share_entrypoint_without_extent_suggestions():
    guide = ui.guide(1, 2, ui.SERAI_CATALOG_ID)
    assert "SF Symbols" in guide
    assert "SF Symbols" not in ui.guide(1, 2, ui.SERAI_CATALOG_V1)
    for text in (guide, ui.TURN_INSTRUCTION, ui.authoring_tool(1,2)["function"]["description"]):
        assert all(hint not in text for hint in ("小卡片","本地小工具","a small local","Choose its scope","multi-section page"))
