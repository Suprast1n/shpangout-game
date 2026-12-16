extends VBoxContainer
## Карта расчётных ячеек. Геометрия и объёмы поступают из flooding_report.
signal smoke_requested(index: int)
var smoke := Button.new()
var canvas := Control.new()
var decks := OptionButton.new()
var label := Label.new()
var cells: Array = []
var levels: Array = []
var selected := -1
var boxes: Dictionary = {}
var bounds := Rect2()

func _ready() -> void:
	var row := HBoxContainer.new()
	add_child(row)
	row.add_child(decks)
	row.add_child(label)
	smoke.text = "Дым 10 г"
	smoke.pressed.connect(func():smoke_requested.emit(selected))
	row.add_child(smoke)
	label.add_theme_font_size_override("font_size", 14)
	decks.item_selected.connect(func(_i): selected = -1; canvas.queue_redraw())
	canvas.custom_minimum_size.y = 158
	canvas.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	canvas.tooltip_text = "Сверху левый борт, нос справа. Нажмите на ячейку, затем F6 для учебной течи."
	add_child(canvas)
	canvas.draw.connect(_render)
	canvas.gui_input.connect(_pick)

func _pick(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		for i in boxes:
			if boxes[i].has_point(event.position):
				selected = i
				canvas.queue_redraw()
				return

func update_cells(data: Array) -> void:
	if cells.size() != data.size() or (not data.is_empty() and cells[0].bounds_m != data[0].bounds_m):
		selected = -1
		levels.clear()
		decks.clear()
		for c in data:
			var b: Array = c.bounds_m
			var r := Rect2(b[0], b[1], b[3]-b[0], b[4]-b[1])
			bounds = r if levels.is_empty() else bounds.merge(r)
			if not levels.has(b[2]):
				levels.append(b[2])
		levels.sort()
		for z in levels:
			decks.add_item("Z %.2f м" % z)
	cells = data
	smoke.disabled = selected < 0
	if selected >= 0:
		var c: Dictionary = cells[selected]
		label.text = "%s   %.3f м³   %+.3f м³/с   ·   F6 течь" % [c.name,c.water_m3,c.net_flow_m3s]
	else:
		label.text = "ЛБ сверху  ·  Нос →  ·  ЛКМ для выбора"
	canvas.queue_redraw()

func _render() -> void:
	boxes.clear()
	canvas.draw_rect(Rect2(Vector2.ZERO,canvas.size),Color("102132"))
	if levels.is_empty():
		return
	var z: float = levels[decks.selected]
	var factor := minf((canvas.size.x-12)/bounds.size.x, (canvas.size.y-12)/bounds.size.y)
	var origin := canvas.size/2 - bounds.get_center()*factor
	for c in cells:
		var b: Array = c.bounds_m
		if b[2] > z or b[5] <= z:
			continue
		var r := Rect2(origin + Vector2(b[0],b[1])*factor, Vector2(b[3]-b[0],b[4]-b[1])*factor)
		boxes[int(c.index)] = r
		var wet: bool = c.water_m3 > 0.00001
		var color := Color("24475b")
		if wet:
			color = Color("147ba5").lerp(Color("32dfee"), clampf(c.level_m-b[2],0,1))
		if c.smoke_g>0.00001:
			color=color.lerp(Color("ebac62"),0.55)
		canvas.draw_rect(r, color)
		canvas.draw_rect(r, Color("7ea3b8"), false, 1)
		if r.size.x > 45 and r.size.y > 18:
			var caption: String = "%.2f м³" % c.water_m3 if wet and r.size.x > 68 else c.name
			canvas.draw_string(ThemeDB.fallback_font,r.position+Vector2(0,r.size.y/2+5),caption,HORIZONTAL_ALIGNMENT_CENTER,r.size.x,13)
	if boxes.has(selected):
		canvas.draw_rect(boxes[selected], Color("ffd580"), false, 3)
