extends Node
## Свободный рейс. Два одинаковых ряда на одном борту, над и под водой.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	if not value:
		ok = false
		push_error(label)

func exercise() -> void:
	var tree := get_tree()
	tree.current_scene = null
	var old = ClassDB.instantiate("ShipSim")
	var legacy := FileAccess.get_file_as_string("res://tests/fixtures/rivets-11a205b.json")
	check(old.load_trial(legacy) and old.state_hash() == "834378969fbec8bb", "Рейс с ударом из 11a205b")
	check(JSON.parse_string(old.replay_verify()).ok, "Повтор из 11a205b")
	old.free()
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor = tree.current_scene
	check(editor.load_preset("Клёпка · проба шва"), "Стартовый проект на верфи")
	var blueprint: String = editor.current_json()
	two_rows(blueprint)
	TrialSession.reset()
	if TrialSession.launch(blueprint, false, -1, true, false, false, false, true) != OK:
		push_error("Не удалось спустить образец")
		tree.quit(1)
		return
	await tree.scene_changed
	var game = tree.current_scene
	game.slipway.start.pressed.emit()
	game.slipway._process(game.slipway.duration)
	game.slipway.effects.stop(true)
	game.process_mode = Node.PROCESS_MODE_DISABLED
	var ship = game.ship
	ship.advance_ticks(8)
	var probe = game.rivet_probe
	probe.strength.select(1)
	var damage := ""
	var end := ""
	for key in [40, 42]:
		probe.target.select(probe.target.get_item_index(key))
		game._update_strength()
		var last_area := 0.
		var last_flow := 0.
		for nr in range(2, 6):
			probe.number.value = nr
			check(not probe.strike.disabled, "Кнопка удара")
			probe.strike.pressed.emit()
			ship.advance_ticks(120)
			game._steel_state()
			game.inside.refresh(true)
			game._update_strength()
			var stats: PackedFloat64Array = ship.rivet_detail(key)
			print("Кромка ", key, " №", nr, "  ", probe.detail.text.replace("\n", "  "), "  л ", ship.flood_volume_m3()*1000.)
			check(stats[0] == 7-nr and game.fasteners.missing.has(Vector2i(key, nr-1)), "Срез одной заклёпки")
			check(stats[4] > last_area and absf(stats[3] - .24*(nr-1)) < .001, "Растёт длина щели и площадь")
			check(ship.side_breach_marks().is_empty(), "Слабый удар не пробил лист")
			if key == 40:
				check(stats[5] == 0. and ship.flood_volume_m3() == 0., "Выше ватерлинии сухо")
			else:
				check(stats[5] > last_flow and ship.flood_volume_m3() > 0., "Приток в трюм")
				check(ship.flood_impacts_at(PackedVector4Array())[0].w > 0., "Струя из скулы")
			last_area = stats[4]
			last_flow = stats[5]
		var slots: PackedVector4Array = ship.rivet_slits()
		check(slots.size() == (8 if key == 40 else 16), "Видимая щель совпадает с повреждением")
		check(game.skin_steel.get_shader_parameter("opened_edge_count") == slots.size()/2, "Маска обшивки")
		var retained: float = ship.flood_volume_m3()
		if key == 42:
			end = ship.state_hash()
			damage = ship.trial_save()
		for i in range(slots.size()-7, slots.size(), 2):
			check(ship.order_patch(int(slots[i].w), 0., 0.), "Пластырь на отрезок шва")
		ship.advance_ticks(120)
		game.inside.refresh(true)
		var repaired: PackedFloat64Array = ship.rivet_detail(key)
		check(repaired[0] == 2 and repaired[4] == 0. and repaired[5] == 0., "Пластырь прекращает течь, крепёж остаётся повреждённым")
		check(ship.flood_volume_m3() == retained and ship.flood_impacts_at(PackedVector4Array())[0].w == 0., "После ремонта струи нет, вода осталась")
		print("После ремонта ", key, "  л ", retained * 1000.)
	check(JSON.parse_string(ship.replay_verify()).ok, "Повтор со всеми ударами и ремонтом")
	check(ship.load_trial(damage) and ship.state_hash() == end and ship.rivet_detail(42)[5] > 0., "Загрузка с течью")
	check(JSON.parse_string(ship.replay_verify()).ok, "Повтор загруженного рейса")
	# Отдельный проход со штатной задержкой ремонта в консоли F4.
	game._update_dcc({})
	var repairs := 0
	for row in game._open_rows:
		if row.kind == "breach" and row.button and row.button.visible:
			row.button.pressed.emit()
			repairs += 1
	check(repairs == 4, "В консоли четыре незаделанных участка")
	ship.advance_ticks(59*120)
	check(ship.rivet_detail(42)[5] > 0., "До завершения работ течь продолжается")
	ship.advance_ticks(2*120)
	var water: float = ship.flood_volume_m3()
	check(ship.rivet_detail(42)[5] == 0. and water > .008, "Полная заделка в F4")
	ship.advance_ticks(120)
	check(ship.flood_volume_m3() == water, "В заделанном трюме объём стабилен")
	print("F4  л ", water * 1000.)
	game.queue_free()
	await tree.process_frame
	await tree.process_frame
	print("RIVET SEAM PASS ", ok)
	tree.quit(0 if ok else 1)

# У одного шага шва должны отказать оба ряда. Поздний пробой посередине
# разрезает щель на два коротких участка, без двойного расхода через центр.
func two_rows(blueprint: String) -> void:
	var sim = ClassDB.instantiate("ShipSim")
	var pair := {"diameter_mm":20, "pitch_mm":240, "rows":2, "strap_mm":10, "v":1.}
	var design: String = sim.edit_blueprint(blueprint, JSON.stringify({
		"kind":"rivets", "frame":3, "panels":[{"key":42, "joint":pair}]}))
	if not (sim.load_design(design) and sim.attach_build() and sim.attach_structure("[]")):
		check(false, sim.last_error())
		sim.free()
		return
	var groups: Array = JSON.parse_string(sim.rivet_layout(design))
	var pins: Array = groups.filter(func(j): return j.key == 42)[0].pins
	var members = preload("res://scripts/bench/loft_members.gd")
	for i in 3:
		var pin: Array = pins[1 if i == 0 else 7]
		check(sim.queue_impact(2000. if i == 2 else 10., 10., members.world(pin[0]), members.world(pin[1]), "rock"), "Удар по колонке")
		sim.advance_ticks(8)
		var data: PackedFloat64Array = sim.rivet_detail(42)
		print("Два ряда ", i, "  ", data)
		if i == 0:
			check(data[0] == 11 and data[3] == 0. and sim.flood_volume_m3() == 0., "Соседний ряд удерживает кромку")
		elif i == 1:
			check(data[0] == 10 and data[3] > .239 and data[5] > 0., "Колонка срезана, кромка пропускает воду")
		else:
			check(sim.side_breach_marks().size() == 2 and sim.rivet_slits().size() == 4, "Круглая пробоина и два конца щели")
			check(data[3] > 0. and data[3] < .239, "Проекция пробоины исключена из длины")
	check(JSON.parse_string(sim.replay_verify()).ok, "Повтор двухрядного соединения")
	sim.free()
