extends VBoxContainer
## Вид сверху. Ввод в метрах, физика и канонический чертёж остаются в ядре.
signal edit_requested(edit: Dictionary)

const TOOLS := {"wall":"Стена", "floor":"Пол", "door":"Дверь", "stairs":"Лестничный проём", "window":"Окно", "vent":"Вентиляция", "pump":"Насос"}
const SURFACES := {"steel":"Сталь", "wood":"Дерево", "aluminum":"Алюминий"}
const COLORS := {"steel":Color("9fb5cb"), "wood":Color("eab879"), "aluminum":Color("e5eef3"), "door":Color("f7c85a"), "stairs":Color("6fe1b0"), "window":Color("76d5ff"), "vent":Color("c5abfc"), "pump":Color("ff8970")}
const GRID := [0.25, 0.1, 0.5, 1.0, 0.0]
const TEXT := Color("a6c6d6")

var canvas := Control.new()
var metrics := Label.new()
var info := Label.new()
var level := SpinBox.new()
var height := SpinBox.new()
var stock := OptionButton.new()
var snap := OptionButton.new()
var tool := "wall"
var bounds := Rect2()
var outline := PackedVector2Array()
var parts: Array = []
var zoom := 1.0
var pan := Vector2.ZERO
var start := Vector2.ZERO
var cursor := Vector2.ZERO
var drawing := false
var hover := false

func _ready() -> void:
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	var row := HFlowContainer.new()
	add_child(row)
	var group := ButtonGroup.new()
	for key in TOOLS:
		var b := Button.new()
		b.text = TOOLS[key]
		b.toggle_mode = true
		b.button_group = group
		b.button_pressed = key == tool
		b.pressed.connect(_choose.bind(key))
		row.add_child(b)
	row.add_child(VSeparator.new())
	for label in SURFACES.values():
		stock.add_item(label)
	row.add_child(stock)
	stock.tooltip_text = "Материал листов стен и настила"
	row = HFlowContainer.new()
	add_child(row)
	for spin in [level, height]:
		var label := Label.new()
		label.text = "Отметка Z" if spin == level else "Высота"
		row.add_child(label)
		spin.custom_minimum_size.x = 115
		spin.suffix = "м"
		spin.step = 0.01
		spin.min_value = -100 if spin == level else 0.01
		spin.max_value = 100
		spin.value_changed.connect(func(_value): canvas.queue_redraw())
		row.add_child(spin)
	level.value = 0
	height.value = 3
	for step in GRID:
		snap.add_item("Сетка %s м" % step if step else "Без привязки")
	row.add_child(snap)
	var reset := Button.new()
	reset.text = "Вписать"
	reset.pressed.connect(_reset)
	row.add_child(reset)
	row.add_child(metrics)
	add_child(canvas)
	canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	canvas.mouse_default_cursor_shape = Control.CURSOR_CROSS
	canvas.clip_contents = true
	canvas.draw.connect(_render)
	canvas.gui_input.connect(_input_plan)
	canvas.mouse_entered.connect(func(): hover = true)
	canvas.mouse_exited.connect(func(): hover = false; canvas.queue_redraw())
	visibility_changed.connect(func(): drawing = false)
	info.text = "ЛКМ тянуть — построить   ·   ПКМ — убрать   ·   Колесо — масштаб   ·   СКМ — сдвиг"
	add_child(info)

func _reset() -> void:
	zoom = 1.0
	pan = Vector2.ZERO
	canvas.queue_redraw()

func _choose(key: String) -> void:
	tool = key
	drawing = false
	height.editable = _vertical(tool)
	stock.disabled = tool not in ["wall", "floor"]
	canvas.queue_redraw()

func _vertical(kind: String) -> bool:
	return kind in ["wall", "door", "window"]

func set_hull(hull: Dictionary) -> void:
	parts = hull.get("parts", [])
	var left := PackedVector2Array()
	var right := PackedVector2Array()
	var bottom := INF
	var top := -INF
	for frame in hull.frames:
		var port := INF
		var starboard := -INF
		for p in frame.section:
			port = minf(port, p.x)
			starboard = maxf(starboard, p.x)
			bottom = minf(bottom, p.y)
			top = maxf(top, p.y)
		left.append(Vector2(frame.station, port))
		right.append(Vector2(frame.station, starboard))
	right.reverse()
	outline = left + right
	outline.append(left[0])
	var extents := Rect2(left[0], Vector2.ZERO)
	for point in outline:
		extents = extents.expand(point)
	if extents != bounds or level.max_value != top:
		bounds = extents
		level.min_value = bottom
		level.max_value = top
		level.value = bottom
		height.value = top - bottom
		_reset()
	canvas.queue_redraw()

func _scale_factor() -> float:
	var room := canvas.size - Vector2(124, 114)
	return maxf(0.01, minf(room.x / bounds.size.x, room.y / bounds.size.y)) * zoom

func screen(p: Vector2) -> Vector2:
	return canvas.size * 0.5 + pan + (p - bounds.get_center()) * _scale_factor()

func _world(pos: Vector2) -> Vector2:
	var raw := bounds.get_center() + (pos - canvas.size * 0.5 - pan) / _scale_factor()
	var step: float = GRID[snap.selected]
	var p := raw.snappedf(step if step > 0 else 0.001)
	# На свободном плане также можно точно попасть в существующий край.
	for axis in 2:
		var dist := 5.0 / _scale_factor()
		for value in [bounds.position[axis], bounds.end[axis]]:
			if absf(value - raw[axis]) < dist:
				dist = absf(value - raw[axis])
				p[axis] = value
		for part in parts:
			for corner in [part.a, part.b]:
				if absf(corner[axis] - raw[axis]) < dist:
					dist = absf(corner[axis] - raw[axis])
					p[axis] = corner[axis]
	return p.clamp(bounds.position, bounds.end)

func _proposal() -> Dictionary:
	var end := cursor
	if _vertical(tool):
		if absf(end.x - start.x) > absf(end.y - start.y):
			end.y = start.y
		else:
			end.x = start.x
	elif tool == "pump":
		end = start
	var lo := start.min(end)
	var hi := start.max(end)
	var z := level.value
	var ceiling := minf(level.max_value, z + height.value) if _vertical(tool) else z
	return {"kind": tool, "material": SURFACES.keys()[stock.selected],
		"a":[lo.x, lo.y, z], "b":[hi.x, hi.y, ceiling]}

func _input_plan(event: InputEvent) -> void:
	if not event is InputEventMouse:
		return
	if event is InputEventMouseMotion and event.button_mask & MOUSE_BUTTON_MASK_MIDDLE:
		pan += event.relative
	cursor = _world(event.position)
	if event is InputEventMouseButton:
		if event.pressed and event.button_index in [MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN]:
			var old := zoom
			zoom = clampf(zoom * (1.25 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 0.8), 0.5, 40.0)
			pan += (event.position - canvas.size * 0.5 - pan) * (1.0 - zoom / old)
		elif event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
			if not drawing:
				_erase(event.position)
			drawing = false
		elif event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				start = cursor
				drawing = true
			elif drawing:
				drawing = false
				edit_requested.emit({"kind":"place", "part":_proposal()})
	canvas.queue_redraw()

func _active(p: Dictionary) -> bool:
	return is_equal_approx(p.a[2], level.value) or (p.a[2] < level.value and level.value < p.b[2])

func _rect(p: Dictionary) -> Rect2:
	return Rect2(screen(Vector2(p.a[0],p.a[1])), Vector2(p.b[0]-p.a[0],p.b[1]-p.a[1]) * _scale_factor())

func _erase(at: Vector2) -> void:
	for i in range(parts.size()-1, -1, -1):
		if _active(parts[i]) and _rect(parts[i]).grow(6).has_point(at):
			edit_requested.emit({"kind":"erase","index":i})
			return

func _panel(p: Dictionary, active: bool, preview := false) -> void:
	var r := _rect(p)
	var color: Color = COLORS.get(p.kind, COLORS[p.material])
	if not active:
		color.a = 0.22
	if preview:
		color = Color("fff3b7")
	if _vertical(p.kind):
		canvas.draw_line(r.position, r.end, color, 5, true)
		if p.kind != "wall":
			canvas.draw_circle(r.position, 4, color)
			canvas.draw_circle(r.end, 4, color)
	elif p.kind == "pump":
		canvas.draw_circle(r.position, 8, color)
		canvas.draw_circle(r.position, 4, Color("122638"))
	else:
		canvas.draw_rect(r, Color(color, color.a * 0.17))
		canvas.draw_rect(r, color, false, 2)
		if p.kind in ["stairs", "vent"]:
			for i in range(1, 6):
				var pos := r.position + Vector2(0, r.size.y * i / 6.0)
				canvas.draw_line(pos, pos + Vector2(r.size.x, 0), color, 1.5)
		if p.kind == "vent":
			canvas.draw_line(r.position, r.end, color, 2)

func _render() -> void:
	canvas.draw_rect(Rect2(Vector2.ZERO, canvas.size), Color("102132"))
	if outline.is_empty():
		return
	var shape := PackedVector2Array()
	for p in outline:
		shape.append(screen(p))
	canvas.draw_colored_polygon(shape, Color("18374b"))
	var unit := _scale_factor()
	var spacing := maxf(GRID[snap.selected], 0.1)
	while unit * spacing < 9:
		spacing *= 2
	var origin := screen(Vector2.ZERO)
	for axis in 2:
		var vector := Vector2.RIGHT if axis == 0 else Vector2.DOWN
		var from := floori(-origin[axis] / (unit * spacing))
		for i in range(from, from + int(canvas.size[axis] / (unit * spacing)) + 2):
			var point := vector * (origin[axis] + i * unit * spacing)
			var col := Color("417588") if i == 0 else Color("ffffff16")
			canvas.draw_line(point, point + vector.orthogonal().abs() * canvas.size, col)
	canvas.draw_polyline(shape, Color("75afc4"), 2, true)
	for active in [false,true]:
		for part in parts:
			if _active(part) == active:
				_panel(part, active)
	var note := "X %.2f   Y %.2f м" % [cursor.x, cursor.y]
	if drawing:
		var p := _proposal()
		_panel(p, true, true)
		note += "    ·    %.2f × %.2f × %.2f м" % [p.b[0]-p.a[0], p.b[1]-p.a[1], p.b[2]-p.a[2]]
	elif hover:
		canvas.draw_circle(screen(cursor), 4, Color("ffe6a9"))
	var font := ThemeDB.fallback_font
	canvas.draw_string(font, Vector2(16, 25), "ЛЕВЫЙ БОРТ    /    Z %.2f м    /    %d дет." % [level.value, parts.size()], 0, -1, 14, TEXT)
	canvas.draw_string(font, Vector2(16, canvas.size.y-16), "ПРАВЫЙ БОРТ     ·     " + note, 0, -1, 14, TEXT)
	canvas.draw_string(font, Vector2(canvas.size.x-90, 25), "НОС →", 0, -1, 14, TEXT)
