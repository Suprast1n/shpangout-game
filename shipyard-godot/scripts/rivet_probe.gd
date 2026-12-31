extends VBoxContainer
## Испытание действует на текущий рейс. Положение и нормаль берутся у
## того же стержня, который игрок установил на верфи.
const Members := preload("res://scripts/bench/loft_members.gd")
var target := OptionButton.new()
var strike := Button.new()
var load_label := Label.new()
var result := Label.new()
var ship
var model
var last_time := -1.

func setup(body, fasteners) -> void:
	ship = body
	model = fasteners
	target.fit_to_longest_item = false
	target.tooltip_text = "Участок обшивки между шпангоутами. Высота указана над основной линией."
	for key in model.by_key:
		var head := _point(key)
		var side := "ПБ" if int(key) % 11 < 5 else "ЛБ"
		target.add_item("Шп. %d–%d · %s · Z %.2f м" % [key/11, key/11+1, side, head[0][2]], key)
	add_child(target)
	add_child(load_label)
	add_child(strike)
	strike.text = "Удар по крепежу · 100 кДж"
	strike.tooltip_text = "Повреждает судно в текущем рейсе. Повторный удар придётся в ту же точку."
	add_child(result)
	result.add_theme_color_override("font_color", Color("ffc47d"))
	result.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	result.hide()
	target.item_selected.connect(func(_i):
		result.hide()
		refresh(ship.rivet_report()))
	strike.pressed.connect(_hit)
	refresh(ship.rivet_report())

func _point(key: int) -> Array:
	var pins: Array = model.by_key[key].pins
	return pins[mini(1, pins.size()-1)]

func refresh(report: PackedFloat64Array) -> void:
	strike.disabled = ship.is_broken() or ship.simulation_time() == last_time
	for i in range(0, report.size(), 4):
		if int(report[i]) == target.get_selected_id():
			if report[i+3] >= 0.:
				load_label.text = "Срыв в %.2f с · защита потеряна" % report[i+3]
			else:
				load_label.text = "Усилие %.1f / %.1f кН" % [report[i+1]*.001, report[i+2]*.001]
			return
	load_label.text = "Соединение недоступно"
	strike.disabled = true

func _hit() -> void:
	if strike.disabled:
		return
	var pin := _point(target.get_selected_id())
	result.show()
	if not ship.queue_impact(2000., 10., Members.world(pin[0]), Members.world(pin[1]), "rock"):
		result.text = ship.last_error()
		return
	last_time = ship.simulation_time()
	strike.disabled = true
	result.text = "Удар без пробития"
	var data: Dictionary = JSON.parse_string(ship.last_impact_report())
	for hole in data.get("breaches", []):
		if hole.primary:
			result.text = "Основная пробоина %.1f см²" % (hole.area_m2 * 10000.)
			break
