extends VBoxContainer
## Каркас остаётся набором обычных редактируемых профилей.
const Grid := preload("res://scripts/bench/chunks.gd")
const Select := preload("res://scripts/bench/selection.gd")
const LengthInput := preload("res://scripts/bench/length_input.gd")
var bench
var fold: FoldableContainer
var fields := {}
var single := CheckBox.new()
var deck := CheckBox.new()
var info := Label.new()
var build := Button.new()
var shape := Button.new()
var keel_button := Button.new()
var curve := preload("res://scripts/bench/keel_curve.gd").new()
var dialog := ConfirmationDialog.new()
var seed := {}
var seed_workbench := {}
var preview := MeshInstance3D.new()
var parts := []
var formed_hint := Label.new()

func setup(owner_bench, group: FoldableContainer) -> void:
	bench = owner_bench
	fold = group
	bench.stage.viewport.add_child(preview)
	single.text="Одна рама"
	single.tooltip_text="Позиция задаётся от кормового конца киля до начала рамы."
	add_child(single)
	single.toggled.connect(func(_on):refresh())
	for spec in [
		["length","Длина киля",1200,40],
		["spacing","Шпация",150,20],
		["offset","От кормы",0,0],
		["stern","Ширина кормы",400,80],
		["middle","Ширина в центре",500,80],
		["bow","Ширина носа",120,80],
		["height","Высота рамы",250,70]
	]:
		var row := HBoxContainer.new()
		add_child(row)
		var label := Label.new()
		label.text=spec[1]
		label.size_flags_horizontal=SIZE_EXPAND_FILL
		row.add_child(label)
		var spin := SpinBox.new()
		spin.min_value=spec[3]
		spin.max_value=300000
		spin.value=spec[2]
		spin.suffix="см"
		spin.custom_minimum_size.x=125
		row.add_child(spin)
		LengthInput.bind(spin,0.01)
		fields[spec[0]]=spin
		spin.value_changed.connect(func(_value):refresh())
	deck.text="Замкнуть рамы бимсами"
	deck.button_pressed=true
	add_child(deck)
	deck.toggled.connect(func(_on):refresh())
	info.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	info.add_theme_font_size_override("font_size",13)
	info.modulate=Color("acd8ea")
	add_child(info)
	build.text="Построить каркас"
	add_child(build)
	build.pressed.connect(_apply)
	shape.name="ShapeFrameSeries"
	shape.text="Задать форму шпангоутов →"
	shape.tooltip_text="Откроет редактируемые сечения цельного корпуса. Существующие киль и профили останутся."
	add_child(shape)
	shape.pressed.connect(_apply_shape)
	keel_button.text="Линия киля и штевни…"
	add_child(keel_button)
	move_child(keel_button,0)
	bench.add_child(dialog)
	dialog.title="Проведите линию днища левой кнопкой мыши"
	dialog.ok_button_text="Построить каркас"
	dialog.cancel_button_text="Отмена"
	dialog.add_button("Выпрямить",true,"reset")
	dialog.custom_action.connect(func(_action):curve.reset())
	dialog.unresizable = true
	var content := VBoxContainer.new()
	dialog.add_child(content)
	curve.size_flags_vertical = SIZE_EXPAND_FILL
	content.add_child(curve)
	var grip := preload("res://scripts/bench/keel_resize.gd").new()
	grip.dialog = dialog
	grip.size_flags_horizontal = SIZE_SHRINK_BEGIN
	content.add_child(grip)
	keel_button.pressed.connect(func():
		curve.configure(seed)
		dialog.popup_centered())
	dialog.confirmed.connect(_apply_curve)
	formed_hint.text="Нажмите «Форма в 3D» и тяните точки шпангоута. Шаг и симметрия задаются в «Сечении»."
	formed_hint.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	add_child(formed_hint)
	formed_hint.hide()
	fold.folding_changed.connect(refresh,CONNECT_DEFERRED)
	visibility_changed.connect(refresh,CONNECT_DEFERRED)

func _piece(kind: String, caption: String, at: Vector3i, dims: Vector3i, tint: String) -> void:
	var b: Dictionary = bench._new_block(at)
	b.id=parts.size()+1
	b.kind=kind
	b.name=caption
	b.size=Grid.array(dims)
	b.axes=bench.PROFILES[kind][0].duplicate()
	b.gauge_mm=int(bench.gauge.value)
	b.erase("door_gap_mm")
	b.active=false
	b.glow.fill(false)
	b.colors.fill(tint)
	parts.append(b)

func refresh() -> void:
	preview.mesh=null
	parts.clear()
	shape.disabled=true
	keel_button.disabled=true
	seed.clear()
	if bench != null:
		var formed: bool = bench.preview_hull.has("lofted_shell")
		for c in get_children():
			c.visible=not formed
		formed_hint.visible=formed
		if formed:
			return
	if not is_inside_tree() or fold.folded or bench.data.is_empty():
		return
	build.disabled=true
	var keels: Array = bench.data.blocks.filter(func(b):return b.kind=="keel")
	var picked := keels.filter(func(b):return b.id in bench.ids)
	if picked.size()==1:
		keels=picked
	if keels.size()>1:
		info.text="Выберите один киль на стапеле."
		return
	var existing := not keels.is_empty()
	fields.length.editable=not existing
	var length_cm := int(fields.length.value)
	var start := Vector3i(-(length_cm>>1),-10,bench.data.step_cm)
	var width := 20
	var depth := 30
	if existing:
		var keel: Dictionary=keels[0]
		if absi(keel.axes[0])!=1:
			info.text="Для серии рам нужен киль вдоль X."
			return
		start=Grid.xyz(keel.at)
		length_cm=keel.size[0]
		width=keel.size[1]
		depth=keel.size[2]
		fields.length.set_value_no_signal(length_cm)
	fields.offset.get_parent().visible=single.button_pressed
	fields.middle.get_parent().get_child(0).text="Ширина рамы" if single.button_pressed else "Ширина в центре"
	for key in ["spacing","stern","bow"]:
		fields[key].get_parent().visible=not single.button_pressed
	fields.offset.max_value=maxi(0,length_cm-20)
	var spacing := int(fields.spacing.value)
	var count := 1+floori(float(length_cm-20)/spacing)
	if single.button_pressed and length_cm>=20:
		count=1
	if count<1 or count>1000:
		info.text="Проверьте длину и шпацию. За один раз можно поставить до 1000 рам."
		return
	if not existing:
		_piece("keel","Киль",start,Vector3i(length_cm,width,depth),"e6984d")
	var h := int(fields.height.value)
	var center := start.y+(width>>1)
	var z := start.z+depth
	if bench.preview_hull.get("block_hull",false) and not single.button_pressed and center==0 and not bench.data.blocks.any(
			func(b): return b.kind in ["solid","block"]):
		# Станции включают обе оконечности. Длина формы та же, что у киля.
		seed = {"x0":start.x*0.01,"length":length_cm*0.01,"z":z*0.01,"height":h*0.01,
			"stern":fields.stern.value*0.01,"beam":fields.middle.value*0.01,"bow":fields.bow.value*0.01,
			"count":clampi(1+roundi(float(length_cm)/spacing),3,128)}
		seed_workbench=bench.data.duplicate(true)
		if not existing:
			Select.paste(seed_workbench,{"blocks":[parts[0]],"links":[]},start)
		shape.disabled=false
		keel_button.disabled=existing
		keel_button.tooltip_text="Начните без прямого киля" if existing else "Нарисовать профиль до установки шпангоутов"
		shape.tooltip_text="Откроет редактируемые сечения цельного корпуса. Существующий киль останется."
	else:
		shape.tooltip_text="Нужен киль на диаметральной плоскости и стапель без блочных стенок."
	var margin := int(fields.offset.value) if single.button_pressed else (length_cm-20-(count-1)*spacing)>>1
	for i in count:
		var t := (2.0*i/(count-1)-1.0) if count>1 else 0.0
		var end_width: float = fields.stern.value if t<0 else fields.bow.value
		var half := roundi(lerpf(fields.middle.value,end_width,absf(t))*0.5)
		var x := start.x+margin+i*spacing
		var suffix := " №%d" % (i+1)
		_piece("beam","Флор"+suffix,Vector3i(x,center-half,z),Vector3i(20,half*2,20),"56acb7")
		for y in [center-half,center+half-20]:
			_piece("webframe","Шпангоут"+suffix,Vector3i(x,y,z+20),Vector3i(20,20,h-20-(20 if deck.button_pressed else 0)),"8cc2d7")
		if deck.button_pressed:
			_piece("beam","Бимс"+suffix,Vector3i(x,center-half,z+h-20),Vector3i(20,half*2,20),"5d93b7")
	var lines := PackedVector3Array()
	for b in parts:
		bench.stage._box(lines,AABB(Vector3(Grid.xyz(b.at)),Vector3(Grid.xyz(b.size))))
	bench.stage._lines(preview,lines,Color("65e9c383"))
	var bounds := Select.bounds(parts)
	var dock := Vector3(Grid.xyz(bench.data.bounds))
	var limit := AABB(Vector3(-floorf(dock.x/2),-floorf(dock.y/2),0),dock)
	if not limit.has_point(bounds.position) or bounds.end.max(limit.end)!=limit.end:
		shape.disabled=true
		keel_button.disabled=true
		info.text="Каркас выходит за габариты верфи."
		return
	info.text=("Рамы: %d  ·  Детали: %d  ·  " % [count,parts.size()])+("на киле" if existing else "с килем")
	build.text="Поставить раму" if single.button_pressed else "Построить каркас"
	build.disabled=false

func _apply() -> void:
	refresh()
	if build.disabled:
		return
	var d: Dictionary=bench.data.duplicate(true)
	var ids := Select.paste(d,{"blocks":parts,"links":[]},Vector3i(Select.bounds(parts).position))
	var before: int=bench.data.blocks.size()
	bench._commit(d)
	if bench.data.blocks.size()>before:
		fold.folded=true
		bench.groups["Деталь и материал"].folded=false
		bench.ids=ids
		bench._fit()
		bench._update()


func _apply_shape() -> void:
	refresh()
	if not shape.disabled:
		bench.edit_requested.emit({"kind":"shell_seed","seed":seed,"workbench":seed_workbench})

func _apply_curve() -> void:
	refresh()
	if not keel_button.disabled and seed.count==curve.rise.size():
		bench.edit_requested.emit({"kind":"shell_seed","seed":seed,"workbench":bench.data,"keel_rise":curve.rise})
