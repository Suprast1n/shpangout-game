extends Control
## Ручки в поперечной плоскости. До отпускания ЛКМ меняется только эскиз.
var stage
var editor
var toggle := Button.new()
var tools := HBoxContainer.new()
var previous := Button.new()
var next := Button.new()
var focus_station := Button.new()
var info := Label.new()
var index := -1
var mirror := -1
var start := Vector2.ZERO
var offset := Vector2.ZERO
var desired := Vector2.ZERO
var frame: Dictionary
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
	tools.hide()
	previous.text = "‹ К корме"
	next.text = "К носу ›"
	previous.pressed.connect(func(): _step(-1))
	next.pressed.connect(func(): _step(1))
	focus_station.tooltip_text = "Приблизить выбранный шпангоут"
	focus_station.pressed.connect(_focus_frame)
	for item in [previous,focus_station,next,info]:
		tools.add_child(item)
	info.add_theme_color_override("font_color",Color("ffda85"))
	visibility_changed.connect(func():
		if not is_visible_in_tree():
			toggle.button_pressed = false)

func _activate(on: bool) -> void:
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
	if toggle.button_pressed:
		editor.bench.help.text = "ЛКМ — тянуть точку   ·   Esc — отменить   ·   Шаг %.2f м   ·   Симметрия %s" % [editor.snap_step, "вкл." if editor.symmetry else "выкл."]

func _step(delta: int) -> void:
	editor.select_frame(station+delta)
	_focus_frame()

func sync() -> void:
	cancel()
	visible = editor.hull.has("lofted_shell") and not editor.hull.frames.is_empty()
	if not visible:
		return
	station = editor.selected_frame
	frame = editor.hull.frames[station]
	_refresh_help()
	previous.disabled = station == 0
	next.disabled = station == editor.hull.frames.size()-1
	focus_station.text = "Шп. %d  ·  %.2f м  +" % [station,frame.station]

func _focus_frame() -> void:
	var box := AABB(Vector3(frame.station,frame.section[0].y,-frame.section[0].x),Vector3.ZERO)
	for p in frame.section:
		box = box.expand(Vector3(frame.station,p.y,-p.x))
	stage.target = box.get_center()
	stage.yaw = 1.07 if station*2 >= editor.hull.frames.size()-1 else -1.07
	stage.pitch = 0.26
	stage.extent = maxf(1.0,maxf(box.size.z,box.size.y*1.7)*1.52)
	stage._camera()
	stage.update_grid()

func cancel() -> void:
	index = -1
	mirror = -1
	info.text = ""
	queue_redraw()

func _process(_dt: float) -> void:
	if is_visible_in_tree() and toggle.button_pressed:
		queue_redraw()

func _project(f: Dictionary, i: int) -> Vector2:
	var p: Dictionary = f.section[i]
	var v := Vector2(p.x,p.y)
	if f.station == frame.station:
		if i == index:
			v = desired
		elif i == mirror:
			v = Vector2(-desired.x,desired.y)
	var world := Vector3(f.station,v.y,-v.x)
	if stage.camera.is_position_behind(world):
		return Vector2.INF
	return stage.camera.unproject_position(world)

func _draw() -> void:
	if not visible or not toggle.button_pressed:
		return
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
			for n in [station-1,station+1]:
				if n >= 0 and n < editor.hull.frames.size() and i < editor.hull.frames[n].section.size():
					var end := _project(editor.hull.frames[n],i)
					if end.is_finite():
						draw_line(a,end,hot,2,true)
	for i in frame.section.size():
		var a := _project(frame,i)
		if a.is_finite():
			draw_circle(a,6,Color("082233"),true,-1,true)
			draw_circle(a,4,hot if i == index or i == mirror else edge,true,-1,true)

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
	offset = desired-hit
	if editor.symmetry and absf(p.x)>1e-9:
		for j in frame.section.size():
			var q: Dictionary = frame.section[j]
			if j!=index and absf(q.x+p.x)<1e-6 and absf(q.y-p.y)<1e-6:
				mirror = j
				break

func handle(event: InputEvent) -> bool:
	if not visible or not toggle.button_pressed:
		return false
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT:
		cancel()
		return false
	var left: bool = event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT
	if not left and index < 0:
		return event is InputEventMouseMotion and event.button_mask == 0
	if not left and not event is InputEventMouseMotion:
		return true
	var point: Variant = stage._point(event.position,0,frame.station*100.0)
	if point == null or absf(stage.camera.project_ray_normal(event.position).x)<0.04:
		cancel()
		info.text = "Поверните вид к торцу"
		return true
	var hit := Vector2(point.y,point.z)*0.01
	if left and event.pressed:
		cancel()
		_begin(event.position,hit)
	elif index >= 0:
		var old: Dictionary = frame.section[index]
		desired = (hit+offset).snapped(Vector2.ONE*editor.snap_step)
		if editor.symmetry:
			desired.x = 0.0 if absf(old.x)<1e-9 else signf(old.x)*maxf(0,signf(old.x)*desired.x)
		info.text = " Y %.2f   Z %.2f м" % [desired.x,desired.y]
		if left:
			var commit := Rect2(Vector2.ZERO,size).has_point(event.position) and start.distance_to(event.position)>2.0
			var i := index
			cancel()
			if commit and not desired.is_equal_approx(Vector2(old.x,old.y)):
				editor._edit_plan({"kind":"point","frame":station,"point":i,"x":desired.x,"y":desired.y,"symmetry":editor.symmetry})
	return true
