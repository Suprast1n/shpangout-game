extends VBoxContainer
## Одна пара кнопок независимо от числа листов. Номер в списке остаётся
## привязан к выбранной полосе, даже если на ней временно нет расхода.
var jobs := preload("res://scripts/panel_jobs.gd").new()
var picker := OptionButton.new()
var info := Label.new()
var danger := Button.new()
var worst := -1
var ship

func _ready() -> void:
	hide()
	var line := HBoxContainer.new()
	add_child(line)
	picker.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	picker.fit_to_longest_item = false
	picker.clip_text = true
	picker.tooltip_text = "Участок стальной переборки. Координаты отсчитываются в метрах от начала судовой системы."
	line.add_child(picker)
	danger.text = "К повреждению"
	line.add_child(danger)
	add_child(info)
	info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var actions := HBoxContainer.new()
	add_child(actions)
	for button in [jobs.shore, jobs.patch]:
		button.custom_minimum_size.x = 208
		actions.add_child(button)
	picker.item_selected.connect(func(_i): show_panel())
	danger.pressed.connect(func():
		if worst >= 0:
			picker.select(worst)
			show_panel())
	jobs.changed.connect(show_panel)

func sync(source) -> void:
	ship = source
	var panels: Array = JSON.parse_string(ship.panel_directory())
	visible = not panels.is_empty()
	if panels.is_empty():
		picker.clear()
		return
	var reset := picker.item_count != panels.size()
	if reset:
		picker.clear()
	worst = -1
	var priority := 0
	for i in panels.size():
		var p: Dictionary = panels[i]
		var rank := 0
		if p.risk:
			rank = 1
		if p.torn:
			rank = 2 if p.patched else 3
		if rank > priority:
			worst = i
			priority = rank
		var mark := " · подкреплён" if p.shore else ""
		if p.torn:
			mark += " · пластырь" if p.patched else " · разрыв"
		elif p.risk:
			mark += " · надрез"
		var title := "%s   X %.2f   Y %.2f   Z %.2f%s" % [p.name, p.xy[0], p.xy[1], p.z, mark]
		if reset:
			picker.add_item(title)
		elif picker.get_item_text(i) != title:
			picker.set_item_text(i, title)
	if reset:
		picker.select(maxi(0, worst))
	danger.visible = worst >= 0
	show_panel()

func show_panel() -> void:
	if picker.selected < 0:
		return
	jobs.refresh(ship, picker.selected)
	var v := jobs.state
	if v.is_empty():
		return
	var sheet: PackedFloat64Array = ship.panel_sample(picker.selected)
	var text := "Изгиб %.1f МПа" % (sheet[2] * 1e-6)
	if v[0] > 0.:
		text += "   ·   упор %.2f / %.0f кН" % [v[1] / 1000., v[8] / 1000.]
	var pins: PackedFloat64Array = ship.panel_rivets(picker.selected)
	if not pins.is_empty():
		text += "\nЗаклёпки · сорвано %d из %d" % [pins[2], pins[0]*pins[1]]
		if pins[6] > 0.:
			text += "\nЩель %.1f см² · %.2f л/с" % [pins[6]*10000., absf(pins[7])*1000.]
	elif v[3] > 0.:
		text += "   ·   %.2f мл/с" % (absf(v[7]) * 1e6)
	var delta: float = ship.panel_transfers_n()[picker.selected]
	if absf(delta) >= 1.:
		var load_pa: float = sheet[0] + ship.panel_strikes_pa()[picker.selected]
		var label := "От соседей" if delta * load_pa >= 0. else "Передано соседям"
		text += "\n%s %.2f кН" % [label, absf(delta) * .001]
	if not jobs.notice.is_empty():
		text += "\n" + jobs.notice
	info.text = text.replace(".", ",")
