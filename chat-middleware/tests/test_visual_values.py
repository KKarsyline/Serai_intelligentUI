"""Integration coverage for author supplied visual values in A2UI Express."""
from services import inline_ui as ui


def compile_card(source, catalog_id=None):
    stream=ui.InlineUIStream(catalog_id=catalog_id or ui.SERAI_CATALOG_ID)
    for i in range(0,len(source),17):
        stream.feed(source[i:i+17],0)
    stream.finish(0)
    assert len(stream.cards)==1
    return stream.cards[0]


def test_icon_variants_and_text_compile_together():
    card=compile_card('''<a2ui>
surface("icons")
$/symbol = "palette"
a = Icon("palette")
b = Icon("cloud")
c = Icon("motion_photos_on")
d = Icon("storage")
e = Icon("moon.stars.fill")
f = Icon("made.up.glyph")
g = Icon({svgPath:"M0 0 L10 10 Z"})
h = Icon($/symbol)
copy = Text("Palette cloud motion storage moon stars unknown custom and bound icon samples")
root = Column([a,b,c,d,e,f,g,h,copy])
</a2ui>''')
    nodes={n['id']:n for n in card['components']}
    assert all(key in nodes for key in [*"abcdefgh","copy"])
    assert nodes['root']['component']=='Column'
    assert nodes['copy']['text'].startswith('Palette')


def test_visual_value_fallbacks_remain_readable_and_password_projects_safely():
    card=compile_card('''<a2ui>
surface("fallbacks")
$/secret = "dont-show"
unknown_role = Text("Keep this title",role="mystery")
unknown_card = Card(Text("Content"),style="neon")
aligned = Row([Text("A"),Text("B")],align="center",justify="spaceBetween")
frame = Frame(Text("Frame"),aspect=1.5,align="upperRight")
image = Image("https://example.com/a.png",fit="pixelated")
chart = Chart(kind="scatter",data=[["A",1]])
unknown_chart = Chart(kind="radial",data=[["A",1]])
secret = TextField(label="Password",value=$/secret,variant="password")
root = Column([unknown_role,unknown_card,aligned,frame,image,chart,unknown_chart,secret])
</a2ui>''')
    nodes={n['id']:n for n in card['components']}
    assert nodes['root']['component']=='Column'
    assert nodes['unknown_role']['text']=='Keep this title'
    assert nodes['unknown_card']['component']=='Card'
    assert nodes['aligned']['component']=='Row'
    assert nodes['frame']['component']=='Frame'
    assert nodes['image']['component']=='Image'
    assert nodes['chart']['component']=='Chart'
    assert nodes['unknown_chart']['component']=='Chart'
    assert nodes['secret']['component']=='TextField'
    # A lower catalog projection must never expose a typed password value.
    import json
    from services import inline_ui_store as store
    token=ui.client_catalog.set(None)
    try:
        lowered=store.project_card(card)
    finally:
        ui.client_catalog.reset(token)
    field = next(n for n in lowered['components'] if n['id']=='secret')
    assert field['variant']=='obscured' and field['value']=={'@path':'/secret'}
    assert all(n.get('text')!='dont-show' for n in lowered['components'])


def test_mounted_body_keeps_existing_children_until_replacement_is_complete():
    stream = ui.InlineUIStream(catalog_id=ui.SERAI_CATALOG_ID)
    stream.feed('<a2ui>\nsurface("report")\na=Text("header")\nb=Chart(kind="line",data=[["M",3]])\nbody=Column([a,b])\nroot=Card(body)\n</a2ui>',0)
    def children():
        return next(n["children"] for n in stream.cards[0]["components"] if n["id"]=="body")
    assert children()==["a","b"]
    for token in ['<a2ui>\nsurface("report")\nbody=Column([a,Text("', 'new', ' section']:
        stream.feed(token,0)
        assert children()==["a","b"]
    stream.feed('"),b])\n</a2ui>',0)
    assert children()[0]=="a" and children()[-1]=="b" and len(children())==3
    stream.feed('<a2ui>\nsurface("report")\nbody=Column([a])\n</a2ui>',0)
    stream.finish(0)
    assert children()==["a"]  # A real removal is accepted.
