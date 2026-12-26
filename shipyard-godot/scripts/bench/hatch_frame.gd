extends "res://scripts/bench/long_run.gd"
## На время примерки скрываем только те целые бимсы, которые будут подрезаны.
var hidden:Array=[]
var through:OptionButton
var casing:CheckBox
var shaft:=false
var overhead:CheckBox
var camera_before:Dictionary={}

func close():
	restore()
	if not camera_before.is_empty():
		overhead.set_pressed_no_signal(false)
		_view(false)

func _view(on:bool):
	var stage=yard.stage
	if on:
		camera_before={"target":stage.target,"pitch":stage.pitch,"yaw":stage.yaw,"extent":stage.extent}
		yard.show_layer(1)
		_center()
	else:
		for key in camera_before: stage.set(key,camera_before[key])
		camera_before.clear()
		stage._camera()
		yard.layers()

func upper_level()->float:
	var decks:Array=yard.e.hull.decks
	var level:float=decks[deck.selected].edge_z[1]
	return maxf(level,decks[through.selected].edge_z[1]) if shaft else level

func _center():
	var stage=yard.stage
	var z:=upper_level()
	stage.target=Vector3(yard._v("x_cm")*0.01,z,-yard._v("y_cm")*0.01)
	stage.pitch=1.48
	stage.yaw=0.
	stage.extent=maxf(yard._v("length_cm")*0.017,yard._v("breadth_cm")*0.028)+1.8
	stage._camera()

func isolated() -> bool:
	return is_instance_valid(overhead) and overhead.button_pressed and saved==yard.e.canonical

func restore():
	for node in hidden:
		if is_instance_valid(node): node.show()
	hidden.clear()

func setup(y):
	yard=y
	saved=y.e.canonical
	shaft=y.shaft_mode
	y._note("СКВОЗНАЯ ШАХТА" if shaft else "ОБРАМЛЕНИЕ ЛЮКА",y.GOLD)
	var actions=y._line()
	y._button(actions,"Назад",y._show_beam_run.bind(false))
	apply=y._button(actions,"Применить",commit,true)
	apply.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	apply.disabled=true
	var decks:Array=y.e.hull.get("decks",[])
	if decks.is_empty():
		y._note("Сначала уложите палубу.")
		y._button(y.form,"К палубам",y.open_page.bind(2))
		timer.free()
		return
	timer.one_shot=true
	timer.wait_time=0.16
	timer.timeout.connect(preview)
	y.form.add_child(timer)
	var labels:Array=decks.map(func(d):return "%s   ·   %.2f м"%[d.name,d.edge_z[1]])
	var preferred:=0
	for i in decks.size():
		if decks[i].has("hatch"):
			preferred=i
			break
		if decks[i].edge_z[1]<y.e._depth()-0.02 and decks[i].edge_z[1]>decks[preferred].edge_z[1]: preferred=i
	if shaft:
		var low:=preferred
		for i in decks.size():
			var z:float=decks[i].edge_z[1]
			if z<y.e._depth()-0.02 and z>decks[preferred].edge_z[1]: preferred=i
			if z<decks[low].edge_z[1]: low=i
		deck=y._menu(labels.map(func(v):return "От · "+v),choose,preferred)
		through=y._menu(labels.map(func(v):return "До · "+v),_through,low)
		casing=CheckBox.new()
		casing.text="Стальная выгородка"
		casing.toggled.connect(changed)
		y.form.add_child(casing)
	else: deck=y._menu(labels,choose,preferred)
	overhead=CheckBox.new()
	overhead.text="Вид сверху без верхнего набора"
	overhead.toggled.connect(_view)
	y.form.add_child(overhead)
	info=y._note("",NORMAL)
	issues=y._menu([],Callable(),-1)
	issues.hide()
	_number("x_cm","Центр X",0,-100000,100000,"см")
	_number("y_cm","От оси Y",0,-100000,100000,"см")
	_number("length_cm","Длина выреза",300,40,10000,"см")
	_number("breadth_cm","Ширина выреза",200,40,10000,"см")
	y._note("Стальная обвязка",y.GOLD)
	_number("width_cm","Полка",16,2,150,"см")
	_number("height_cm","Под настилом",36,3,250,"см")
	_number("lip_cm","Комингс",0 if shaft else 25,0,150,"см")
	_number("gauge_mm","Толщина",8,1,80,"мм")
	if shaft: y._note("Одинаковые палубы дают один открытый проём. Разные — шахту через все промежуточные настилы. Крышек в шахте нет.")
	else: y._note("Бирюзовым показаны полубимсы, золотым — обвязка. Высота комингса 0 оставляет обвязку вровень с настилом.")
	choose(preferred)
	preview()

func _through(_i:int):
	if isolated(): yard.layers()
	changed()

func choose(i:int):
	var d:Dictionary=yard.e.hull.decks[i]
	var hatch:Dictionary={} if shaft else d.get("hatch",{})
	for axis in ["x","y"]:
		var size_key:="length_cm" if axis=="x" else "breadth_cm"
		var pos_key:String=axis+"_cm"
		var ends:Array=hatch.get(axis,d.x if axis=="x" else [0.,0.])
		var length:int=roundi((ends[1]-ends[0])*100.)
		yard.fields[pos_key].value=roundi(ends[0]*100.)+floori(length*0.5)
		if not hatch.is_empty(): yard.fields[size_key].value=length
		for key in [pos_key,size_key]: yard.fields[key].editable=hatch.is_empty()
	if isolated():
		yard.layers()
		_center()
	changed()

func changed(_v=0):
	restore()
	super.changed()

func preview():
	if not is_instance_valid(timer) or not timer.is_inside_tree() or saved!=yard.e.canonical: return
	timer.stop()
	restore()
	var y=yard
	y.highlight.mesh=null
	command={"kind":"hatch_frame","deck":deck.selected}
	if shaft:
		command={"kind":"shaft","deck":deck.selected,"through":through.selected,"casing":casing.button_pressed}
	if isolated() and yard.layer==1: _center()
	for key in ["x_cm","y_cm","length_cm","breadth_cm","width_cm","height_cm","lip_cm","gauge_mm"]:
		command[key]=int(y._v(key))
	var result:String=y.e.ship.edit_blueprint(saved,JSON.stringify(command))
	apply.disabled=result.is_empty()
	info.add_theme_color_override("font_color",SKIP if apply.disabled else NORMAL)
	report={}
	if apply.disabled:
		info.text=y.e.ship.last_error()
		return
	var draft:Dictionary=JSON.parse_string(result)
	var data:Dictionary=JSON.parse_string(y.e.ship.yard_geometry(result))
	var ids:Dictionary={}
	var targets:Dictionary={}
	for i in draft.decks.size():
		var count:int=draft.decks[i].get("shafts",[]).size()
		if shaft and count>y.e.hull.decks[i].get("shafts",[]).size(): targets[i]=count
	if not shaft: targets[deck.selected]=0
	for link in draft.bindings:
		if link.kind!="rail" or link.route.type not in ["half","rim"]: continue
		var index:=int(link.route.deck)
		if targets.get(index,-1)==link.route.get("slot",0):
			ids[int(link.id)]=link.route.type
	var halves:=0
	report={"placed":[],"paths":data.get("beams",{})}
	for p in draft.workbench.blocks:
		if not ids.has(int(p.id)): continue
		p.rim=ids[int(p.id)]=="rim"
		if not p.rim:
			halves+=1
			var node=y.stage.model.meshes.get("arch%d"%p.id)
			if node and node.visible:
				hidden.append(node)
				node.hide()
		report.placed.append(p)
	if shaft and command.casing:
		report.walls=draft.parts.slice(-4)
	info.text="Вырез %.2f × %.2f м\nПодрезка бимсов · %d   /   обвязка · 4"%[command.length_cm*0.01,command.breadth_cm*0.01,halves/2]
	if shaft:
		info.text="%.2f × %.2f м   ·   палуб %d\nПодрезка бимсов · %d"%[command.length_cm*0.01,command.breadth_cm*0.01,targets.size(),halves/2]
	y.e._status.text="Примерка шахты. Esc отменяет все вырезы." if shaft else "Примерка люка. Esc возвращает исходный настил и бимсы."
	draw_preview()

func commit():
	if apply.disabled or saved!=yard.e.canonical or not timer.is_stopped(): return
	restore()
	yard.e._edit_plan(command)
	if yard.e.canonical!=saved:
		yard.series_edit=false
		if shaft:
			yard.e._status.text="Шахта готова. Выгородка видна на слое «Без палуб». Ctrl+Z отменяет всю операцию." if command.casing else "Открытый проём готов. Ctrl+Z отменяет всю операцию."
			if command.casing: yard.show_layer(2)
			return
		yard.e._status.text="Проём обрамлён. Ctrl+Z вернёт исходный настил и бимсы."
	else: info.text=yard.e._status.text
