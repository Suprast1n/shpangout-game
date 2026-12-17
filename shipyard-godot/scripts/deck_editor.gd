extends VBoxContainer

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
const DeckSurface := preload("res://scripts/deck_surface.gd")
var remove := Button.new()
var fields_rows := []
var applying_new := false
var hold := false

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
	bar.add_child(name_box)
	name_box.placeholder_text="Название палубы"
	name_box.custom_minimum_size.x=168
	for row_specs in [
		[["aft","X начало"],["fore","X конец"],["width","Ширина"],["thickness","Лист"]],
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
			fields[spec[0]]=spin
	fields["camber"].min_value=0.0
	fields["thickness"].min_value=0.003
	fields["width"].min_value=0.7
	var hint := Label.new()
	hint.text="«Бок»: точки кромки по длине. «Сечение»: верх в центре выше кромок на величину погиби. Для прогулки выберите палубу здесь."
	hint.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	add_child(hint)

func set_hull(h: Dictionary) -> void:
	if hold:
		return
	design=h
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
	var n := 3
	var decks: Array=design.get("decks",[])
	if enabled and not applying_new and index<decks.size():
		n=DeckSurface.controls(decks[index]).size()
	add_point.text="+ точка (%d)" % n
	add_point.disabled=not enabled or applying_new or n>=DeckSurface.MAX_PROFILE_POINTS
	for key in fields:
		fields[key].editable=enabled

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
	for pair in [["aft",d.x[0]],["fore",d.x[1]],["width",d.width],["thickness",d.thickness],
		["z0",d.edge_z[0]],["z1",d.edge_z[1]],["z2",d.edge_z[2]],["camber",d.camber]]:
		fields[pair[0]].set_value_no_signal(pair[1])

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
		"width":maxf(0.7,beam*0.52),"edge_z":[z,z,z],"camber":0.0,"thickness":0.025})
	_controls()

func _form() -> Dictionary:
	var original: Array=design.get("decks",[])
	var edge: Array=[fields.z0.value,fields.z1.value,fields.z2.value]
	var d := {"name":name_box.text.strip_edges() if not name_box.text.strip_edges().is_empty() else "Палуба "+str(index+1),
		"x":[fields.aft.value,fields.fore.value],"width":fields.width.value,
		"edge_z":edge,"camber":fields.camber.value,"thickness":fields.thickness.value,
		"straight":straight.button_pressed}
	if not applying_new and index>=0 and index<original.size():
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
