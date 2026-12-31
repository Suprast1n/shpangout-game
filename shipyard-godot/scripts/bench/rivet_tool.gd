extends RefCounted
## Одна правка чертежа на весь жест. Положение хранится в координатах листа.
var toggle := Button.new()
var tools := VBoxContainer.new()
var mode := OptionButton.new()
var diameter := OptionButton.new()
var pitch := OptionButton.new()
var rows := OptionButton.new()
var gauge := OptionButton.new()
var both := CheckBox.new()
var summary := Label.new()
var start := Vector2.ZERO
var handle

func setup(owner_handles, options: HBoxContainer, extra: HBoxContainer) -> void:
	handle = owner_handles
	toggle.text = "Клёпка"
	toggle.toggle_mode = true
	options.add_child(toggle)
	options.move_child(toggle, 0)
	handle.add_child(tools)
	tools.position = Vector2(10, 52)
	var line := HBoxContainer.new()
	tools.add_child(line)
	line.add_child(mode)
	for name in ["Одна", "Ряды", "Пояс", "Снять"]:
		mode.add_item(name)
	mode.select(2)
	mode.tooltip_text = "Пояс ставит стальную накладку. Ряды крепят сам лист. Снять убирает весь крепёж с выбранного участка."
	choose(line, diameter, [16, 20, 24, 28], 20, "Ø %d мм")
	choose(line, pitch, [90, 120, 150, 180, 240], 120, "Шаг %d")
	choose(line, rows, [1, 2, 3, 4, 5], 3, "Рядов %d")
	choose(line, gauge, [6, 10, 14], 10, "Лист %d мм")
	pitch.tooltip_text = "Расстояние между центрами заклёпок в одном ряду, мм"
	gauge.tooltip_text = "Толщина добавочного стального листа"
	both.text = "Оба борта"
	line.add_child(both)
	tools.add_child(summary)
	summary.add_theme_color_override("font_color", Color("ffd599"))
	summary.add_theme_color_override("font_shadow_color", Color.BLACK)
	summary.add_theme_font_size_override("font_size", 15)
	mode.item_selected.connect(func(_i): refresh())
	toggle.toggled.connect(func(on):
		handle.cancel()
		handle.contour.button_pressed = false
		extra.visible = not on and handle.plating.button_pressed
		handle.gauge.visible = not on and handle.alloy.selected != 2
		handle.alloy.visible = not on
		tools.visible = on
		handle.sheet_hint.text = "Выберите целый стальной лист" if on else "ЛКМ по листу"
		handle.editor.bench._update()
		refresh())
	tools.hide()

func choose(line: Control, button: OptionButton, values: Array, selected: int, pattern: String) -> void:
	line.add_child(button)
	for v in values:
		button.add_item(pattern % v, v)
	button.select(button.get_item_index(selected))

func refresh() -> void:
	var running := mode.selected in [1, 2]
	for field in [pitch, rows]:
		field.visible = running
	gauge.visible = mode.selected == 2
	diameter.visible = mode.selected != 3
	var rendered = handle.stage.fasteners
	var action: String = ["ЛКМ по точке", "Тяните ЛКМ вдоль борта", "Тяните ЛКМ вдоль борта", "ЛКМ по участкам для снятия"][mode.selected]
	summary.text = "%s   ·   Всего %d шт.   ·   +%.1f кг" % [action, rendered.count, rendered.mass]

func hover(cell: Vector2i) -> void:
	var label: Label = handle.sheet_hint
	label.tooltip_text = ""
	label.text = "Целая стальная панель"
	if cell.x < 0:
		return
	var key := 11 * cell.x + cell.y
	var item: Dictionary = handle.stage.fasteners.by_key.get(key, {})
	label.text = "Шп. %d–%d" % [cell.x, cell.x+1]
	if not item.is_empty():
		label.text += "  ·  %d шт.  ·  %.1f кН" % [item.pins.size(), item.limit_n * .001]
		label.tooltip_text = "Масса %.2f кг. Предельное усилие соединения %.2f кН." % [item.mass, item.limit_n * .001]

func install(cells: Dictionary, frame: int) -> void:
	var batch := []
	var originals: Dictionary = handle.editor.hull.get("rivets", {})
	for cell in cells:
		for mirror in ([false, true] if both.button_pressed else [false]):
			var j: int = 10 - cell.y if mirror else cell.y
			var key: int = cell.x * 11 + j
			var v := 1. - start.y if mirror else start.y
			if mode.selected == 3:
				batch.append({"key": key, "joint": null})
				continue
			var prior: Dictionary = originals.get(str(key), {})
			var joint := {"diameter_mm": diameter.get_selected_id(), "pitch_mm": pitch.get_selected_id(),
				"rows": rows.get_selected_id(), "strap_mm": gauge.get_selected_id() if mode.selected == 2 else 0,
				"v": v, "spots": prior.get("spots", []).duplicate(true)}
			if mode.selected == 0:
				joint.rows = 0
				if not prior.is_empty():
					joint = prior.duplicate(true)
					# JSON.parse_string читает целые числа как float.
					for field in ["diameter_mm", "pitch_mm", "rows", "strap_mm"]:
						joint[field] = int(joint[field])
					if not joint.has("spots"):
						joint.spots = []
				joint.spots.append([start.x, v])
			batch.append({"key": key, "joint": joint})
	handle.editor._edit_plan({"kind": "rivets", "frame": frame, "panels": batch})
	refresh()

func preview(cell: Vector2i) -> void:
	if cell.x < 0 or mode.selected == 3:
		return
	var drawing: Dictionary = handle.editor.hull
	var stride := 1 << int(drawing.get("lofted_refinements", 0))
	var uv: Vector2 = handle.pin_uv if handle.paint_start.x < 0 else start
	var camera: Camera3D = handle.stage.camera
	var pos: Vector3 = handle.stage.fittings._point(drawing.frames, cell.x, cell.y, stride, uv)
	if camera.is_position_behind(pos):
		return
	if mode.selected == 0:
		handle.draw_circle(camera.unproject_position(pos), 5., Color("ffcd82"))
		return
	# Контуры рядов на обеих гранях каждого треугольника, в том числе
	# после уточнения шпангоута. Подсветка отступает от края как в Rust.
	var narrow := INF
	for k in stride:
		var q: PackedVector3Array = handle._sheet_quad(cell.x, cell.y * stride + k)
		narrow = minf(narrow, minf(q[1].distance_to(q[0]), q[2].distance_to(q[3])) * stride)
	var count := rows.get_selected_id()
	var d := diameter.get_selected_id() * .001
	var width := (1. + 3. * count) * d
	if narrow < width - .000001:
		return
	var half := minf(.5, .5 * width / narrow)
	var center := clampf(uv.y, half, 1. - half)
	for r in count:
		var y := center + (r - .5 * (count - 1)) * 3. * d / narrow
		var edge := PackedVector2Array()
		for u in [0., fposmod(y * stride, 1.), 1.]:
			pos = handle.stage.fittings._point(drawing.frames, cell.x, cell.y, stride, Vector2(u, y))
			if camera.is_position_behind(pos):
				return
			edge.append(camera.unproject_position(pos))
		handle.draw_polyline(edge, Color("ffcd82"), 1.5, true)
