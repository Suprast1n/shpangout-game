extends VBoxContainer
## Вся правка, включая отражённые детали и связи, — одна транзакция редактора.
signal edit_requested(edit: Dictionary)
signal notice(text: String)
const Grid := preload("res://scripts/bench/chunks.gd")
const Select := preload("res://scripts/bench/selection.gd")
const TYPES := {"block":"Блок", "decor":"Декор", "door":"Дверь","window":"Окно","hatch":"Люк","stairs":"Лестница","pump":"Насос","battery":"Батарея","switch":"Кнопка","light":"Свет","valve":"Клапан","motor":"Мотор","shaft":"Вал","sensor":"Датчик","display":"Дисплей"}
const CHANNELS := ["bool","number","composite","power","fluid","steam","air","torque"]
const STOCK := ["steel","wood","aluminum"]
const MODES := ["Сборка","Вырез","Удалить","Пипетка","Краска","Связи","Выбор","Вставить"]
var stage := preload("res://scripts/bench/stage.gd").new()
var data := {}
var ids := []
var clipboard := {}
var mode := 0
var modes := []
var step := SpinBox.new()
var elevation := SpinBox.new()
var dimensions := []
var dock := []
var cuts := []
var mirrors := []
var offsets := []
var brush_axes := [1,2,3]
var palette := ColorPickerButton.new()
var type := OptionButton.new()
var stock_menu := OptionButton.new()
var channel := OptionButton.new()
var whole := CheckBox.new()
var glow := CheckBox.new()
var enabled := CheckBox.new()
var title := LineEdit.new()
var angle := SpinBox.new()
var status := Label.new()
var coords := Label.new()
var help := Label.new()
var sidebar := VBoxContainer.new()
var special := false
var detail_window: Window
var detail_undo := []
var detail_redo := []
var previous_name := ""
var preview_hull := {}
var previous_length := 0.0
var previous_depth := 0.0
var ship

func _button(box: Control, text: String, fn: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.pressed.connect(fn)
	box.add_child(b)
	return b

func _label(box: Control, text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size",14)
	box.add_child(l)
	return l

func _row() -> HBoxContainer:
	var row := HBoxContainer.new()
	sidebar.add_child(row)
	return row

func _spin(row: Control, spin: SpinBox, low: int, high: int, current: int) -> SpinBox:
	spin.min_value = low
	spin.max_value = high
	spin.value = current
	spin.custom_minimum_size.x = 78
	spin.size_flags_horizontal = SIZE_EXPAND_FILL
	row.add_child(spin)
	return spin

func _check(box: Control, text: String, fn: Callable) -> CheckBox:
	var c := CheckBox.new()
	c.text = text
	c.toggled.connect(fn)
	box.add_child(c)
	return c

func _ready() -> void:
	size_flags_vertical = SIZE_EXPAND_FILL
	var tools := HFlowContainer.new()
	add_child(tools)
	var group := ButtonGroup.new()
	for i in MODES.size():
		var b := _button(tools,MODES[i],choose.bind(i))
		b.button_group = group
		b.toggle_mode = true
		modes.append(b)
	tools.add_child(VSeparator.new())
	_label(tools,"Шаг, см")
	_spin(tools,step,1,1000,25).value_changed.connect(change_step)
	_label(tools,"Плоскость Z, см")
	_spin(tools,elevation,0,100000,300).value_changed.connect(func(v):stage.plane = int(v); stage.update_grid();_update())
	var mid := HBoxContainer.new()
	mid.size_flags_vertical = SIZE_EXPAND_FILL
	add_child(mid)
	var left := VBoxContainer.new()
	left.size_flags_horizontal = SIZE_EXPAND_FILL
	mid.add_child(left)
	left.add_child(stage)
	stage.action.connect(_action)
	stage.hovered.connect(func(p):coords.text="X %.2f   Y %.2f   Z %.2f м" % [p.x*0.01,p.y*0.01,p.z*0.01])
	var view := HFlowContainer.new()
	left.add_child(view)
	_check(view,"Сетка",func(on):stage.visible_grid=on;stage.update_grid()).button_pressed = true
	_check(view,"Рентген",func(on):stage.xray=on;_update())
	_check(view,"Только Z",func(on):stage.plane_only=on).tooltip_text="Ставить на выбранной высоте, игнорируя грани блоков"
	_check(view,"ЦТ / ЦВ",func(on):stage.marks.visible=on).tooltip_text="Оранжевый — центр тяжести, голубой — центр величины"
	stage.marks.hide()
	_button(view,"Вписать",func():stage.fit(previous_length,previous_depth))
	view.add_child(coords)
	left.add_child(status)
	left.add_child(help)
	help.add_theme_font_size_override("font_size",13)
	status.add_theme_color_override("font_color",Color("95e3dc"))
	var scroll := ScrollContainer.new()
	mid.add_child(scroll)
	scroll.custom_minimum_size.x = 315
	sidebar.size_flags_horizontal = SIZE_EXPAND_FILL
	scroll.add_child(sidebar)
	_label(sidebar,"ДЕТАЛЬ    /    МАТЕРИАЛ")
	var row := _row()
	for name_ru in TYPES.values():
		type.add_item(name_ru)
	for mat in ["Сталь","Дерево","Алюминий"]:
		stock_menu.add_item(mat)
	type.size_flags_horizontal = SIZE_EXPAND_FILL
	row.add_child(type)
	row.add_child(stock_menu)
	type.item_selected.connect(func(_i):title.text="";choose(0))
	_label(sidebar,"Размер по X, Y, Z  ·  см")
	row = _row()
	for i in 3:
		var s := _spin(row,SpinBox.new(),1,100000,25)
		dimensions.append(s)
		s.value_changed.connect(func(_v):_brush())
	row = _row()
	for k in 3:
		_button(row,"↻ "+"XYZ"[k],turn.bind(k,false))
		_button(row,"↔"+"XYZ"[k],turn.bind(k,true))
	row = _row()
	palette.color = Color("e49544")
	palette.custom_minimum_size.x = 64
	palette.edit_alpha = false
	row.add_child(palette)
	whole.text = "Целиком"
	glow.text = "Свечение"
	row.add_child(whole)
	row.add_child(glow)
	sidebar.add_child(HSeparator.new())
	_label(sidebar,"СРЕЗ   /   ЗЕРКАЛО   /   ЦЕНТР, СМ")
	for i in 3:
		row = _row()
		_label(row,"XYZ"[i])
		var slider := HSlider.new()
		slider.size_flags_horizontal = SIZE_EXPAND_FILL
		slider.custom_minimum_size.x = 110
		row.add_child(slider)
		cuts.append(slider)
		slider.value_changed.connect(func(_v):_update())
		var mirror := CheckBox.new()
		row.add_child(mirror)
		mirrors.append(mirror)
		var offset := _spin(row,SpinBox.new(),-100000,100000,0)
		offset.step = 0.5
		offsets.append(offset)
	sidebar.add_child(HSeparator.new())
	_label(sidebar,"СВОЙСТВА   /   СВЯЗИ")
	title.placeholder_text = "Имя детали"
	sidebar.add_child(title)
	row = _row()
	enabled.text = "Активно"
	row.add_child(enabled)
	_spin(row,angle,0,180,90).suffix = "°"
	angle.tooltip_text = "Предел открытия двери или люка"
	_button(row,"Применить",apply_properties)
	row = _row()
	_label(row,"Слой")
	for c in ["Bool","Number","Composite","Питание","Жидкость","Пар","Воздух","Вал"]:
		channel.add_item(c)
	channel.size_flags_horizontal = SIZE_EXPAND_FILL
	channel.select(3)
	channel.item_selected.connect(func(_v):ids.clear();choose(5))
	row.add_child(channel)
	_label(sidebar,"ВЫДЕЛЕНИЕ   /   СБОРКИ")
	row = _row()
	_button(row,"Копия",copy.bind(false))
	_button(row,"Вырезать",copy.bind(true))
	_button(row,"Убрать",erase)
	row = _row()
	_button(row,"Экспорт",_file.bind(true))
	_button(row,"Импорт",_file.bind(false))
	if not special:
		_button(row,"Декор",_detail).tooltip_text="Отдельный редактор мелких деталей, шаг 1 см"
	else:
		type.select(1)
		type.disabled = true
		var history := _row()
		_button(history,"Отменить",_detail_history.bind(false))
		_button(history,"Повторить",_detail_history.bind(true))
	_label(sidebar,"Габариты верфи X, Y, Z  ·  м")
	row = _row()
	for i in 3:
		dock.append(_spin(row,SpinBox.new(),1,3000,40))
	_button(sidebar,"Изменить габариты",set_bounds)
	choose(0)

func choose(i: int) -> void:
	if i==5 or mode==5:
		ids.clear()
	mode=i
	modes[i].button_pressed=true
	stage.building = mode in [0,1,7]
	help.text = "ЛКМ — действие   ·   ПКМ — вращение   ·   Колесо — масштаб   ·   СКМ — сдвиг"
	if mode==6:
		help.text = "Выберите блок, затем Shift + ЛКМ на втором углу объёма. Поворот и отражение работают с выделением."
	elif mode==5:
		help.text = "Выберите слой и два узла. Повторное соединение удаляет связь."
	elif mode==1:
		help.text = "Клик по грани вырезает объём по размерам кисти внутрь блока."
	_brush()
	_update()

func _brush() -> void:
	if dimensions.size()!=3:
		return
	stage.brush = Vector3i(dimensions[0].value,dimensions[1].value,dimensions[2].value)
	if mode==7 and clipboard.has("blocks"):
		stage.brush = Vector3i(Select.bounds(clipboard.blocks).size)

func _ints(raw: Dictionary) -> Dictionary:
	# JSON.parse_string в Godot читает все числа как float.
	var d := raw.duplicate(true)
	d.step_cm = int(d.step_cm)
	d.bounds = Grid.array(Grid.xyz(d.bounds))
	for b in d.blocks:
		b.id = int(b.id)
		for k in ["at","size","axes"]:
			b[k] = Grid.array(Grid.xyz(b[k]))
	for l in d.links:
		l.a = int(l.a)
		l.b = int(l.b)
	return d

func load_data(hull: Dictionary, canonical: String, bridge) -> void:
	ship = bridge
	preview_hull = hull
	var length_m: float = hull.frames[-1].station-hull.frames[0].station
	var z := 0.0
	var beam := 0.0
	for f in hull.frames:
		for p in f.section:
			z = maxf(z,p.y)
			beam = maxf(beam,absf(p.x)*2)
	var limits := [maxi(40,ceili(length_m*1.5))*100,maxi(20,ceili(beam*1.5))*100,maxi(15,ceili(z*2))*100]
	data = _ints(hull.get("workbench",{"bounds":limits,"step_cm":25,"blocks":[],"links":[]}))
	ids = ids.filter(func(id):return _find(id)!={})
	if previous_name!=hull.name or previous_depth!=z or previous_length!=length_m:
		previous_name=hull.name
		previous_depth=z
		previous_length=length_m
		stage.fit(length_m,z)
		elevation.set_value_no_signal(roundi(z*100))
		stage.plane = int(elevation.value)
		stage.deck_cm = stage.plane
		if hull.name == "Север":
			stage.yaw=0.68
			stage.pitch=0.41
			stage.target.y=3.6
			stage._camera()
	step.set_value_no_signal(data.step_cm)
	for i in 3:
		dock[i].set_value_no_signal(data.bounds[i]/100.0)
		var max_cm: int = data.bounds[i] if i==2 else (data.bounds[i]>>1)
		if cuts[i].max_value != max_cm:
			cuts[i].min_value = -max_cm if i!=2 else 0
			cuts[i].max_value = max_cm
			cuts[i].set_value_no_signal(max_cm)
	stage.step = data.step_cm
	stage.geometry(hull,ship.design_mesh(canonical))
	_update()

func _update() -> void:
	if data.is_empty() or cuts.size()!=3:
		return
	stage.cut = Vector3i(cuts[0].value,cuts[1].value,cuts[2].value)
	stage.update_model(data,ids,CHANNELS[channel.selected] if mode==5 else "")
	stage.shell.visible = not special
	stage.guides.visible = not special and stage.xray

func _find(id: int) -> Dictionary:
	for b in data.blocks:
		if b.id == id:
			return b
	return {}

func _commit(d: Dictionary) -> void:
	edit_requested.emit({"kind":"workbench","data":d})
	_update()

func change_step(v: float) -> void:
	if data.is_empty() or data.step_cm == int(v):
		return
	var d := data.duplicate(true)
	d.step_cm = int(v)
	for s in dimensions:
		if s.value == data.step_cm:
			s.value = v
	_commit(d)
	stage.update_grid()

func set_bounds() -> void:
	var d := data.duplicate(true)
	for i in 3:
		d.bounds[i]=roundi(dock[i].value*100)
	_commit(d)

func _detail() -> void:
	if is_instance_valid(detail_window):
		detail_window.grab_focus()
		return
	detail_window = Window.new()
	detail_window.title = "Мастерская декора  ·  детали не герметизируют проёмы"
	detail_window.size = Vector2i(1150,660)
	detail_window.transient = true
	detail_window.exclusive = true
	add_child(detail_window)
	var stack := VBoxContainer.new()
	detail_window.add_child(stack)
	stack.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var small = get_script().new()
	small.name = "DetailBench"
	small.special = true
	stack.add_child(small)
	small.ship = ship
	small.data = {"blocks":[],"links":[],"step_cm":1,"bounds":[400,400,400]}
	small.step.set_value_no_signal(1)
	small.elevation.value=0
	for i in 3:
		small.dimensions[i].value=1
		small.dock[i].value=4
		small.cuts[i].min_value=-200 if i<2 else 0
		small.cuts[i].max_value=200 if i<2 else 400
		small.cuts[i].value=small.cuts[i].max_value
	small.previous_length=1.5
	small.previous_depth=0.2
	small.stage.fit(1.5,0.2)
	small.stage.step=1
	small.stage.update_grid()
	small._update()
	small.notice.connect(func(message):small.status.text=message)
	small.edit_requested.connect(small._detail_edit)
	_button(stack,"Перенести на судно",func():
		if small.data.blocks.is_empty():
			small.status.text="Сначала постройте деталь"
			return
		clipboard = small.data.duplicate(true)
		choose(7)
		detail_window.queue_free())
	detail_window.close_requested.connect(detail_window.queue_free)
	detail_window.popup_centered_clamped(Vector2i(1150,660),0.97)

func _detail_edit(edit: Dictionary) -> void:
	for block in edit.data.blocks:
		block.kind = "decor"
	edit.data.links = []
	var text: String = ship.edit_blueprint(ship.preset_json("Баржа"),JSON.stringify(edit))
	if text.is_empty():
		status.text = ship.last_error()
		return
	detail_undo.append(data)
	if detail_undo.size()>100:
		detail_undo.pop_front()
	detail_redo.clear()
	data = _ints(JSON.parse_string(text).workbench)
	status.text="Деталей в сборке  %d" % data.blocks.size()

func _detail_history(redo: bool) -> void:
	var source := detail_redo if redo else detail_undo
	if source.is_empty():
		return
	var dest := detail_undo if redo else detail_redo
	dest.append(data)
	data=source.pop_back()
	step.set_value_no_signal(data.step_cm)
	ids.clear()
	_update()
	stage.update_grid()

func turn(axis: int, flip: bool) -> void:
	if mode==6 and not ids.is_empty():
		var d := data.duplicate(true)
		Select.transform(d.blocks.filter(func(b):return b.id in ids),axis,flip)
		_commit(d)
	elif mode==7 and not clipboard.is_empty():
		Select.transform(clipboard.blocks,axis,flip)
	else:
		var brush := _new_block(Vector3i.ZERO)
		Select.transform([brush],axis,flip)
		brush_axes = brush.axes
		for i in 3:
			dimensions[i].value = brush.size[i]
	_brush()

func _new_block(at: Vector3i) -> Dictionary:
	var colors := []
	var lit := []
	for i in 6:
		colors.append(palette.color.to_html(false))
		lit.append(glow.button_pressed)
	return {"at":Grid.array(at),"size":Grid.array(stage.brush),"id":1,"kind":TYPES.keys()[type.selected],
		"axes":brush_axes.duplicate(),"colors":colors,"glow":lit,"material":STOCK[stock_menu.selected],
		"active":enabled.button_pressed,"name":title.text if title.text!="" else type.text,"limit":angle.value}

func _place(at: Vector3i) -> void:
	var d := data.duplicate(true)
	var fragment: Dictionary = clipboard if mode==7 else {"blocks":[_new_block(at)],"links":[]}
	if fragment.is_empty() or fragment.blocks.is_empty():
		notice.emit("Сначала скопируйте или импортируйте сборку")
		return
	var copies := [{"fragment":fragment,"at":at}]
	for k in 3:
		if mirrors[k].button_pressed:
			for item in copies.duplicate():
				var reflected: Dictionary = item.fragment.duplicate(true)
				Select.transform(reflected.blocks,k,true)
				var target: Vector3i = item.at
				target[k] = roundi(2*offsets[k].value)-target[k]-int(Select.bounds(reflected.blocks).size[k])
				if target != item.at:
					copies.append({"fragment":reflected,"at":target})
	var placed := []
	for item in copies:
		placed.append_array(Select.paste(d,item.fragment,item.at))
	_commit(d)
	ids = placed.filter(func(id):return not _find(id).is_empty())
	_update()

func _pick_properties(b: Dictionary) -> void:
	type.select(TYPES.keys().find(b.kind))
	stock_menu.select(STOCK.find(b.material))
	brush_axes = b.axes.duplicate()
	for i in 3:
		dimensions[i].value = b.size[i]
	title.text = b.name
	angle.value = b.limit
	enabled.button_pressed = b.active
	palette.color = Color(b.colors[0])
	glow.button_pressed = b.glow[0]

func _action(_button_index: int, hit: Dictionary, shift: bool) -> void:
	if mode in [0,7]:
		_place(hit.at)
		return
	var id := int(hit.id)
	var b := _find(id)
	if b.is_empty():
		ids.clear()
		_update()
		return
	var d := data.duplicate(true)
	match mode:
		1:
			var at: Vector3i = hit.at
			var k: int = hit.face>>1
			at[k] += stage.brush[k] * (1 if hit.face%2==0 else -1)
			Select.carve(d,AABB(Vector3(at),Vector3(stage.brush)))
			_commit(d)
		2:
			ids=[id]
			erase()
		3:
			_pick_properties(b)
			palette.color = Color(b.colors[hit.face])
			glow.button_pressed = b.glow[hit.face]
			choose(0)
		4:
			for part in d.blocks:
				if part.id==id:
					for side in 6:
						if whole.button_pressed or side==hit.face:
							part.colors[side]=palette.color.to_html(false)
							part.glow[side]=glow.button_pressed
			_commit(d)
		5:
			if ids.size()!=1 or ids[0]==id:
				ids=[id]
			else:
				var count: int = d.links.size()
				d.links=d.links.filter(func(l):return not (l.channel==CHANNELS[channel.selected] and l.a in [ids[0],id] and l.b in [ids[0],id]))
				if d.links.size()==count:
					d.links.append({"a":ids[0],"b":id,"channel":CHANNELS[channel.selected]})
				ids.clear()
				_commit(d)
		6:
			if shift and not ids.is_empty():
				var box := Select.bounds([_find(ids[0]),b])
				ids.clear()
				for other in data.blocks:
					if box.encloses(Select.bounds([other])):
						ids.append(other.id)
			else:
				ids=[id]
				_pick_properties(b)
	_update()

func apply_properties() -> void:
	var d := data.duplicate(true)
	for b in d.blocks:
		if b.id in ids:
			b.name=title.text
			b.limit=angle.value
			b.active=enabled.button_pressed
			b.material=STOCK[stock_menu.selected]
	_commit(d)

func erase() -> void:
	var d := data.duplicate(true)
	Select.remove(d,ids)
	ids.clear()
	_commit(d)

func copy(remove: bool) -> void:
	if ids.is_empty():
		return
	clipboard=Select.extract(data,ids)
	if remove:
		erase()
	choose(7)

func _file(save: bool) -> void:
	var dialog := FileDialog.new()
	dialog.access = FileDialog.ACCESS_FILESYSTEM
	dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE if save else FileDialog.FILE_MODE_OPEN_FILE
	dialog.filters = PackedStringArray(["*.json ; Сборка"])
	dialog.current_file = "assembly.json"
	dialog.file_selected.connect(func(path):
		if save:
			var out := FileAccess.open(path,FileAccess.WRITE)
			if out:
				var fragment := Select.extract(data,ids)
				fragment.bounds = data.bounds
				fragment.step_cm = data.step_cm
				out.store_string(JSON.stringify(fragment))
		else:
			var text := FileAccess.get_file_as_string(path)
			var result: String = ship.edit_blueprint(ship.preset_json("Баржа"),'{"kind":"workbench","data":'+text+'}')
			if result!="":
				clipboard=_ints(JSON.parse_string(result).workbench)
				choose(7)
			else:
				notice.emit(ship.last_error())
		dialog.queue_free())
	dialog.canceled.connect(dialog.queue_free)
	add_child(dialog)
	dialog.popup_centered(Vector2i(700,460))
