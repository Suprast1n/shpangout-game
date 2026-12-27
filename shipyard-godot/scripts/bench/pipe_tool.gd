extends RefCounted
## Черновик живёт до применения. Выход из инструмента восстанавливает исходную трассу.
const Pipes=preload("res://scripts/bench/steam_pipes.gd")
var y
var saved:String
var boilers:Array
var engines:Array
var source:OptionButton
var target:OptionButton
var points:OptionButton
var diameter:SpinBox
var opened:=CheckBox.new()
var header:=CheckBox.new()
var coords:Array[SpinBox]=[]
var via:Array=[]
var summary:Label
var apply:Button
var remove:Button

func setup(yard):
	y=yard
	saved=y.e.canonical
	y._button(y.form,"‹  Механизмы",y._show_pipes.bind(false))
	boilers=y.b.data.blocks.filter(func(b):return b.kind=="boiler")
	engines=y.b.data.blocks.filter(func(b):return b.kind=="steamengine")
	if boilers.is_empty() or engines.is_empty():
		y._note("Сначала установите котёл и паровую машину.")
		return
	var title:=func(b):return "№%d  ·  %s"%[b.id,b.name]
	source=y._menu(boilers.map(title),_load)
	target=y._menu(engines.map(title),_load)
	header.text="Общий коллектор машины"
	header.tooltip_text="Объединить проложенные подводы этой машины. Обратные клапаны не дадут пару уйти в повреждённую ветвь."
	header.toggled.connect(_preview)
	y.form.add_child(header)
	summary=y._note("",y.GOLD)
	diameter=y._field("bore","Диаметр, мм",80.,15.,350.,1.)
	diameter.value_changed.connect(_preview)
	opened.text="Открыть вентиль при спуске"
	opened.toggled.connect(_preview)
	y.form.add_child(opened)
	points=y._menu(["Прямая"],_select)
	for axis in 3:
		var field:SpinBox=y._field("pipe%d"%axis,["X  ·  к носу","Y  ·  вправо","Z  ·  высота"][axis],0.,0. if axis==2 else -1500.)
		coords.append(field)
		field.value_changed.connect(_move)
	var row:HBoxContainer=y._line()
	y._button(row,"+ Точка",_insert)
	remove=y._button(row,"Удалить",_remove)
	y._button(row,"Прямая",_straight)
	apply=y._button(y.form,"Проложить трубу",_apply,true)
	y._note("ЛКМ перемещает выбранную точку на высоте Z. Новая точка вставляется после неё. Esc отменяет черновик.")
	y.stage.placement=_pick
	_load()

func _match_link(links:Array)->Dictionary:
	var a:int=boilers[source.selected].id
	var b:int=engines[target.selected].id
	for link in links:
		if link.channel=="steam" and link.a in [a,b] and link.b in [a,b]: return link
	return {}

func _load(_index:=0):
	var link:=_match_link(y.b.data.links)
	var pipe:Dictionary=link.get("pipe",{})
	diameter.set_value_no_signal(pipe.get("diameter_mm",80))
	opened.set_pressed_no_signal(pipe.get("open",true))
	var engine:int=engines[target.selected].id
	header.set_pressed_no_signal(y.b.data.links.any(func(l):
		return engine in [l.a,l.b] and l.get("pipe",{}).get("header",false)))
	via=pipe.get("via_cm",[]).duplicate(true)
	_update_points(0)

func _update_points(index:int):
	points.clear()
	if via.is_empty(): points.add_item("Прямая между штуцерами")
	for i in via.size(): points.add_item("Точка %d из %d"%[i+1,via.size()])
	points.disabled=via.is_empty()
	remove.disabled=via.is_empty()
	points.select(clampi(index,0,points.item_count-1))
	_select(points.selected)

func _path()->PackedVector3Array:
	return Pipes.route(boilers[source.selected],engines[target.selected],via,header.button_pressed)

func _select(i:int):
	var path:=_path()
	var p:=path[0].lerp(path[-1],0.5) if via.is_empty() else path[i+1]
	for axis in 3:
		coords[axis].editable=not via.is_empty()
		coords[axis].set_value_no_signal(p[axis])
	_preview()

func _insert():
	if via.size()>=64: return
	var path:=_path()
	var i:=0 if via.is_empty() else points.selected+1
	var p:=path[i].lerp(path[i+1],0.5)*100.
	via.insert(i,[roundi(p.x),roundi(p.y),roundi(p.z)])
	_update_points(i)

func _remove():
	var i:=points.selected
	via.remove_at(i)
	_update_points(i)

func _straight():
	via.clear()
	_update_points(0)

func _pick(pixel:Vector2):
	var p=y.stage._point(pixel,2,coords[2].value*100.)
	if p==null: return
	if via.is_empty(): _insert()
	coords[0].set_value_no_signal(p.x*0.01)
	coords[1].set_value_no_signal(p.y*0.01)
	_move()

func _move(_value:=0.):
	if via.is_empty(): return
	via[points.selected]=coords.map(func(field):return roundi(field.value*100.))
	_preview()

func _links()->Array:
	var links:Array=y.b.data.links.duplicate(true)
	var link:=_match_link(links)
	if link.is_empty():
		link={"a":boilers[source.selected].id,"b":engines[target.selected].id,"channel":"steam"}
		links.append(link)
	link.pipe={"diameter_mm":int(diameter.value),"open":opened.button_pressed,"via_cm":via.duplicate(true)}
	var engine:int=engines[target.selected].id
	for l in links:
		if l.has("pipe") and engine in [l.a,l.b]:
			if header.button_pressed: l.pipe.header=true
			else: l.pipe.erase("header")
	return links

func _preview(_value=null):
	var path:=_path()
	var length:=0.
	var valid:=true
	for i in path.size()-1:
		var d:=path[i].distance_to(path[i+1])
		if d<0.049999: valid=false
		length+=d
	apply.disabled=not valid
	summary.text="Трасса  %.2f м   ·   Ø %d мм"%[length,diameter.value] if valid else "Между точками нужно 5 см"
	var key:=Vector2i(boilers[source.selected].id,engines[target.selected].id)
	y.stage.model.pipes.rebuild(y.stage.blocks,_links(),y.stage.cut,key,points.selected if not via.is_empty() else -1)

func _apply():
	if saved!=y.e.canonical: return
	var data:Dictionary=y.b.data.duplicate(true)
	data.links=_links()
	y.b._commit(data)
	if saved!=y.e.canonical: y._show_pipes(false)
