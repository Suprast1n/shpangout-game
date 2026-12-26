extends RefCounted
## Меню предлагает опоры по месту. Примерку проверяет тот же код Rust,
## который пересобирает проект после правки сечения или настила.
const Deck=preload("res://scripts/deck_surface.gd")
var yard
var rows: Array=[]
var controls:Dictionary={}
var knees:Dictionary={}
var apply: Button
var message: Label
var links: Array=[]
var by_id:Dictionary={}
var by_wall:Dictionary={}
var rails:Array=[]

## JSON.parse_string возвращает номера как float. При отправке в ядро
## восстанавливаем типы также у ссылок на опоры внутри маршрута.
static func typed(link:Dictionary) -> Dictionary:
	var value:=link.duplicate(true)
	for key in ["id","deck","index","knee_cm"]:
		if value.get(key)!=null: value[key]=int(value[key])
	if value.has("route"):
		for key in ["aft","fore","deck","girder","edge","slot","knee_cm","width_cm","lip_cm"]:
			if value.route.has(key): value.route[key]=int(value.route[key])
		if value.route.has("outer"): value.route.outer=value.route.outer.map(func(n):return int(n))
	return value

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
	for link in h.get("bindings",[]):
		var value:=typed(link)
		if value.kind=="rail": rails.append(value)
		if value.kind=="wall": by_wall[value.index]=value
		else: by_id[value.id]=value
	for p in y.b.data.blocks:
		if by_id.get(int(p.id),{}).get("kind")=="rail": continue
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
			var straight:=values.size()-1
			if beam and abs(p.axes[2])==3 and d.get("follow_hull",false):
				options.append("По погиби · "+str(d.name))
				values.append({"kind":"arch","id":p.id,"deck":i})
			if x<d.x[0] or x>d.x[1]: continue
			var distance:=absf(z-Deck.edge_height(d,x)+(float(d.thickness) if beam else 0.))
			if distance<gap:
				gap=distance
				best=values.size()-1 if d.camber>0. else straight
		var title:="Бимс" if beam else "Пиллерс"
		var length:float=(p.size[1] if beam else p.size[2])*0.01
		_row("%s №%d   ·   %.2f м"%[title,p.id,length],options,values,best)
		var menu:OptionButton=rows.back().menu
		controls[p.id]=menu
		if beam and values.any(func(v):return v.get("kind")=="arch"):
			var leg:=int(by_id.get(int(p.id),{}).get("knee_cm",0))
			var box:=VBoxContainer.new()
			y.form.add_child(box)
			rows.back().box=box
			var actions_row:=HBoxContainer.new()
			box.add_child(actions_row)
			y._button(actions_row,"К бимсу",look_at_beam.bind(p))
			var deck_button=y._button(actions_row,"Погибь",_open_deck.bind(menu,values))
			rows.back().deck_button=deck_button
			if p.material!="wood":
				var field:SpinBox=y._field("knee%d"%p.id,"Кницы · пара",leg,0.,minf(300.,floorf(length*50.)),1.)
				field.get_parent().reparent(box)
				field.suffix="см"
				field.tooltip_text="Длина и высота каждой кницы. 0 — без книц."
				field.value_changed.connect(func(_v):_refresh())
				knees[p.id]=field
			var report:=Label.new()
			report.add_theme_color_override("font_color",Color("67dec9"))
			box.add_child(report)
			rows.back().report=report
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
	var key:Dictionary=values[1]
	var value:Dictionary=by_wall.get(key.index,{}) if key.kind=="wall" else by_id.get(int(key.id),{})
	value=value.duplicate()
	value.erase("knee_cm")
	var pick:=maxi(0,values.find(value))
	var menu=yard._menu(options,_refresh,pick)
	rows.append({"menu":menu,"values":values,"best":best})

func _open_deck(menu:OptionButton,values:Array):
	yard._deck(int(values[menu.selected].deck))

func look_at_beam(p:Dictionary):
	yard.show_layer(1)
	var stage=yard.stage
	stage.target=Vector3((p.at[0]+p.size[0]*0.5)*0.01,p.at[2]*0.01,-(p.at[1]+p.size[1]*0.5)*0.01)
	stage.yaw=-PI*0.5
	stage.pitch=-0.08
	stage.extent=maxf(1.0,p.size[1]*0.0105)
	stage._camera()

func _highlight(p:Dictionary):
	var pts:=PackedVector3Array()
	var path:Dictionary=yard.stage.model.beams.get(str(int(p.id)),{})
	if path.is_empty():
		yard.stage._box(pts,yard.b.Select.bounds([p]))
	else:
		pts=yard.stage.model.DeckBeam.outline(path,p.size[2]*0.01)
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
	rails.clear()
	for row in rows: row.menu.select(0)
	_refresh()

func _refresh(_index:=0):
	links=[]
	for row in rows:
		var value:Dictionary=row.values[row.menu.selected].duplicate()
		if row.has("box"):
			row.box.visible=value.get("kind")=="arch"
			if row.box.visible:
				value.knee_cm=int(knees[value.id].value) if knees.has(value.id) else 0
				row.deck_button.text="Погибь %.0f см…"%(yard.e.hull.decks[value.deck].camber*100.)
				var path:Dictionary=yard.stage.model.beams.get(str(value.id),{})
				row.report.text="" if path.is_empty() else "По дуге %.3f м   ·   %.1f кг"%[path.length,path.mass]
		if not value.is_empty(): links.append(value)
	links.append_array(rails)
	apply.text="Применить   ·   %d"%links.size()
	var e=yard.e
	var draft:String=e.ship.edit_blueprint(e.canonical,JSON.stringify({"kind":"bindings","bindings":links}))
	apply.disabled=draft.is_empty() or draft==e.canonical
	for row in rows:
		if row.has("box") and row.box.visible:
			row.deck_button.disabled=draft!=e.canonical
			row.deck_button.tooltip_text="Сначала примените привязки" if row.deck_button.disabled else "Изменить профиль настила"
			row.report.visible=draft==e.canonical
	message.add_theme_color_override("font_color",yard.MUTED if draft!="" else Color("ffac8b"))
	if rows.is_empty() and rails.is_empty():
		message.text="Добавьте поперечный бимс, вертикальный пиллерс или переборку."
	elif draft.is_empty():
		message.text=e.ship.last_error()
	elif apply.disabled:
		message.text="Кницы задаются парой. Введите 0 см, чтобы снять обе." if links.any(func(v):return v.kind=="arch") else "Подбор ищет опоры в пределах 5 см от кромки палубы."
	else:
		message.text="Снятие связи сохранит текущие размеры."
		if links.any(func(v):return v.kind=="arch"):
			message.text="После применения можно менять погибь в профиле палубы."
		for old_link in e.hull.get("bindings",[]):
			if old_link.kind=="arch" and not links.any(func(v):return v.kind=="arch" and v.id==old_link.id):
				message.text="Бимс №%d выпрямится, кницы снимутся."%old_link.id
				break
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
