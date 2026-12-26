extends VBoxContainer
const LengthInput := preload("res://scripts/bench/length_input.gd")

signal selected(index: int)
signal edited(edit: Dictionary)
var design := {}
var index := -1
var menu := OptionButton.new()
var name_box := LineEdit.new()
var fields := {}
var apply := Button.new()
var add_point := Button.new()
var straight := CheckButton.new()
var follow_hull := CheckButton.new()
var railings := CheckButton.new()
var wood_finish := CheckButton.new()
var promenade := CheckButton.new()
var glass_from := SpinBox.new()
var glass_to := SpinBox.new()
var promenade_row := HFlowContainer.new()
var saloon := CheckButton.new()
var saloon_row := HFlowContainer.new()
var saloon_at := SpinBox.new()
var saloon_side := OptionButton.new()
var door_panels := OptionButton.new()
var door_handle := OptionButton.new()
var door_color := ColorPickerButton.new()
const DeckSurface := preload("res://scripts/deck_surface.gd")
var remove := Button.new()
var fields_rows := []
var applying_new := false
var hold := false
var hatch_on := CheckButton.new()
var scuppers := CheckButton.new()
var hatch_fields := {}
var hatch_row := HFlowContainer.new()

func _ready() -> void:
	var bar := HFlowContainer.new()
	add_child(bar)
	bar.add_child(menu)
	menu.name="DeckList"
	menu.item_selected.connect(_pick)
	var create := Button.new()
	create.name="NewDeck"
	create.text="+ Палуба"
	create.pressed.connect(_new_form)
	bar.add_child(create)
	bar.add_child(remove)
	remove.text="Удалить палубу"
	remove.pressed.connect(func():
		if index>=0 and not applying_new:
			edited.emit({"kind":"deck_remove","index":index}))
	bar.add_child(apply)
	apply.name="ApplyDeck"
	apply.text="Установить / применить"
	apply.pressed.connect(_apply)
	add_point.name="AddDeckPoint"
	add_point.pressed.connect(_add_point)
	bar.add_child(add_point)
	straight.name="StraightDeck"
	straight.text="Прямые участки"
	straight.tooltip_text="Постоянный уклон между двумя соседними точками. Снимите для плавного профиля."
	straight.toggled.connect(func(_value):
		if not applying_new and index>=0:
			_apply())
	bar.add_child(straight)
	var toggles := HFlowContainer.new()
	add_child(toggles)
	for item in [[follow_hull,"Подогнать к бортам", "По сечениям корпуса на высоте кромки, вместо прямых краёв."],
		[railings,"Бортовые леера","Леера строятся по обеим кромкам настила."],
		[wood_finish,"Деревянный настил","Доски поверх несущей палубы."]]:
		var button: CheckButton = item[0]
		button.text=item[1]
		button.tooltip_text=item[2]
		toggles.add_child(button)
	bar.add_child(name_box)
	name_box.placeholder_text="Название палубы"
	name_box.custom_minimum_size.x=168
	for row_specs in [
		[["aft","X начало"],["fore","X конец"],["width","Ширина (прямой настил)"],["thickness","Лист"]],
		[["z0","Корма Z"],["z1","Середина Z"],["z2","Нос Z"],["camber","Погибь"]]
	]:
		var row := HFlowContainer.new()
		fields_rows.append(row)
		add_child(row)
		for spec in row_specs:
			var title := Label.new()
			title.text=spec[1]
			row.add_child(title)
			var spin := SpinBox.new()
			spin.min_value=-3000.0
			spin.max_value=3000.0
			spin.step=0.001 if spec[0]=="thickness" else 0.01
			spin.suffix="м"
			spin.custom_minimum_size.x=100
			row.add_child(spin)
			LengthInput.bind(spin,1.0,true)
			fields[spec[0]]=spin
	fields["camber"].min_value=0.0
	fields["thickness"].min_value=0.003
	fields["width"].min_value=0.7
	add_child(hatch_row)
	hatch_row.add_child(hatch_on)
	hatch_on.name="ProfileHatch"
	hatch_on.text="Люк в настиле"
	hatch_on.toggle_mode=true
	hatch_on.tooltip_text="Прямоугольный вырез в выбранной палубе. Чтобы установить, нажмите «Установить / применить»."
	hatch_on.toggled.connect(func(on): _hatch_controls(on))
	for spec in [["x","Центр X"],["y","Центр Y"],["l","Длина"],["w","Ширина"]]:
		var tag := Label.new()
		tag.text=spec[1]
		hatch_row.add_child(tag)
		var spin := SpinBox.new()
		spin.min_value=-3000.0 if spec[0] in ["x","y"] else 0.4
		spin.max_value=3000.0 if spec[0] in ["x","y"] else 20.0
		spin.step=0.01
		spin.suffix="м"
		spin.custom_minimum_size.x=96.0
		hatch_row.add_child(spin)
		LengthInput.bind(spin,1.0,true)
		hatch_fields[spec[0]]=spin
	promenade.name="DeckPromenade"
	promenade.text="Бортовой променад"
	promenade.tooltip_text="Навес и поручни вдоль обеих кромок выбранной палубы. Контур остаётся частью твоего корпуса."
	add_child(promenade)
	promenade.toggled.connect(func(on: bool): _promenade_controls(on))
	add_child(promenade_row)
	for item in [[glass_from,"Стёкла от", "GlassFrom"],[glass_to,"до", "GlassTo"]]:
		var tag:=Label.new()
		tag.text=item[1]
		promenade_row.add_child(tag)
		var field: SpinBox=item[0]
		field.name=item[2]
		field.min_value=0.0
		field.max_value=100.0
		field.step=1.0
		field.suffix="%"
		field.custom_minimum_size.x=96.0
		promenade_row.add_child(field)
	var span_label:=Label.new()
	span_label.text="От кормы к носу · одинаковые границы — весь борт открыт"
	promenade_row.add_child(span_label)
	glass_from.value_changed.connect(func(lo: float):
		if lo>glass_to.value: glass_to.set_value_no_signal(lo))
	glass_to.value_changed.connect(func(hi: float):
		if hi<glass_from.value: glass_from.set_value_no_signal(hi))
	promenade_row.hide()

	saloon.name="PromenadeSaloon"
	saloon.text="Салон с дверью на променад"
	saloon.tooltip_text="Небольшой салон, в который можно зайти после спуска. Оставьте свободное место рядом с грузовыми люками."
	add_child(saloon)
	saloon.toggled.connect(func(on: bool): _saloon_controls(on))
	add_child(saloon_row)
	var where_:=Label.new()
	where_.text="Салон от кормы"
	saloon_row.add_child(where_)
	saloon_at.name="SaloonAt"
	saloon_at.min_value=5.0
	saloon_at.max_value=95.0
	saloon_at.step=1.0
	saloon_at.suffix="%"
	saloon_at.custom_minimum_size.x=96.0
	saloon_row.add_child(saloon_at)
	var menus := [
		[saloon_side,"SaloonSide",["Правый борт","Левый борт"]],
		[door_panels,"SaloonDoorPanels",["Гладкая дверь","Одна филёнка","Две филёнки"]],
		[door_handle,"SaloonDoorHandle",["Круглая ручка","Ручка-рычаг","Ручка-скоба"]],
	]
	for item in menus:
		var list: OptionButton=item[0]
		list.name=item[1]
		for caption: String in item[2]:
			list.add_item(caption)
		saloon_row.add_child(list)
	door_color.name="SaloonDoorColor"
	door_color.custom_minimum_size=Vector2(45.,26.)
	door_color.edit_alpha=false
	door_color.tooltip_text="Цвет полотна и филёнок"
	saloon_row.add_child(door_color)
	saloon.hide()
	saloon_row.hide()

	scuppers.name="DeckScuppers"
	scuppers.text="Шпигаты в фальшбортах"
	scuppers.tooltip_text="Автоматический сток через низкие крайние бортовые панели плоского настила. Обратная створка не пускает море внутрь."
	add_child(scuppers)
	scuppers.toggled.connect(func(on: bool): edited.emit({"kind":"deck_scuppers","enabled":on}))
	var hint := Label.new()
	hint.text="«Бок»: точки кромки по длине. «Сечение»: верх в центре выше кромок на величину погиби. Для прогулки выберите палубу здесь."
	hint.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	add_child(hint)

func set_hull(h: Dictionary) -> void:
	if hold:
		return
	design=h
	scuppers.set_pressed_no_signal(h.get("deck_scuppers",false))
	var decks: Array = h.get("decks",[])
	menu.clear()
	for i in decks.size():
		menu.add_item(decks[i].name,i)
	if applying_new and decks.size()>index:
		applying_new=false
	elif applying_new:
		return
	if decks.is_empty():
		menu.add_item("Палуб пока нет")
		menu.disabled=true
		index=-1
	else:
		menu.disabled=false
		_pick(clampi(index,0,decks.size()-1))
	_controls()

func _controls() -> void:
	var enabled := index>=0
	apply.disabled=not enabled
	remove.disabled=not enabled or applying_new
	name_box.editable=enabled
	straight.disabled=not enabled
	follow_hull.disabled=not enabled
	railings.disabled=not enabled or promenade.button_pressed
	promenade.disabled=not enabled
	_promenade_controls(promenade.button_pressed)
	wood_finish.disabled=not enabled
	hatch_on.disabled=not enabled
	_hatch_controls(hatch_on.button_pressed)
	var n := 3
	var decks: Array=design.get("decks",[])
	if enabled and not applying_new and index<decks.size():
		n=DeckSurface.controls(decks[index]).size()
	add_point.text="+ точка (%d)" % n
	add_point.disabled=not enabled or applying_new or n>=DeckSurface.MAX_PROFILE_POINTS
	for key in fields:
		fields[key].editable=enabled

func _promenade_controls(enabled: bool) -> void:
	promenade_row.visible=enabled and index>=0
	glass_from.editable=enabled and index>=0
	glass_to.editable=enabled and index>=0
	railings.disabled=enabled or index<0
	saloon.visible=enabled and index>=0
	_saloon_controls(saloon.button_pressed)


func _saloon_controls(enabled: bool) -> void:
	saloon_row.visible=enabled and promenade.button_pressed and index>=0



func _hatch_controls(on: bool) -> void:
	for field in hatch_fields.values():
		field.editable=on and index>=0

func _pick(i: int) -> void:
	var decks: Array = design.get("decks",[])
	if i<0 or i>=decks.size():
		return
	index=i
	applying_new=false
	menu.select(i)
	_values(decks[i])
	_controls()
	selected.emit(i)

func _values(d: Dictionary) -> void:
	name_box.text=d.name
	straight.set_pressed_no_signal(d.get("straight",false))
	follow_hull.set_pressed_no_signal(d.get("follow_hull",false))
	railings.set_pressed_no_signal(d.get("guardrails",false))
	wood_finish.set_pressed_no_signal(d.get("planked",false))
	promenade.set_pressed_no_signal(d.has("promenade"))
	var glazed: Array=d.get("promenade",[45,100])
	glass_from.set_value_no_signal(float(glazed[0]))
	glass_to.set_value_no_signal(float(glazed[1]))
	var cabin: Dictionary=d.get("saloon",{})
	saloon.set_pressed_no_signal(not cabin.is_empty())
	saloon_at.set_value_no_signal(float(cabin.get("at",24)))
	saloon_side.select(int(bool(cabin.get("port_side",true))))
	door_panels.select(int(cabin.get("panels",2)))
	door_handle.select(int(cabin.get("handle",1)))
	var tint: Array=cabin.get("color",[112,69,44])
	door_color.color=Color8(int(tint[0]),int(tint[1]),int(tint[2]))

	for pair in [["aft",d.x[0]],["fore",d.x[1]],["width",d.width],["thickness",d.thickness],
		["z0",d.edge_z[0]],["z1",d.edge_z[1]],["z2",d.edge_z[2]],["camber",d.camber]]:
		fields[pair[0]].set_value_no_signal(pair[1])
	var h: Dictionary=d.get("hatch",{})
	hatch_on.set_pressed_no_signal(not h.is_empty())
	var limits_x: Array=h.get("x",[lerpf(d.x[0],d.x[1],0.5)-0.4,lerpf(d.x[0],d.x[1],0.5)+0.4])
	var limits_y: Array=h.get("y",[-0.3,0.3])
	hatch_fields.x.set_value_no_signal(0.5*(limits_x[0]+limits_x[1]))
	hatch_fields.y.set_value_no_signal(0.5*(limits_y[0]+limits_y[1]))
	hatch_fields.l.set_value_no_signal(limits_x[1]-limits_x[0])
	hatch_fields.w.set_value_no_signal(limits_y[1]-limits_y[0])

func _new_form() -> void:
	var frames: Array = design.get("frames",[])
	if frames.size()<2:
		return
	var mid: Dictionary = frames[frames.size()>>1]
	var a: float = frames[0].station
	var b: float = frames[-1].station
	var base := INF
	var top := -INF
	var beam := 0.0
	for p in mid.section:
		base=minf(base,p.y)
		top=maxf(top,p.y)
		beam=maxf(beam,absf(p.x))
	var count: int=design.get("decks",[]).size()
	if count>=8:
		return
	index=count
	applying_new=true
	var z := lerpf(base,top,0.8 if index==0 else 0.2)
	_values({"name":"Палуба "+str(index+1),"x":[lerpf(a,b,0.28),lerpf(a,b,0.72)],
		"width":maxf(0.7,beam*0.52),"edge_z":[z,z,z],"camber":0.0,"thickness":0.025,"follow_hull":true})
	_controls()

func _form() -> Dictionary:
	var original: Array=design.get("decks",[])
	var edge: Array=[fields.z0.value,fields.z1.value,fields.z2.value]
	var d := {"name":name_box.text.strip_edges() if not name_box.text.strip_edges().is_empty() else "Палуба "+str(index+1),
		"x":[fields.aft.value,fields.fore.value],"width":fields.width.value,
		"edge_z":edge,"camber":fields.camber.value,"thickness":fields.thickness.value,
		"straight":straight.button_pressed,"follow_hull":follow_hull.button_pressed,
		"guardrails":railings.button_pressed,"planked":wood_finish.button_pressed}
	if promenade.button_pressed:
		d.promenade=[roundi(glass_from.value),roundi(glass_to.value)]
		if saloon.button_pressed:
			var tint:=door_color.color
			d.saloon={"at":roundi(saloon_at.value),"port_side":saloon_side.selected==1,
				"panels":door_panels.selected,"handle":door_handle.selected,
				"color":[roundi(tint.r*255.0),roundi(tint.g*255.0),roundi(tint.b*255.0)]}

	if hatch_on.button_pressed:
		var x: float=hatch_fields.x.value
		var y: float=hatch_fields.y.value
		var l: float=hatch_fields.l.value*0.5
		var w: float=hatch_fields.w.value*0.5
		d.hatch={"x":[x-l,x+l],"y":[y-w,y+w]}
	if not applying_new and index>=0 and index<original.size():
		if original[index].has("shafts"): d.shafts=original[index].shafts.duplicate(true)
		var profile: Array=original[index].get("profile",[]).duplicate(true)
		if not profile.is_empty():
			for p in profile:
				if p[0]==0.0 or p[0]==0.5 or p[0]==1.0:
					p[1]=edge[roundi(p[0]*2.0)]
			d.profile=profile
	return d

func _add_point() -> void:
	if add_point.disabled:
		return
	var d := _form()
	var points: Array=DeckSurface.controls(d).duplicate(true)
	var best := 0
	for i in range(1,points.size()-1):
		if points[i+1][0]-points[i][0]>points[best+1][0]-points[best][0]:
			best=i
	var u: float = (points[best][0]+points[best+1][0])*0.5
	var z := DeckSurface.edge_height(d,lerpf(d.x[0],d.x[1],u))
	points.insert(best+1,[u,z])
	d.profile=points
	edited.emit({"kind":"deck_set","index":index,"deck":d})

func _apply() -> void:
	if index>=0:
		edited.emit({"kind":"deck_set","index":index,"deck":_form()})
