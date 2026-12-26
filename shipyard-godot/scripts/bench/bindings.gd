extends RefCounted
## Меню предлагает опоры по месту. Примерку проверяет тот же код Rust,
## который пересобирает проект после правки сечения или настила.
const Deck=preload("res://scripts/deck_surface.gd")
var yard
var rows: Array=[]
var controls:Dictionary={}
var apply: Button
var message: Label
var links: Array=[]

func setup(y):
	yard=y
	var h:Dictionary=y.e.hull
	y._note("ПРИВЯЗКИ К КОРПУСУ",y.GOLD)
	y._button(y.form,"Вернуться к набору",y._show_bindings.bind(false))
	y._note("Бимс тянется до бортов. Верх стоек остаётся на месте. Нажмите на деталь в 3D для выбора опоры.")
	var actions=y._line()
	y._button(actions,"Подобрать по месту",suggest)
	y._button(actions,"Снять все",clear)
	apply=y._button(y.form,"Применить",commit,true)
	message=y._note("")
	var decks:Array=h.get("decks",[])
	for p in y.b.data.blocks:
		var beam:bool=p.kind=="beam" and abs(p.axes[0])==2
		var foot:bool=p.kind=="pillar" and abs(p.axes[0])==3 and p.get("tip",[0,0])==[0,0]
		if not beam and not foot: continue
		var x:float=(p.at[0]+p.size[0]*0.5)*0.01
		var z:float=(p.at[2]+(p.size[2] if beam else 0))*0.01
		var options:=["Свободно"]
		var values:=[{}]
		var best:=0
		var gap:=0.050001
		var kind:="beam" if beam else "foot"
		if beam:
			options.append("По бортам · свой Z")
			values.append({"kind":kind,"id":p.id,"deck":null})
		for i in decks.size():
			var d:Dictionary=decks[i]
			options.append(("Под · " if beam else "На · ")+str(d.name))
			values.append({"kind":kind,"id":p.id,"deck":i})
			if x<d.x[0] or x>d.x[1]: continue
			var distance:=absf(z-Deck.edge_height(d,x)+(float(d.thickness) if beam else 0.))
			if distance<gap:
				gap=distance
				best=values.size()-1
		var title:="Бимс" if beam else "Пиллерс"
		var length:float=(p.size[1] if beam else p.size[2])*0.01
		_row("%s №%d   ·   %.2f м"%[title,p.id,length],options,values,best)
		var menu:OptionButton=rows.back().menu
		controls[p.id]=menu
		menu.tooltip_text="X %.2f м    Y %.2f м    Z %.2f м"%[x,(p.at[1]+p.size[1]*0.5)*0.01,p.at[2]*0.01]
		menu.mouse_entered.connect(_highlight.bind(p))
		menu.mouse_exited.connect(_unmark)
	var parts:Array=h.get("parts",[])
	for i in parts.size():
		var p:Dictionary=parts[i]
		if p.kind!="wall": continue
		var cross:bool=p.a[0]==p.b[0]
		var label:="X %.2f"%p.a[0] if cross else "Y %.2f"%p.a[1]
		var full:bool=cross and p.a[1]*p.b[1]<0. and minf(p.a[2],p.b[2])<=0.01 and maxf(p.a[2],p.b[2])>=y.e._depth()-0.01
		_row("Переборка №%d   ·   %s м"%[i+1,label],["Свободно","По сечению" if cross else "На всю высоту"],[{},{"kind":"wall","index":i}],int(full))
	_refresh()

func _row(title:String,options:Array,values:Array,best:int):
	yard._note(title,yard.GOLD)
	var pick:=0
	for link in yard.e.hull.get("bindings",[]):
		var value:Dictionary=link.duplicate()
		for key in ["id","deck","index"]:
			if value.get(key)!=null: value[key]=int(value[key])
		var i:=values.find(value)
		if i>0: pick=i
	var menu=yard._menu(options,_refresh,pick)
	rows.append({"menu":menu,"values":values,"best":best})

func _highlight(p:Dictionary):
	var pts:=PackedVector3Array()
	yard.stage._box(pts,yard.b.Select.bounds([p]))
	yard.stage._lines(yard.highlight,pts,yard.GOLD,true)

func _unmark():
	yard.highlight.mesh=null

func focus_member(id:int):
	if controls.has(id):
		var menu:OptionButton=controls[id]
		yard.scroller.scroll_vertical=maxi(0,roundi(menu.global_position.y-yard.form.global_position.y-90.))
		menu.grab_focus()
		_highlight(yard.b._find(id))

func suggest():
	for row in rows:
		if row.menu.selected==0: row.menu.select(row.best)
	_refresh()

func clear():
	for row in rows: row.menu.select(0)
	_refresh()

func _refresh(_index:=0):
	links=[]
	for row in rows:
		if row.menu.selected>0: links.append(row.values[row.menu.selected])
	apply.text="Применить   ·   %d"%links.size()
	var e=yard.e
	var draft:String=e.ship.edit_blueprint(e.canonical,JSON.stringify({"kind":"bindings","bindings":links}))
	apply.disabled=draft.is_empty() or draft==e.canonical
	message.add_theme_color_override("font_color",yard.MUTED if draft!="" else Color("ffac8b"))
	if rows.is_empty():
		message.text="Добавьте поперечный бимс, вертикальный пиллерс или переборку."
	elif draft.is_empty():
		message.text=e.ship.last_error()
	elif apply.disabled:
		message.text="Подбор ищет опоры в пределах 5 см от кромки палубы."
	else:
		message.text="Снятие связи сохранит текущие размеры."
		var shape:Dictionary=JSON.parse_string(draft)
		for p in shape.get("workbench",{}).get("blocks",[]):
			if p.kind!="beam": continue
			var old:Dictionary=yard.b._find(int(p.id))
			if old.size[1]!=p.size[1]:
				message.text="Бимс №%d    %.2f → %.2f м"%[p.id,old.size[1]*0.01,p.size[1]*0.01]
				break

func commit():
	if not apply.disabled:
		yard.e._edit_plan({"kind":"bindings","bindings":links})
