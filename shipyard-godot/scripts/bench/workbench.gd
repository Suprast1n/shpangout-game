extends VBoxContainer
## Вся правка, включая отражённые детали и связи, — одна транзакция редактора.
signal edit_requested(edit: Dictionary)
signal notice(text: String)
const Units := preload("res://scripts/bench/length_units.gd")
const LengthInput := preload("res://scripts/bench/length_input.gd")
const Grid := preload("res://scripts/bench/chunks.gd")
const DriveMesh := preload("res://scripts/bench/propulsion_mesh.gd")
const Select := preload("res://scripts/bench/selection.gd")
const TYPES := {"block":"Блок", "decor":"Декор", "door":"Дверь","window":"Окно","hatch":"Люк","stairs":"Лестница","pump":"Насос","battery":"Батарея","switch":"Кнопка","light":"Свет","valve":"Клапан","motor":"Мотор","shaft":"Вал","propeller":"Гребной винт","sensor":"Датчик","display":"Дисплей",
	"keel":"Киль","girder":"Балка · X","beam":"Бимс · Y","webframe":"Шпангоут · Z","pillar":"Пиллерс","solid":"Массив","boiler":"Котёл","steamengine":"Паровая машина","condenser":"Конденсатор"}
const PROFILES := {
	"keel":[[1,2,3],[1200,20,30]],
	"girder":[[1,2,3],[400,20,30]],
	"beam":[[2,-1,3],[20,600,30]],
	"webframe":[[3,1,2],[20,30,270]],
	"pillar":[[3,2,-1],[10,10,270]]
}
var drive_fields:=VBoxContainer.new()
var drive_diameter:=SpinBox.new()
var drive_pitch:=SpinBox.new()
var drive_length:=SpinBox.new()
var drive_length_row:=HBoxContainer.new()
var drive_blades:=SpinBox.new()
var drive_hand:=CheckBox.new()
var drive_control:=OptionButton.new()
var drive_control_row:=HBoxContainer.new()
const DRIVE_CHANNELS := ["auto","port","center","starboard"]
var drive_yaw:=SpinBox.new()
var drive_tilt:=SpinBox.new()
var drive_feedback:=Label.new()
var drive_blades_row:=HBoxContainer.new()
var drive_pitch_row:=HBoxContainer.new()
var gauge := SpinBox.new()
var door_gap := SpinBox.new()
var door_gap_row: HBoxContainer
var previous_kind := "block"
var origin := []
var position_button: Button
var gauge_button: Button
var gauge_row: HBoxContainer
var trial_load := SpinBox.new()
var load_row: HBoxContainer
var report := Label.new()
var blueprint := ""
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
var build_on_deck: Button
var force_plane: CheckBox
var hull_paint_row: HBoxContainer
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
var cladding: CheckBox
var glow := CheckBox.new()
var enabled := CheckBox.new()
var title := LineEdit.new()
var angle := SpinBox.new()
var status := Label.new()
var coords := Label.new()
var help := Label.new()
var sections := VBoxContainer.new()
var sidebar: VBoxContainer
var groups := {}
const FrameTool := preload("res://scripts/bench/frames.gd")
var frames: FrameTool
var house
var manual

func _section(caption: String, opened := false) -> void:
	var tab := FoldableContainer.new()
	tab.title = caption
	tab.add_theme_color_override("font_color",Color("95ddd9"))
	tab.add_theme_font_size_override("font_size",15)
	tab.folded = not opened
	sections.add_child(tab)
	groups[caption] = tab
	sidebar = VBoxContainer.new()
	sidebar.add_theme_constant_override("separation",7)
	tab.add_child(sidebar)

var navigator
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

func _spin(row: Control, spin: SpinBox, low: int, high: int, current: int, metric_scale := 0.0) -> SpinBox:
	spin.min_value = low
	spin.max_value = high
	spin.value = current
	spin.custom_minimum_size.x = 78
	spin.size_flags_horizontal = SIZE_EXPAND_FILL
	row.add_child(spin)
	if metric_scale>0.0:
		spin.suffix = "см" if metric_scale==0.01 else ("м" if metric_scale==1.0 else "мм")
		LengthInput.bind(spin,metric_scale)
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
	tools.visible=special
	tools.add_theme_constant_override("h_separation",5)
	add_child(tools)
	var group := ButtonGroup.new()
	for i in MODES.size():
		var b := _button(tools,MODES[i],choose.bind(i))
		b.button_group = group
		var flat := StyleBoxEmpty.new()
		flat.set_content_margin_all(7)
		b.add_theme_stylebox_override("normal",flat)
		b.add_theme_color_override("font_color",Color("bed3e7"))
		b.add_theme_color_override("font_pressed_color",Color("08282f"))
		var active := StyleBoxFlat.new()
		active.bg_color = Color("6ae1c7")
		active.set_corner_radius_all(5)
		active.set_content_margin_all(7)
		b.add_theme_stylebox_override("pressed",active)
		b.add_theme_stylebox_override("hover_pressed",active)
		b.toggle_mode = true
		modes.append(b)
	var spacer := Control.new()
	spacer.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	tools.add_child(spacer)
	_label(tools,"Шаг")
	_spin(tools,step,1,1000,25,0.01).value_changed.connect(change_step)
	_label(tools,"Плоскость Z")
	_spin(tools,elevation,0,100000,300,0.01).value_changed.connect(func(v):stage.plane = int(v); stage.update_grid();_update())
	step.size_flags_horizontal=Control.SIZE_SHRINK_BEGIN
	elevation.size_flags_horizontal=Control.SIZE_SHRINK_BEGIN
	step.custom_minimum_size.x=96
	elevation.custom_minimum_size.x=104
	if not special:
		build_on_deck=_button(tools,"На палубу",_set_deck_plane)
		build_on_deck.name="DeckBuildPlane"
		build_on_deck.tooltip_text="Поставить строительную плоскость на верх обшивки посередине корпуса. Сетка не будет цепляться за детали."
		build_on_deck.hide()
	var mid := HBoxContainer.new()
	mid.name="WorkArea"
	mid.size_flags_vertical = SIZE_EXPAND_FILL
	add_child(mid)
	var left := VBoxContainer.new()
	left.size_flags_horizontal = SIZE_EXPAND_FILL
	mid.add_child(left)
	left.add_child(stage)
	stage.action.connect(_action)
	stage.hovered.connect(func(p):coords.text="X %s   Y %s   Z %s" % [Units.length(p.x*0.01),Units.length(p.y*0.01),Units.length(p.z*0.01)])
	var view := HFlowContainer.new()
	view.visible=special
	left.add_child(view)
	_check(view,"Сетка",func(on):stage.visible_grid=on;stage.update_grid()).button_pressed = true
	_check(view,"Рентген",func(on):stage.xray=on;_update())
	force_plane = _check(view,"Только Z",func(on):stage.plane_only=on)
	force_plane.tooltip_text="Ставить на выбранной высоте, игнорируя грани блоков"
	_check(view,"ЦТ / ЦВ",func(on):stage.marks.visible=on).tooltip_text="Оранжевый — центр тяжести, голубой — центр величины"
	stage.marks.hide()
	if not special:
		cladding = _check(view,"Листы и заклёпки",stage.set_cladding_visible)
		cladding.name = "RivetedPlating"
		cladding.set_pressed_no_signal(true)
		cladding.tooltip_text = "Автоматическая раскладка на стальном корпусе по шпангоутам. Вид обшивки, не отдельные игровые детали."
	_button(view,"Вписать",_fit)
	var camera_mode := OptionButton.new()
	camera_mode.name="CameraMode"
	camera_mode.tooltip_text="Дрон: WASD, Q / E, Shift для ускорения. Колесо — вперёд и назад, Ctrl — медленно. Орбита: ПКМ вращает вид вокруг цели."
	camera_mode.add_item("Дрон")
	camera_mode.add_item("Орбита")
	camera_mode.select(1)
	camera_mode.item_selected.connect(func(i):
		stage.orbit=i==1
		if stage.orbit:
			_fit()
		_update_help())
	view.add_child(camera_mode)
	view.add_child(coords)
	stage.measured.connect(func(d):coords.text="%s × %s × %s" % [Units.length(d.x*0.01),Units.length(d.y*0.01),Units.length(d.z*0.01)])
	status.clip_text=true
	help.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	left.add_child(status)
	left.add_child(help)
	help.add_theme_font_size_override("font_size",13)
	status.add_theme_color_override("font_color",Color("95e3dc"))
	var scroll := ScrollContainer.new()
	scroll.visible=special
	mid.add_child(scroll)
	scroll.custom_minimum_size.x = 340
	scroll.horizontal_scroll_mode=ScrollContainer.SCROLL_MODE_DISABLED
	sections.size_flags_horizontal = SIZE_EXPAND_FILL
	sections.add_theme_constant_override("separation",8)
	scroll.add_child(sections)
	_section("Деталь и материал",true)
	var row := _row()
	for name_ru in TYPES.values():
		type.add_item(name_ru)
	for mat in ["Сталь","Дерево","Алюминий"]:
		stock_menu.add_item(mat)
	type.size_flags_horizontal = SIZE_EXPAND_FILL
	type.fit_to_longest_item=false
	row.add_child(type)
	row.add_child(stock_menu)
	type.item_selected.connect(_select_type)
	stock_menu.item_selected.connect(func(_i):_member_display())
	stock_menu.fit_to_longest_item=false
	stock_menu.custom_minimum_size.x=125
	door_gap_row = _row()
	var gap_label := _label(door_gap_row,"Помеха двери")
	gap_label.tooltip_text = "Зазор под водонепроницаемой дверью при закрытии. Деревянная дверь имеет свои щели."
	_spin(door_gap_row,door_gap,0,200,0,0.001).step = 1
	door_gap_row.hide()
	sidebar.add_child(drive_fields)
	drive_fields.hide()
	var dr:=HBoxContainer.new()
	drive_fields.add_child(dr)
	_label(dr,"Диаметр")
	_spin(dr,drive_diameter,4,1500,100,0.01).value_changed.connect(func(_v):_brush())
	drive_fields.add_child(drive_length_row)
	_label(drive_length_row,"Длина")
	_spin(drive_length_row,drive_length,4,100000,140,0.01).value_changed.connect(func(_v):_brush())
	drive_fields.add_child(drive_pitch_row)
	_label(drive_pitch_row,"Шаг")
	_spin(drive_pitch_row,drive_pitch,4,2000,85,0.01).value_changed.connect(func(_v):_brush())
	drive_fields.add_child(drive_blades_row)
	_label(drive_blades_row,"Лопасти")
	_spin(drive_blades_row,drive_blades,2,8,4)
	drive_hand.text="Левое вращение"
	drive_fields.add_child(drive_control_row)
	_label(drive_control_row,"Телеграф")
	for caption in ["По месту","Левый","Средний","Правый"]:
		drive_control.add_item(caption)
	drive_control_row.add_child(drive_control)
	drive_fields.add_child(drive_hand)
	var heading_row:=HBoxContainer.new()
	drive_fields.add_child(heading_row)
	_label(heading_row,"Поворот / наклон, °")
	_spin(heading_row,drive_yaw,-80,80,0).value_changed.connect(func(_v):_brush())
	_spin(heading_row,drive_tilt,-80,80,0).value_changed.connect(func(_v):_brush())
	drive_feedback.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	drive_fields.add_child(drive_feedback)
	_label(sidebar,"Размер по X, Y, Z")
	row = _row()
	for i in 3:
		var s := _spin(row,SpinBox.new(),1,100000,25,0.01)
		dimensions.append(s)
		s.value_changed.connect(func(_v):_brush())
	row = _row()
	for k in 3:
		_button(row,"↻ "+"XYZ"[k],turn.bind(k,false))
		_button(row,"↔"+"XYZ"[k],turn.bind(k,true))
	gauge_row = _row()
	_label(gauge_row,"Стенка и полки")
	_spin(gauge_row,gauge,1,100,6,0.001)
	gauge_button = _button(gauge_row,"Задать",_set_gauge)
	gauge_row.hide()
	load_row = _row()
	_label(load_row,"Пробная нагрузка, кН/м")
	_spin(load_row,trial_load,0,1000,10).value_changed.connect(func(_q):_member_display())
	load_row.hide()
	report.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	report.add_theme_font_size_override("font_size",14)
	sidebar.add_child(report)
	report.hide()
	if not special:
		_section("Каркас и шпангоуты")
		frames = FrameTool.new()
		sidebar.add_child(frames)
		frames.setup(self,groups["Каркас и шпангоуты"])
		frames.visibility_changed.connect(_toggle_frames)
		_section("Надстройки и галереи")
		house=preload("res://scripts/bench/deckhouse.gd").new()
		sidebar.add_child(house)
		house.setup(self,groups["Надстройки и галереи"])
		_section("Свободный каркас")
		manual=preload("res://scripts/bench/free_frame.gd").new()
		sidebar.add_child(manual)
		manual.setup(self,groups["Свободный каркас"])
		house.visibility_changed.connect(func():
			if house.is_visible_in_tree() and not house.fold.folded:
				manual.fold.folded=true)
	_section("Покраска")
	row = _row()
	palette.color = Color("e49544")
	palette.custom_minimum_size.x = 64
	palette.edit_alpha = false
	row.add_child(palette)
	whole.text = "Целиком"
	glow.text = "Свечение"
	row.add_child(whole)
	row.add_child(glow)
	if not special:
		hull_paint_row=_row()
		_button(hull_paint_row,"Верх корпуса",_paint_hull.bind(0))
		_button(hull_paint_row,"Низ корпуса",_paint_hull.bind(1))
		hull_paint_row.hide()
	_section("Срез и симметрия")
	_label(sidebar,"Ось     Срез            Зеркало    Центр")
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
		var offset := _spin(row,SpinBox.new(),-100000,100000,0,0.01)
		offset.step = 0.5
		offsets.append(offset)
	_section("Точная установка")
	row = _row()
	_label(row,"Угол X, Y, Z")
	position_button = _button(row,"Поставить",_position)
	position_button.size_flags_horizontal = SIZE_EXPAND_FILL
	position_button.tooltip_text = "Координаты нижнего угла с минимальными X и Y. В выборе меняются также размеры одной детали."
	row = _row()
	for k in 3:
		origin.append(_spin(row,SpinBox.new(),-150000,300000,0,0.01))
	_section("Свойства и связи")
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
	_section("Выделение и сборки",special)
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
	_section("Габариты верфи")
	_label(sidebar,"Длина, ширина, высота")
	row = _row()
	for i in 3:
		dock.append(_spin(row,SpinBox.new(),1,3000,40,1.0))
	_button(sidebar,"Изменить габариты",set_bounds)
	choose(0)

func _toggle_frames() -> void:
	if frames.is_visible_in_tree() and not groups["Каркас и шпангоуты"].folded:
		groups["Деталь и материал"].folded=true
		manual.fold.folded=true
		frames.refresh()
		if not data.is_empty() and data.blocks.is_empty() and not frames.parts.is_empty():
			_fit_boxes(frames.parts)

func _select_type(i: int) -> void:
	var kind: String = TYPES.keys()[i]
	var reset := previous_kind in PROFILES or previous_kind in ["shaft","propeller"]
	previous_kind = kind
	type.select(i)
	ids.clear()
	title.text = ""
	door_gap.value = 0
	if kind in PROFILES or reset:
		var preset: Array = PROFILES.get(kind,[[1,2,3],[step.value,step.value,step.value]])
		brush_axes = preset[0].duplicate()
		for k in 3:
			dimensions[k].value = preset[1][k]
	if kind in ["propeller","shaft"]:
		brush_axes=[1,2,3]
		drive_diameter.set_value_no_signal(100 if kind=="propeller" else 24)
		drive_length.set_value_no_signal(140)
		drive_pitch.set_value_no_signal(85)
		drive_blades.set_value_no_signal(4)
		drive_hand.set_pressed_no_signal(false)
		drive_control.select(0)
		drive_yaw.set_value_no_signal(0)
		drive_tilt.set_value_no_signal(0)
		dimensions[0].set_value_no_signal(140)
		enabled.set_pressed_no_signal(true)
		palette.color=Color("#b79958") if kind=="propeller" else Color("#7d8992")
	choose(0)

func _position() -> void:
	var at := Vector3i(origin[0].value,origin[1].value,origin[2].value)
	if mode in [0,7]:
		_place(at)
	elif mode==6 and not ids.is_empty():
		var d := data.duplicate(true)
		var group: Array = d.blocks.filter(func(b):return b.id in ids)
		var offset := at-Vector3i(Select.bounds(group).position)
		for b in group:
			b.at = Grid.array(Grid.xyz(b.at)+offset)
			if group.size()==1:
				b.size = Grid.array(stage.brush)
				if b.kind in ["shaft","propeller"]:
					_set_drive(b)
		_commit(d)

func _set_gauge() -> void:
	var d := data.duplicate(true)
	var changed := false
	for b in d.blocks:
		if b.id in ids and b.kind in PROFILES:
			b.gauge_mm = int(gauge.value)
			changed = true
	if changed:
		_commit(d)

func _member_display() -> void:
	var kind: String=TYPES.keys()[type.selected]
	drive_fields.visible=kind in ["shaft","propeller"]
	for field in dimensions:
		field.editable=not drive_fields.visible
	drive_length_row.visible=kind=="shaft"
	drive_pitch_row.visible=kind=="propeller"
	drive_blades_row.visible=kind=="propeller"
	drive_hand.visible=kind=="propeller"
	drive_control_row.visible=kind=="propeller"
	if drive_fields.visible:
		drive_feedback.text="Вал передаёт тягу, если его конец соосен ступице."
		if kind=="propeller":
			drive_feedback.text="Совмести ступицу и конец вала. Настройки: «Применить»."
			if ids.size()==1 and _find(ids[0]).get("kind","")=="propeller":
				var connected: int=ship.design_shaft(blueprint,ids[0])
				drive_feedback.text="Соединён с валом №%d." % connected if connected>=0 else "Нет соосного активного вала."
	door_gap_row.visible = TYPES.keys()[type.selected]=="door" and stock_menu.selected!=1
	gauge_row.visible = TYPES.keys()[type.selected] in PROFILES and stock_menu.selected!=1
	gauge_button.disabled = ids.is_empty()
	position_button.text = ("Сдвинуть" if ids.size()>1 else "Изменить") if mode==6 else "Поставить"
	position_button.disabled = not (mode in [0,7] or (mode==6 and not ids.is_empty()))
	report.hide()
	load_row.hide()
	if ids.size()!=1 or _find(ids[0]).get("kind","") not in PROFILES:
		return
	var r: Dictionary = JSON.parse_string(ship.member_report(blueprint,ids[0],trial_load.value*1000.0))
	if r.is_empty():
		return
	report.show()
	report.text = "%s   ·   %.1f кг" % [r.role,r.mass_kg]
	report.modulate = Color("98e7d8")
	report.tooltip_text = "Осевая нагрузка с шарнирным закреплением обоих концов."
	if r.role=="Пиллерс":
		report.text += "\nПредел сжатия  %.1f кН" % r.axial_capacity_kn
		return
	load_row.show()
	report.text += "\nПролёт %.2f м   ·   Опор внутри %d" % [r.span_m,r.support_count]
	report.text += "\nИзгиб %.1f МПа   ·   Прогиб %.2f мм" % [r.stress_mpa,r.deflection_mm]
	report.tooltip_text = "Равномерная нагрузка и шарниры на концах каждого пролёта. Проба не добавляет груз на судно."
	if r.support_count>0:
		report.text += "\nНагрузка на опору  %.0f %%" % (r.support_utilization*100)
	if r.coupled:
		report.text += "\nУчаствует в продольном изгибе"
	if r.utilization>1 or r.support_utilization>1:
		report.modulate = Color("ff9c84")
		report.text += "\nПерегрузка " + ("пиллерса" if r.support_utilization>1 else "балки")

func choose(i: int) -> void:
	if stage.handles:
		stage.handles.toggle.button_pressed = false
		stage.handles.plating.button_pressed = false
	if i==5 or mode==5:
		ids.clear()
	stage.cancel_drag()
	if not special:
		groups["Каркас и шпангоуты"].folded=true
		house.fold.folded=true
		manual.fold.folded=true
		frames.preview.mesh=null
	mode=i
	var context: String = {4:"Покраска",5:"Свойства и связи",6:"Выделение и сборки",7:"Выделение и сборки"}.get(i,"Деталь и материал")
	for key in ["Покраска","Свойства и связи","Выделение и сборки","Деталь и материал"]:
		groups[key].folded = key!=context and not (special and key=="Выделение и сборки")
	if i==6:
		groups["Деталь и материал"].folded = false
	modes[i].button_pressed=true
	stage.building = mode in [0,1,7]
	_update_help()
	_brush()
	_update()

func _update_help() -> void:
	help.text = ("ЛКМ — растянуть   ·   Shift — квадрат   ·   ПКМ — орбита   ·   колесо — масштаб   ·   Esc — отмена" if stage.orbit else
		"ЛКМ — растянуть   ·   Shift — квадрат   ·   ПКМ — обзор   ·   WASD — полёт   ·   Q / E — высота   ·   Esc — отмена")
	if mode==6:
		help.text = "Выберите блок, затем Shift + ЛКМ на втором углу объёма. Поворот и отражение работают с выделением."
	elif mode==5:
		help.text = "Выберите слой и два узла. Повторное соединение удаляет связь."
	elif mode==1:
		help.text = "Клик по грани вырезает объём по размерам кисти внутрь блока."


func _brush() -> void:
	if dimensions.size()!=3:
		return
	var kind: String = TYPES.keys()[type.selected]
	stage.stretch_axis = -2
	if mode==0:
		if kind in PROFILES:
			stage.stretch_axis = absi(brush_axes[0])-1
		elif kind in ["solid","block","decor"]:
			stage.stretch_axis = -1
	if kind in ["shaft","propeller"]:
		var axial:=absi(int(brush_axes[0]))-1
		if mode==0 and kind=="shaft" and is_zero_approx(drive_yaw.value) and is_zero_approx(drive_tilt.value):
			stage.stretch_axis=axial
		var length:=drive_length.value if kind=="shaft" else ceilf(0.5*drive_diameter.value+
			0.4*maxf(0.0,drive_pitch.value-1.6*drive_diameter.value))
		var envelope:=DriveMesh.footprint(brush_axes,drive_yaw.value,drive_tilt.value,length,drive_diameter.value)
		for i in 3:
			dimensions[i].set_value_no_signal(envelope[i])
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
		if b.has("drive"):
			for key in ["diameter_cm","pitch_cm","blades","yaw_deg","tilt_deg","length_cm"]:
				if b.drive.has(key):
					b.drive[key]=int(b.drive[key])
		if b.has("tip"):
			b.tip=[int(b.tip[0]),int(b.tip[1])]
		if b.has("coal_pct"): b.coal_pct=int(b.coal_pct)
		if b.has("gauge_mm"):
			b.gauge_mm = int(b.gauge_mm)
		if b.has("door_gap_mm"):
			b.door_gap_mm = int(b.door_gap_mm)
		for k in ["at","size","axes"]:
			b[k] = Grid.array(Grid.xyz(b[k]))
	for span in d.get("spans",[]):
		for key in ["a","b","mm"]:
			span[key]=int(span[key])
		if span.has("finish"):
			for key in span.finish:
				span.finish[key]=int(span.finish[key])
	for l in d.links:
		l.a = int(l.a)
		l.b = int(l.b)
		var line:Dictionary=l.get("pipe",l.get("bilge",{}))
		if not line.is_empty():
			var routes:=[line]
			if line.has("manifold"):
				var m:Dictionary=line.manifold
				m.junction_cm=Grid.array(Grid.xyz(m.junction_cm))
				routes.append_array(m.get("branches",[]))
			for route in routes:
				route.diameter_mm=int(route.diameter_mm)
				for i in route.via_cm.size():
					route.via_cm[i]=Grid.array(Grid.xyz(route.via_cm[i]))
	return d

func load_data(hull: Dictionary, canonical: String, bridge) -> void:
	ship = bridge
	preview_hull = hull
	if build_on_deck != null:
		build_on_deck.visible=hull.get("lofted_shell",false)
		hull_paint_row.visible=build_on_deck.visible
	blueprint = canonical
	var free_build: bool = hull.get("block_hull",false)
	var length_m: float = 12.0 if hull.frames.is_empty() else hull.frames[-1].station-hull.frames[0].station
	var z := 0.0
	var beam := 0.0
	for f in hull.frames:
		for p in f.section:
			z = maxf(z,p.y)
			beam = maxf(beam,absf(p.x)*2)
	var limits := [maxi(40,ceili(length_m*1.5))*100,maxi(20,ceili(beam*1.5))*100,maxi(15,ceili(z*2))*100]
	data = _ints(hull.get("workbench",{"bounds":limits,"step_cm":25,"blocks":[],"links":[]}))
	ids = ids.filter(func(id):return _find(id)!={})
	var refit: bool = previous_name!=hull.name or (not free_build and not (stage.handles and stage.handles.toggle.button_pressed) and (previous_depth!=z or previous_length!=length_m))
	previous_depth=z
	previous_length=length_m
	if refit:
		ids.clear()
		for o in origin:
			o.value=0
		previous_name=hull.name
		stage.fit(length_m,z)
		if stage.size.x<10:
			_fit.call_deferred()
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
		if refit or cuts[i].max_value != max_cm:
			cuts[i].min_value = -max_cm if i!=2 else 0
			cuts[i].max_value = max_cm
			cuts[i].set_value_no_signal(max_cm)
	stage.step = data.step_cm
	if mode==6 and ids.size()==1:
		_pick_properties(_find(ids[0]))
	stage.cancel_drag()
	if refit and free_build and not data.blocks.is_empty():
		_fit()
	stage.geometry(hull,null if free_build else ship.design_mesh(canonical),ship,canonical)
	stage.spans.rebuild(data,ship,canonical)
	stage.decks.rebuild(hull,canonical,ship)
	if cladding != null:
		cladding.visible = stage.has_steel_shell
	_update()

func _set_deck_plane() -> void:
	var frames_now: Array = preview_hull.frames
	var middle: Dictionary = frames_now[frames_now.size()>>1]
	var top := 0.0
	for p in middle.section:
		top=maxf(top,p.y)
	elevation.value=roundi(top*100)
	choose(0)
	force_plane.button_pressed=true

func _paint_hull(zone: int) -> void:
	var paint: Array = preview_hull.get("shell_paint",["41464b","41464b"]).duplicate()
	paint[zone]=palette.color.to_html(false)
	edit_requested.emit({"kind":"shell_paint","paint":paint})

func _fit_boxes(blocks: Array) -> void:
	stage.fit_blocks(Select.bounds(blocks))

func _fit() -> void:
	if not is_inside_tree():
		return
	if not special and not groups["Каркас и шпангоуты"].folded and not frames.parts.is_empty():
		_fit_boxes(data.blocks+frames.parts)
	elif preview_hull.get("block_hull",false) and not data.blocks.is_empty():
		_fit_boxes(data.blocks)
	else:
		stage.fit(previous_length,previous_depth)

func _update() -> void:
	if data.is_empty() or cuts.size()!=3:
		return
	stage.cut = Vector3i(cuts[0].value,cuts[1].value,cuts[2].value)
	if house and not house.fold.folded:
		house.refresh()
	stage.pick_inside = mode==5 or (stage.xray and mode in [3,6])
	stage.update_model(data,ids,CHANNELS[channel.selected] if mode==5 else "")
	stage.shell.visible = not special and not preview_hull.get("block_hull",false)
	stage.guides.visible = stage.shell.visible and (stage.xray or stage.is_shell_preview)
	if not special:
		frames.refresh()
	_member_display()
	if navigator: navigator.layers()

func part_count() -> int:
	return data.blocks.size()+data.get("spans",[]).size()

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
		if s.value == data.step_cm and previous_kind not in PROFILES and mode!=6:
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
		Select.transform(d.blocks.filter(func(b):return b.id in ids),axis,flip,d.links)
		_commit(d)
	elif mode==7 and not clipboard.is_empty():
		Select.transform(clipboard.blocks,axis,flip,clipboard.links)
	else:
		var brush := _new_block(Vector3i.ZERO)
		Select.transform([brush],axis,flip)
		brush_axes = brush.axes
		if brush.kind=="propeller":
			drive_hand.set_pressed_no_signal(brush.drive.left_hand)
		for i in 3:
			dimensions[i].value = brush.size[i]
	_brush()

func _set_drive(b: Dictionary) -> void:
	b.drive={"diameter_cm":int(drive_diameter.value),"yaw_deg":int(drive_yaw.value),
		"tilt_deg":int(drive_tilt.value)}
	if b.kind=="shaft":
		b.drive.length_cm=int(drive_length.value)
	if b.kind=="propeller":
		b.drive.merge({"pitch_cm":int(drive_pitch.value),"blades":int(drive_blades.value),
			"left_hand":drive_hand.button_pressed,
			"channel":DRIVE_CHANNELS[maxi(0,drive_control.selected)]})

func _new_block(at: Vector3i) -> Dictionary:
	var colors := []
	var lit := []
	for i in 6:
		colors.append(palette.color.to_html(false))
		lit.append(glow.button_pressed)
	var b := {"at":Grid.array(at),"size":Grid.array(stage.brush),"id":1,"kind":TYPES.keys()[type.selected],
		"axes":brush_axes.duplicate(),"colors":colors,"glow":lit,"material":STOCK[stock_menu.selected],
		"active":enabled.button_pressed,"name":title.text if title.text!="" else type.text,"limit":angle.value}
	if b.kind in ["shaft","propeller"]:
		_set_drive(b)
	if b.kind in PROFILES:
		b.gauge_mm = int(gauge.value)
	if b.kind=="door" and b.material!="wood" and door_gap.value>0:
		b.door_gap_mm = int(door_gap.value)
	return b

func _place(at: Vector3i, dims := Vector3i.ZERO) -> void:
	var d := data.duplicate(true)
	var fragment: Dictionary = clipboard if mode==7 else {"blocks":[_new_block(at)],"links":[]}
	if mode==0 and dims!=Vector3i.ZERO:
		fragment.blocks[0].size = Grid.array(dims)
		if fragment.blocks[0].kind=="shaft":
			var axis:=absi(int(brush_axes[0]))-1
			fragment.blocks[0].drive.length_cm=dims[axis]
			for i in 3:
				if i!=axis:
					fragment.blocks[0].size[i]=int(drive_diameter.value)
	if fragment.is_empty() or fragment.blocks.is_empty():
		notice.emit("Сначала скопируйте или импортируйте сборку")
		return
	var copies := [{"fragment":fragment,"at":at}]
	for k in 3:
		if mirrors[k].button_pressed:
			for item in copies.duplicate():
				var reflected: Dictionary = item.fragment.duplicate(true)
				Select.transform(reflected.blocks,k,true,reflected.links)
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
	previous_kind = b.kind
	type.select(TYPES.keys().find(b.kind))
	door_gap.value = b.get("door_gap_mm",0)
	gauge.value = b.get("gauge_mm",6)
	stock_menu.select(STOCK.find(b.material))
	brush_axes = b.axes.duplicate()
	if b.kind in ["shaft","propeller"]:
		groups["Деталь и материал"].folded=false
		var d: Dictionary=b.get("drive",{})
		var side: int=(absi(int(brush_axes[0]))%3)
		drive_length.set_value_no_signal(d.get("length_cm",b.size[absi(int(brush_axes[0]))-1]))
		drive_yaw.set_value_no_signal(d.get("yaw_deg",0))
		drive_tilt.set_value_no_signal(d.get("tilt_deg",0))
		drive_diameter.set_value_no_signal(d.get("diameter_cm",b.size[side]))
		drive_pitch.set_value_no_signal(d.get("pitch_cm",85))
		drive_blades.set_value_no_signal(d.get("blades",4))
		drive_hand.set_pressed_no_signal(d.get("left_hand",false))
		drive_control.select(maxi(0,DRIVE_CHANNELS.find(d.get("channel","auto"))))
	for i in 3:
		dimensions[i].set_value_no_signal(b.size[i])
		origin[i].value = b.at[i]
	title.text = b.name
	angle.value = b.limit
	enabled.button_pressed = b.active
	palette.color = Color(b.colors[0])
	glow.button_pressed = b.glow[0]
	_brush()

func _action(_button_index: int, hit: Dictionary, shift: bool) -> void:
	if mode in [0,7]:
		_place(hit.at,hit.get("dims",Vector3i.ZERO))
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
				for i in 3:
					origin[i].value = box.position[i]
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
			if ids.size()==1 and b.kind in ["shaft","propeller"]:
				b.size=Grid.array(stage.brush)
				_set_drive(b)
			if b.kind=="door" and b.material!="wood" and door_gap.value>0:
				b.door_gap_mm=int(door_gap.value)
			else:
				b.erase("door_gap_mm")
			if b.kind in PROFILES:
				b.gauge_mm=int(gauge.value)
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
