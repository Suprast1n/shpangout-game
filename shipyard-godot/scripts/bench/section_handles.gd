extends Control
const Units := preload("res://scripts/bench/length_units.gd")
const LengthInput := preload("res://scripts/bench/length_input.gd")
## Ручки в поперечной плоскости. До отпускания ЛКМ меняется только эскиз.
var stage
var editor
var toggle := Button.new()
var tools := HBoxContainer.new()
var previous := Button.new()
var next := Button.new()
var focus_station := Button.new()
var open_section := Button.new()
var hovered_station := -1
var pending_station := -1
var pick_start := Vector2.ZERO
const PICK_RADIUS := 9.0
const TIE_RADIUS := 1.5
const CLICK_SLOP := 5.0
var info := Label.new()
var index := -1
var mirror := -1
var start := Vector2.ZERO
var axis_drag := preload("res://scripts/bench/axis_drag.gd").new()
var preview_axis := -1
var desired := Vector2.ZERO
var frame: Dictionary
var extrude := Button.new()
var reduction: SpinBox
var extension := {}
var influence := SpinBox.new()
var span: SpinBox
var widths: Array[SpinBox] = []
var preview := {}
var station := 0
var saved_help := ""

func setup(owner_editor, viewport_stage) -> void:
	editor = owner_editor
	stage = viewport_stage
	stage.add_child(self)
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	mouse_filter = MOUSE_FILTER_IGNORE
	clip_contents = true
	var bar := HBoxContainer.new()
	bar.mouse_filter = MOUSE_FILTER_IGNORE
	tools.mouse_filter = MOUSE_FILTER_IGNORE
	bar.position = Vector2(10,10)
	add_child(bar)
	bar.add_child(toggle)
	toggle.text = "Форма в 3D"
	toggle.toggle_mode = true
	toggle.toggled.connect(_activate)
	bar.add_child(tools)
	_sheet_setup(bar)
	tools.hide()
	previous.text = "‹ К корме"
	next.text = "К носу ›"
	previous.pressed.connect(func(): _step(-1))
	next.pressed.connect(func(): _step(1))
	focus_station.tooltip_text = "Приблизить выбранный шпангоут"
	focus_station.pressed.connect(_focus_frame)
	influence.custom_minimum_size.x = 164
	influence.prefix = "Радиус"
	influence.suffix = "м"
	influence.step = 0.1
	influence.max_value = 1000
	influence.allow_greater = true
	influence.tooltip_text = "Влияние вдоль корпуса. Ноль — только выбранный шпангоут."
	open_section.text = "В сечение"
	open_section.tooltip_text = "Открыть выбранный шпангоут в виде «Сечение»"
	open_section.pressed.connect(func(): editor._set_mode(0))
	for item in [previous,focus_station,next,open_section,influence,info]:
		tools.add_child(item)
	LengthInput.bind(influence,1.0,true)
	_extension_setup()
	_station_tools()
	info.add_theme_color_override("font_color",Color("ffda85"))
	stage.mouse_exited.connect(func(): _hover(-1))
	get_window().focus_exited.connect(cancel)
	visibility_changed.connect(func():
		if not is_visible_in_tree():
			plating.button_pressed = false
			toggle.button_pressed = false)

func _activate(on: bool) -> void:
	plating.visible = not on
	if on:
		plating.button_pressed = false
	stage.cancel_drag()
	tools.visible = on
	cancel()
	editor.bench._update()
	if on:
		saved_help = editor.bench.help.text
		_refresh_help()
		_focus_frame()
	else:
		editor.bench.help.text = saved_help

func _refresh_help() -> void:
	if extrude.button_pressed and toggle.button_pressed:
		editor.bench.help.text = "ЛКМ — вытянуть торец наружу и по высоте   ·   % — размер торца   ·   Esc — отменить"
		return
	if toggle.button_pressed:
		editor.bench.help.text = "ЛКМ по контуру — выбрать   ·   Shift — по одной оси   ·   Esc — отменить   ·   Шаг %s   ·   Симметрия %s" % [Units.length(editor.snap_step), "вкл." if editor.symmetry else "выкл."]

func _step(delta: int) -> void:
	editor.select_frame(station+delta)
	_focus_frame()

func sync() -> void:
	if rivet.toggle.button_pressed:
		rivet.refresh()
	wear.set_value_no_signal(editor.hull.get("steel_wear",0))
	cancel()
	visible = editor.hull.has("lofted_shell") and not editor.hull.frames.is_empty()
	if not visible:
		return
	station = editor.selected_frame
	frame = editor.hull.frames[station]
	_refresh_help()
	previous.disabled = station == 0
	next.disabled = station == editor.hull.frames.size()-1
	extrude.visible = previous.disabled or next.disabled
	if not extrude.visible:
		extrude.button_pressed = false
	refresh_units()

func refresh_units() -> void:
	_refresh_help()
	if not frame.is_empty():
		focus_station.text = "Шп. %d  ·  %s  +" % [station,Units.length(frame.station)]

func _focus_frame() -> void:
	var box := AABB(Vector3(frame.station,frame.section[0].y,-frame.section[0].x),Vector3.ZERO)
	for p in frame.section:
		box = box.expand(Vector3(frame.station,p.y,-p.x))
	stage.target = box.get_center()
	stage.yaw = 1.07 if station*2 >= editor.hull.frames.size()-1 else -1.07
	stage.pitch = 0.26
	stage.extent = maxf(1.0,maxf(box.size.z,box.size.y*1.7)*1.52)
	if extrude.button_pressed:
		stage.yaw = -0.5 if station==0 else 0.5
		stage.extent *= 1.65
	stage._camera()
	stage.update_grid()

func cancel() -> void:
	patch.clear()
	paint_start.x = -1
	extension = {}
	preview = {}
	index = -1
	mirror = -1
	pending_station = -1
	hovered_station = -1
	info.text = ""
	queue_redraw()

func _process(_dt: float) -> void:
	if plating.button_pressed:
		queue_redraw()
	if is_visible_in_tree() and toggle.button_pressed:
		queue_redraw()

func _project(f: Dictionary, i: int) -> Vector2:
	var p: Dictionary = f.section[i]
	var v := Vector2(p.x,p.y)
	if preview.has(f.station):
		v = preview[f.station].get(i,v)
	var world := Vector3(f.station,v.y,-v.x)
	if stage.camera.is_position_behind(world):
		return Vector2.INF
	return stage.camera.unproject_position(world)

func _draw() -> void:
	if plating.button_pressed:
		_draw_sheet()
		return
	if not visible or not toggle.button_pressed:
		return
	_draw_extension()
	if hovered_station>=0 and hovered_station!=station and index<0 and not extrude.button_pressed:
		_draw_hovered_frame(editor.hull.frames[hovered_station])
	var edge := Color("58f3d9")
	var hot := Color("ffd16e")
	for i in frame.section.size():
		var a := _project(frame,i)
		if not a.is_finite():
			continue
		var b := _project(frame,(i+1)%frame.section.size())
		if b.is_finite():
			draw_line(a,b,edge,2.4,true)
		if i == index or i == mirror:
			for direction in [-1,1]:
				var last := a
				var n: int = station+direction
				while n >= 0 and n < editor.hull.frames.size():
					var neighbor: Dictionary = editor.hull.frames[n]
					if i >= neighbor.section.size():
						break
					var end := _project(neighbor,i)
					if not end.is_finite():
						break
					draw_line(last,end,hot,2,true)
					if not preview.get(neighbor.station,{}).has(i):
						break
					draw_circle(end,4,hot)
					last = end
					n += direction
	for i in frame.section.size():
		var a := _project(frame,i)
		if a.is_finite():
			draw_circle(a,6,Color("082233"),true,-1,true)
			draw_circle(a,4,hot if i == index or i == mirror else edge,true,-1,true)

func _draw_hovered_frame(f: Dictionary) -> void:
	for i in f.section.size():
		var a := _project(f,i)
		var b := _project(f,(i+1)%f.section.size())
		if a.is_finite() and b.is_finite():
			draw_line(a,b,Color("ffda85"),2.4,true)


## Попадание на экране, а не пересечение с объёмом корпуса: каркас открыт
## в режиме формы. На пересечении линий выбираем ближайший к камере контур.
func _pick_frame(pixel: Vector2) -> int:
	var beside: Array[Vector3] = []
	var camera: Camera3D = stage.camera
	var inverse := camera.get_camera_transform().affine_inverse()
	var hit := -1
	var candidates := PackedVector3Array()
	var closest := PICK_RADIUS
	for n in editor.hull.frames.size():
		var f: Dictionary = editor.hull.frames[n]
		beside.clear()
		for p in f.section:
			var world := Vector3(f.station,p.y,-p.x)
			var depth := -(inverse*world).z
			if depth<=camera.near or depth>=camera.far:
				beside.append(Vector3.INF)
			else:
				var pos := camera.unproject_position(world)
				beside.append(Vector3(pos.x,pos.y,depth))
		for i in beside.size():
			var a := beside[i]
			var b := beside[(i+1)%beside.size()]
			if not a.is_finite() or not b.is_finite():
				continue
			var start_px := Vector2(a.x,a.y)
			var ab := Vector2(b.x-a.x,b.y-a.y)
			var fraction := clampf((pixel-start_px).dot(ab)/maxf(ab.length_squared(),0.000001),0.,1.)
			var distance := pixel.distance_to(start_px+ab*fraction)
			if distance>PICK_RADIUS:
				continue
			var depth := 1.0/lerpf(1.0/a.z,1.0/b.z,fraction)
			candidates.append(Vector3(distance,depth,n))
			closest=minf(closest,distance)
	var best_depth := INF
	for candidate in candidates:
		if candidate.x<=closest+TIE_RADIUS and candidate.y<best_depth:
			best_depth=candidate.y
			hit=int(candidate.z)
	return hit


func _hover(n: int) -> void:
	if hovered_station==n:
		return
	hovered_station=n
	if index<0:
		info.text="Выбрать шп. %d" % n if n>=0 and n!=station else ""
	queue_redraw()


func _begin(pixel: Vector2, hit: Vector2) -> void:
	var radius := 12.0
	for i in frame.section.size():
		var d := pixel.distance_to(_project(frame,i))
		if d < radius:
			index = i
			radius = d
	if index < 0:
		return
	var p: Dictionary = frame.section[index]
	start = pixel
	desired = Vector2(p.x,p.y)
	axis_drag.begin(hit, desired)
	preview_axis = -1
	if editor.symmetry and absf(p.x)>1e-9:
		for j in frame.section.size():
			var q: Dictionary = frame.section[j]
			if j!=index and absf(q.x+p.x)<1e-6 and absf(q.y-p.y)<1e-6:
				mirror = j
				break

func _spread() -> Array:
	preview.clear()
	var points := []
	var origin: Dictionary = frame.section[index]
	var delta := desired-Vector2(origin.x,origin.y)
	for n in editor.hull.frames.size():
		var f: Dictionary = editor.hull.frames[n]
		var distance := absf(f.station-frame.station)
		if n != station and distance >= influence.value:
			continue
		if f.section.size() != frame.section.size():
			continue
		var weight := 1.0 if n == station else 1.0-smoothstep(0.0,influence.value,distance)
		var p: Dictionary = f.section[index]
		var v := Vector2(p.x,p.y)+delta*weight if n != station else desired
		if editor.symmetry:
			v.x = 0.0 if absf(p.x)<1e-9 else signf(p.x)*maxf(0,signf(p.x)*v.x)
		preview[f.station] = {index:v}
		points.append([n,index,p.x if preview_axis==1 and delta.x==0.0 else v.x,p.y if preview_axis==0 and delta.y==0.0 else v.y])
		if editor.symmetry and absf(p.x)>1e-9:
			for j in f.section.size():
				var q: Dictionary = f.section[j]
				if j!=index and absf(q.x+p.x)<1e-6 and absf(q.y-p.y)<1e-6:
					preview[f.station][j] = Vector2(-v.x,v.y)
					points.append([n,j,q.x if preview_axis==1 and delta.x==0.0 else -v.x,q.y if preview_axis==0 and delta.y==0.0 else v.y])
					break
	return points

func handle(event: InputEvent) -> bool:
	if visible and plating.button_pressed:
		return _sheet_input(event)
	if not visible or not toggle.button_pressed:
		return false
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT:
		cancel()
		return false
	var left: bool = event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT
	var motion := event is InputEventMouseMotion
	if not left and not motion:
		return index>=0 or pending_station>=0
	if extrude.button_pressed:
		if not left and index<0:
			return event.button_mask==0
		_extension_event(event,left)
		return true
	if motion and index<0:
		if pending_station>=0 and pick_start.distance_to(event.position)>CLICK_SLOP:
			pending_station=-1
		if event.button_mask==0:
			_hover(_pick_frame(event.position))
			return true
		if event.button_mask & (MOUSE_BUTTON_MASK_RIGHT | MOUSE_BUTTON_MASK_MIDDLE):
			_hover(-1)
		return false
	if left and not event.pressed and index<0:
		var picked := pending_station
		pending_station=-1
		if picked>=0 and pick_start.distance_to(event.position)<=CLICK_SLOP and Rect2(Vector2.ZERO,size).has_point(event.position):
			if _pick_frame(event.position)==picked and station!=picked:
				editor.select_frame(picked)
		return true
	var point: Variant = stage._point(event.position,0,frame.station*100.0)
	var can_drag: bool = point!=null and absf(stage.camera.project_ray_normal(event.position).x)>=0.04
	if left and event.pressed:
		cancel()
		if can_drag:
			_begin(event.position,Vector2(point.y,point.z)*0.01)
		# Ручки текущего сечения всегда важнее попавшего под курсор контура.
		if index<0:
			pick_start=event.position
			pending_station=_pick_frame(event.position)
			_hover(pending_station)
		return true
	if not can_drag:
		cancel()
		info.text = "Поверните вид к торцу"
		return true
	var hit := Vector2(point.y,point.z)*0.01
	var old: Dictionary = frame.section[index]
	if not left:
		var threshold: float = 3.0 * stage.extent / maxf(size.y, 1.0)
		var raw := axis_drag.target(hit, desired, event.shift_pressed,
			editor.symmetry and absf(old.x)<1e-9, threshold)
		preview_axis = axis_drag.axis
		desired = raw if event.shift_pressed and preview_axis<0 else raw.snapped(Vector2.ONE*editor.snap_step)
		if preview_axis==0:
			desired.y = raw.y
		elif preview_axis==1:
			desired.x = raw.x
	if editor.symmetry:
		desired.x = 0.0 if absf(old.x)<1e-9 else signf(old.x)*maxf(0,signf(old.x)*desired.x)
	var points := _spread()
	info.text = " Y %s   Z %s" % [Units.length(desired.x),Units.length(desired.y)]
	if left:
		var commit := Rect2(Vector2.ZERO,size).has_point(event.position) and start.distance_to(event.position)>2.0
		cancel()
		if commit and not desired.is_equal_approx(Vector2(old.x,old.y)):
			editor._edit_plan({"kind":"section_drag","frame":station,"points":points})
	return true

func _station_tools() -> void:
	var open := Button.new()
	open.text = "Профиль"
	open.toggle_mode = true
	tools.add_child(open)
	var panel := PanelContainer.new()
	add_child(panel)
	panel.position = Vector2(10,54)
	panel.hide()
	open.toggled.connect(panel.set_visible)
	toggle.toggled.connect(func(_on): open.button_pressed = false)
	var column := VBoxContainer.new()
	panel.add_child(column)
	var label := Label.new()
	label.text = "Новый шпангоут · отступ"
	column.add_child(label)
	span = _field(column,"",1.0,0.05,1000,0.01,"м")
	var row := HBoxContainer.new()
	column.add_child(row)
	for direction in [-1,1]:
		var add := Button.new()
		add.text = "+ к корме" if direction<0 else "+ к носу"
		add.pressed.connect(_insert.bind(direction))
		row.add_child(add)
	column.add_child(HSeparator.new())
	var title := Label.new()
	title.text = "Ширина сечения"
	column.add_child(title)
	for name_part in ["Верх","Середина","Низ"]:
		widths.append(_field(column,name_part,100,1,500,1,"%"))
	var apply := Button.new()
	apply.text = "Изменить ширину"
	apply.pressed.connect(_reshape)
	column.add_child(apply)

func _field(parent: Control, caption: String, initial: float, low: float, high: float, increment: float, unit: String) -> SpinBox:
	var field := SpinBox.new()
	field.min_value = low
	field.max_value = high
	field.step = increment
	field.value = initial
	field.prefix = caption
	field.suffix = unit
	field.custom_minimum_size.x = 200
	parent.add_child(field)
	if unit in ["м","мм"]:
		LengthInput.bind(field,1.0 if unit=="м" else 0.001,unit=="м",increment)
	return field

func _insert(direction: int) -> void:
	var x: float = frame.station+direction*span.value
	var count: int = editor.hull.frames.size()
	editor._edit_plan({"kind":"local_station","frame":station,"station":x})
	if editor.hull.frames.size()==count+1:
		for i in editor.hull.frames.size():
			if absf(editor.hull.frames[i].station-x)<0.000001:
				editor.select_frame(i)
				_focus_frame()
				editor._status.text = "Новый шпангоут на %s. Киль и детали остались на месте." % Units.length(x)
				break

func _reshape() -> void:
	var bottom := INF
	var top := -INF
	for p in frame.section:
		bottom = minf(bottom,p.y)
		top = maxf(top,p.y)
	if top<=bottom or widths.all(func(w): return w.value==100):
		return
	var points := []
	for i in frame.section.size():
		var p: Dictionary = frame.section[i]
		var height: float = (p.y-bottom)/(top-bottom)
		var lower := lerpf(widths[2].value,widths[1].value,smoothstep(0,0.5,height))
		var scale_x := lerpf(lower,widths[0].value,smoothstep(0.5,1,height))/100.0
		points.append([station,i,p.x*scale_x,p.y])
	var before: String = editor.current_json()
	editor._edit_plan({"kind":"section_drag","frame":station,"points":points})
	if before != editor.current_json():
		for field in widths:
			field.value = 100
		editor._status.text = "Ширина шпангоута изменена."

# Торец остаётся поперечным сечением, общим для обшивки и гидростатики.
func _extension_setup() -> void:
	extrude.text = "Вылет"
	extrude.toggle_mode = true
	extrude.tooltip_text = "На носу или корме тяните точку наружу и по высоте. Процент задаёт размер нового торца."
	tools.add_child(extrude)
	reduction = _field(tools,"",25,1,100,1,"%")
	reduction.custom_minimum_size.x = 96
	reduction.hide()
	extrude.toggled.connect(func(on):
		cancel()
		reduction.visible = on
		influence.visible = not on
		if on:
			_focus_frame()
		_refresh_help())
	toggle.toggled.connect(func(on):
		if not on:
			extrude.button_pressed = false)

func _extension_event(event: InputEvent, left: bool) -> void:
	if left and event.pressed:
		cancel()
		_begin(event.position,Vector2.ZERO)
		return
	if index<0:
		return
	var anchor: Dictionary = frame.section[index]
	var a: Variant = stage._point(start,1,anchor.x*100)
	var b: Variant = stage._point(event.position,1,anchor.x*100)
	if a==null or b==null or absf(stage.camera.project_ray_normal(event.position).z)<0.05:
		cancel()
		info.text = "Поверните вид к борту"
		return
	var dx := snappedf((b.x-a.x)*0.01,editor.snap_step)
	var dz := snappedf((b.z-a.z)*0.01,editor.snap_step)
	var direction := -1 if station==0 else 1
	extension = {}
	if dx*direction >= 0.05-1e-8:
		var ratio := reduction.value/100.0
		var section := []
		for p in frame.section:
			section.append({"x":p.x*ratio,"y":anchor.y+dz+(p.y-anchor.y)*ratio})
		extension = {"station":frame.station+dx,"section":section}
		info.text = " X %s  Z %s" % [Units.length(dx),Units.length(dz)]
	else:
		info.text = "Тяните наружу от %s" % Units.length(0.05,0.01)
	if left:
		var shape := extension
		cancel()
		if shape.is_empty() or not Rect2(Vector2.ZERO,size).has_point(event.position):
			return
		var count: int = editor.hull.frames.size()
		editor._edit_plan({"kind":"local_station","frame":station,"station":shape.station,"end_section":shape.section})
		if editor.hull.frames.size()==count+1:
			editor.select_frame(0 if direction<0 else count)
			editor._status.text = "Вылет %s. Киль и блоки остались на месте." % Units.length(absf(dx))

func _draw_extension() -> void:
	if extension.is_empty():
		return
	for i in frame.section.size():
		var a := _project(frame,i)
		var b := _project(extension,i)
		var c := _project(extension,(i+1)%frame.section.size())
		if b.is_finite() and c.is_finite():
			draw_line(b,c,Color("ffd16e"),3,true)
		if a.is_finite() and b.is_finite():
			draw_line(a,b,Color("ffda85") if i==index else Color("ffda8599"),2 if i==index else 1,true)

var cutter := preload("res://scripts/bench/plate_outline.gd").new()
var contour := Button.new()
var plating := Button.new()
var rivet := preload("res://scripts/bench/rivet_tool.gd").new()
var pin_uv := Vector2.ZERO
var alloy := OptionButton.new()
var gauge: SpinBox
var sheet_hint := Label.new()
var paint_start := Vector2i(-1,-1)
var patch := {}
var wear: SpinBox
var split: SpinBox
var sheet_hit := Vector2i(-1,-1)

func _sheet_setup(bar: HBoxContainer) -> void:
	plating.text = "Листы"
	plating.toggle_mode = true
	bar.add_child(plating)
	var options := HBoxContainer.new()
	bar.add_child(options)
	options.hide()
	for material in ["Сталь","Алюминий","Снять"]:
		alloy.add_item(material)
	options.add_child(alloy)
	gauge = _field(options,"",8,0.5,100,0.5,"мм")
	gauge.custom_minimum_size.x = 115
	alloy.item_selected.connect(func(i):gauge.visible=i!=2)
	options.add_child(sheet_hint)
	var extra := HBoxContainer.new()
	extra.position = Vector2(10,52)
	add_child(extra)
	extra.hide()
	split = _field(extra,"Разрез",50,1,99,1,"%")
	split.custom_minimum_size.x = 158
	split.tooltip_text = "Ctrl + ЛКМ добавляет шпангоут на указанной доле пролёта от кормы"
	wear = _field(extra,"Износ",0,0,100,1,"%")
	wear.custom_minimum_size.x = 154
	wear.value_changed.connect(func(v):
		if int(v)!=int(editor.hull.get("steel_wear",0)):
			editor._edit_plan({"kind":"steel_wear","frame":0,"percent":int(v)}))
	var tip := Label.new()
	tip.text = "Ctrl — разрез   ·   Shift — кисть"
	extra.add_child(tip)
	contour.text="Контур"
	contour.toggle_mode=true
	extra.add_child(contour)
	cutter.setup(editor,contour)
	rivet.setup(self, options, extra)
	plating.toggled.connect(func(on):
		rivet.toggle.button_pressed = false
		editor.bench._update()
		stage.cancel_drag()
		patch.clear()
		paint_start.x = -1
		contour.button_pressed = false
		extra.visible = on
		options.visible = on
		sheet_hit = Vector2i(-1,-1)
		sheet_hint.text = "ЛКМ по участку между шпангоутами"
		if on:
			toggle.button_pressed = false
		queue_redraw())

func _sheet_quad(n: int,j: int) -> PackedVector3Array:
	var a: Dictionary = editor.hull.frames[n]
	var b: Dictionary = editor.hull.frames[n+1]
	var k: int = (j+1)%a.section.size()
	return PackedVector3Array([stage.frame_profiles.point(a,j),stage.frame_profiles.point(a,k),
		stage.frame_profiles.point(b,k),stage.frame_profiles.point(b,j)])

func _pick_sheet(pixel: Vector2) -> Vector2i:
	var o: Vector3 = stage.camera.position
	var ray: Vector3 = stage.camera.project_ray_normal(pixel)
	var best := INF
	var hit := Vector2i(-1,-1)
	var stride := 1 << int(editor.hull.get("lofted_refinements",0))
	for n in editor.hull.frames.size()-1:
		for j in editor.hull.frames[n].section.size():
			var row: int = int(float(j) / stride)
			if row==5:
				continue
			var q := _sheet_quad(n,j)
			for k in [1,2]:
				var p: Variant = Geometry3D.ray_intersects_triangle(o,ray,q[0],q[k],q[k+1])
				if p!=null and o.distance_squared_to(p)<best:
					best = o.distance_squared_to(p)
					hit = Vector2i(n,row)
					var bary := Geometry3D.get_triangle_barycentric_coords(p, q[0], q[k], q[k+1])
					var u := bary.z if k == 1 else bary.y + bary.z
					var v := bary.y + bary.z if k == 1 else bary.y
					pin_uv = Vector2(u, (float(j % stride) + v) / stride).clamp(Vector2.ZERO, Vector2.ONE)
	return hit

func _sheet_input(event: InputEvent) -> bool:
	var click: bool = event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_LEFT
	if event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_RIGHT:
		cancel()
		return false
	if not click and not (event is InputEventMouseMotion and (event.button_mask==0 or paint_start.x>=0)):
		return false
	sheet_hit = _pick_sheet(event.position)
	if click and event.pressed:
		cancel()
		if contour.button_pressed and sheet_hit.x>=0:
			cutter.edit(sheet_hit,self)
			return true
		rivet.start = pin_uv
		if not rivet.toggle.button_pressed and sheet_hit.x>=0 and event.ctrl_pressed:
			var n := sheet_hit.x
			var x := lerpf(editor.hull.frames[n].station,editor.hull.frames[n+1].station,split.value/100.0)
			editor._edit_plan({"kind":"local_station","frame":n,"station":x})
			return true
		paint_start = sheet_hit
	if paint_start.x>=0 and sheet_hit.x>=0:
		if rivet.toggle.button_pressed:
			patch.clear()
			if (paint_start.y < 5) == (sheet_hit.y < 5):
				if rivet.mode.selected == 0:
					patch[paint_start] = true
				else:
					for n in range(mini(paint_start.x, sheet_hit.x), maxi(paint_start.x, sheet_hit.x) + 1):
						patch[Vector2i(n, paint_start.y)] = true
		elif event.shift_pressed:
			patch[sheet_hit] = true
		else:
			patch.clear()
			if (paint_start.y<5)==(sheet_hit.y<5):
				for n in range(mini(paint_start.x,sheet_hit.x),maxi(paint_start.x,sheet_hit.x)+1):
					for j in range(mini(paint_start.y,sheet_hit.y),maxi(paint_start.y,sheet_hit.y)+1):
						patch[Vector2i(n,j)] = true
		sheet_hint.text = "Участков: %d · Esc — отмена" % patch.size()
	if click and not event.pressed:
		if rivet.toggle.button_pressed:
			if not patch.is_empty() and sheet_hit.x >= 0 and Rect2(Vector2.ZERO, size).has_point(event.position):
				rivet.install(patch.duplicate(), paint_start.x)
			cancel()
			rivet.hover(sheet_hit)
			return true
		var panels := []
		for cell in patch:
			panels.append([cell.x,cell.y])
		cancel()
		if not panels.is_empty() and sheet_hit.x>=0 and Rect2(Vector2.ZERO,size).has_point(event.position) and (alloy.selected!=2 or editor.hull.lofted_shell):
			editor._edit_plan({"kind":"sheet","frame":sheet_hit.x,"panels":panels,
				"material":2 if alloy.selected==1 else 1,"mm":0.0 if alloy.selected==2 else gauge.value})
	if paint_start.x < 0 and rivet.toggle.button_pressed:
		rivet.hover(sheet_hit)
		return true
	if paint_start.x<0:
		sheet_hint.text = "ЛКМ — тянуть по корпусу"
		if sheet_hit.x>=0:
			var value: Array = editor.hull.get("sheets",{}).get(str(sheet_hit.x*11+sheet_hit.y),[])
			var state := "сталь" if editor.hull.lofted_shell else "открыто"
			if not value.is_empty():
				state = "открыто" if value[1]==0 else "%s %s" % ["сталь" if value[0]==1 else "алюм.",Units.length(value[1]*0.001,0.001,1)]
			sheet_hint.text = "Шп. %d–%d · %s" % [sheet_hit.x,sheet_hit.x+1,state]
	return true

func _draw_sheet() -> void:
	if patch.is_empty():
		_outline(sheet_hit)
	else:
		for cell in patch:
			_outline(cell)

func _outline(cell: Vector2i) -> void:
	if cell.x<0 or cell.x+1>=editor.hull.frames.size():
		return
	if rivet.toggle.button_pressed:
		rivet.preview(cell)
	var stride := 1 << int(editor.hull.get("lofted_refinements",0))
	for k in stride:
		var line := PackedVector2Array()
		for p in _sheet_quad(cell.x,cell.y*stride+k):
			if stage.camera.is_position_behind(p):
				return
			line.append(stage.camera.unproject_position(p))
		line.append(line[0])
		var removing: bool = rivet.mode.selected == 3 if rivet.toggle.button_pressed else alloy.selected == 2
		draw_polyline(line, Color("ff856b") if removing else Color("59efd4"), 2, true)
