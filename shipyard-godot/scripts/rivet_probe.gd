extends VBoxContainer
## Испытание действует на текущий рейс. Положение и нормаль берутся у
## того же стержня, который игрок установил на верфи.
const Members := preload("res://scripts/bench/loft_members.gd")
var target := OptionButton.new()
var number := SpinBox.new()
var strength := OptionButton.new()
var strike := Button.new()
var load_label := Label.new()
var detail := Label.new()
var result := Label.new()
var ship
var model
var last_time := -1.
var selected_key := -1

func setup(body, fasteners) -> void:
	ship = body
	model = fasteners
	target.fit_to_longest_item = false
	target.tooltip_text = "Участок обшивки между шпангоутами. Высота указана над основной линией."
	for key in model.by_key:
		var head: Array = model.by_key[key].pins[0]
		var side := "ПБ" if int(key) % 11 < 5 else "ЛБ"
		target.add_item("Шп. %d–%d · %s · Z %.2f м" % [key/11, key/11+1, side, head[0][2]], key)
	add_child(target)
	add_child(load_label)
	add_child(detail)
	detail.add_theme_color_override("font_color", Color("9bdfe5"))
	detail.add_theme_font_size_override("font_size", 14)
	var line := HBoxContainer.new()
	add_child(line)
	number.min_value = 1
	number.prefix = "№"
	number.rounded = true
	number.tooltip_text = "Номер заклёпки. В каждом ряду нумерация идёт с кормы в нос."
	number.value_changed.connect(func(_n): result.hide())
	line.add_child(number)
	line.add_child(strength)
	strength.add_item("100 кДж")
	strength.add_item("0,5 кДж")
	strength.tooltip_text = "При слабом ударе стержень может срезать без пробития листа."
	strength.item_selected.connect(func(_i): result.hide())
	line.add_child(strike)
	strike.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	strike.text = "Удар"
	strike.tooltip_text = "Повреждает судно в текущем рейсе. Для сравнения сохраните рейс заранее."
	add_child(result)
	result.add_theme_color_override("font_color", Color("ffc47d"))
	result.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	result.hide()
	target.item_selected.connect(func(_i): refresh(ship.rivet_report()))
	strike.pressed.connect(_hit)
	refresh(ship.rivet_report())

func refresh(report: PackedFloat64Array) -> void:
	var key := target.get_selected_id()
	if selected_key != key:
		selected_key = key
		result.hide()
		number.max_value = model.by_key[key].pins.size()
		number.value = minf(2, number.max_value)
	strike.disabled = ship.is_broken() or ship.simulation_time() == last_time
	var stat: PackedFloat64Array = ship.rivet_detail(key)
	detail.visible = not stat.is_empty()
	if detail.visible:
		detail.text = "Целы %d из %d · пик %.1f / %.1f кН" % [stat[0], number.max_value, stat[1]*.001, stat[2]*.001]
		if stat[6] > 0.:
			detail.text += "\nШов %.2f м · %.2f см² · %+.2f л/с" % [stat[3], stat[4]*10000., stat[5]*1000.]
	for i in range(0, report.size(), 4):
		if int(report[i]) == key:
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
	var pin: Array = model.by_key[target.get_selected_id()].pins[int(number.value)-1]
	var kg := 10. if strength.selected == 1 else 2000.
	result.show()
	if not ship.queue_impact(kg, 10., Members.world(pin[0]), Members.world(pin[1]), "rock"):
		result.text = ship.last_error()
		return
	last_time = ship.simulation_time()
	strike.disabled = true
	result.text = "Прямого пробития нет"
	var data: Dictionary = JSON.parse_string(ship.last_impact_report())
	for hole in data.get("breaches", []):
		if hole.primary:
			result.text = "Основная пробоина %.1f см²" % (hole.area_m2 * 10000.)
			break
