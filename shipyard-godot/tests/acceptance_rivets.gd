extends Node
## Идём от пустого стапеля до удара по клёпаной накладке в свободном рейсе.
var good := true
var stage
var editor
var tree: SceneTree

func _ready() -> void:
	run.call_deferred()

func check(ok: bool, label: String) -> void:
	print("RIVETS ", label, " ", ok)
	if not ok:
		good = false
		push_error(label)

func at(bay: int, v := .5, u := .5) -> Vector2:
	var p: Vector3 = stage.fittings._point(editor.hull.frames, bay, 7, 1, Vector2(u, v))
	return stage.camera.unproject_position(p)

func stroke(a: Vector2, b: Vector2) -> void:
	var mouse := InputEventMouseButton.new()
	mouse.button_index = MOUSE_BUTTON_LEFT
	mouse.pressed = true
	mouse.position = a
	stage._gui_input(mouse)
	var move := InputEventMouseMotion.new()
	move.button_mask = MOUSE_BUTTON_MASK_LEFT
	move.position = b
	stage._gui_input(move)
	mouse.position = b
	mouse.pressed = false
	stage._gui_input(mouse)

func primary_area(report: String) -> float:
	for hole in JSON.parse_string(report).get("breaches", []):
		if hole.primary:
			return hole.area_m2
	return 0.

func shot(blueprint: String, pos: Vector3, normal: Vector3) -> float:
	var sim = ClassDB.instantiate("ShipSim")
	if not (sim.load_design(blueprint) and sim.attach_build() and sim.attach_structure("[]")):
		push_error(sim.last_error())
		sim.free()
		return 0.
	if not sim.queue_impact(2000., 10., pos, normal, "rock"):
		sim.free()
		return 0.
	var area := primary_area(sim.last_impact_report())
	sim.free()
	return area

func bending() -> void:
	# Искусственная сила в середине балки. Форма, лист, диаметр и накладка
	# одинаковы. Во втором проходе меняется только шаг стержней.
	var original: String = editor.current_json()
	editor._edit_plan({"kind":"sheet", "frame":3, "row":10, "material":1, "mm":3.})
	for pitch in [240, 90]:
		var joint := {"diameter_mm":20, "pitch_mm":pitch, "rows":1, "strap_mm":14, "v":.5}
		editor._edit_plan({"kind":"rivets", "frame":3, "panels":[{"key":43,"joint":joint}]})
		var sim = ClassDB.instantiate("ShipSim")
		var cargo := JSON.stringify([{"x":0., "force_n":12e6}])
		if not (sim.load_design(editor.current_json()) and sim.attach_build() and sim.attach_structure(cargo)):
			check(false, sim.last_error())
			sim.free()
			return
		sim.advance_ticks(1)
		var data: PackedFloat64Array = sim.rivet_report()
		var stress: Array = JSON.parse_string(sim.structural_report()).sigma_keel_mpa
		var initial := int(sim.rivet_detail(43)[0])
		var whole := initial
		var phases := []
		for tick in range(2,121):
			sim.advance_ticks(1)
			var left := int(sim.rivet_detail(43)[0])
			if left < whole:
				phases.append([tick,left])
			whole = left
		print("Остаток [тик, шт] ",phases)
		var leaks: Array = JSON.parse_string(sim.flooding_report()).openings.filter(func(o): return o.name.begins_with("Срез"))
		print("BEND ",pitch," ",data," keel MPa ",stress[4]," holes ",leaks.size()," m3 ",sim.flood_volume_m3())
		var lost: bool = pitch == 240
		check(data.size() == 4 and data[3] < 0. and (sim.rivet_report()[3] >= 0.) == lost and (data[1] > data[2]) == lost, "Предел при шаге %d мм" % pitch)
		check((phases.size() >= 2 if lost else phases.is_empty()), "Последовательность среза %d мм" % pitch)
		check(leaks.size() == initial-whole and (sim.flood_volume_m3() > 0.) == lost,"Отверстие и вода при шаге %d мм" % pitch)
		check(JSON.parse_string(sim.replay_verify()).ok, "Повтор изгиба %d мм" % pitch)
		sim.free()
		editor.undo()
	check(editor.undo() and editor.current_json() == original, "Снята испытательная нагрузка и возвращён исходный лист")

func run() -> void:
	tree = get_tree()
	tree.root.content_scale_size = Vector2i(1440, 900)
	tree.root.size = Vector2i(1440, 900)
	tree.current_scene = null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	editor = tree.current_scene
	check(editor.load_preset("Пустой стапель"), "Пустой стапель")
	var bench = editor.bench
	bench.frames.fold.folded = false
	bench.frames.refresh()
	bench.frames.shape.pressed.emit()
	editor.plate_button.pressed.emit()
	editor._set_mode(4)
	await tree.process_frame
	await tree.process_frame
	stage = bench.stage
	var handles = stage.handles
	var tool = handles.rivet
	handles.plating.button_pressed = true
	tool.toggle.button_pressed = true
	stage.yaw = 0.
	stage.pitch = 0.
	stage.fit(editor.hull.frames[-1].station - editor.hull.frames[0].station, editor._depth())
	print("SIZE ", stage.size, " ", editor.hull.frames.size(), " ", at(4), " ", handles._pick_sheet(at(4)))
	bending()
	var prior: String = editor.current_json()
	var begin: int = (editor.hull.frames.size()-1)/2 - 1
	var last := begin + 2
	tool.both.button_pressed = true
	stroke(at(begin), at(last))
	var model = stage.fasteners
	print("LAYOUT ", model.by_key.keys(), " ", editor._status.text, " ", model.mass, " ", model.count)
	check(model.by_key.size() == 6 and model.count > 6 and model.mass > 0., "Протяжка на обоих бортах")
	if not good:
		tree.quit(1)
		return
	var current: String = editor.current_json()
	var count: int = model.count
	check(editor.undo() and editor.current_json() == prior and model.count == 0, "Одна отмена снимает оба пояса")
	check(editor.redo() and editor.current_json() == current and model.count == count, "Повтор возвращает всю клёпку")
	tool.both.button_pressed = false
	tool.mode.select(0)
	stroke(at(begin-1), at(begin-1))
	check(model.count == count + 1, "Отдельная заклёпка")
	var single: String = editor.current_json()
	stroke(at(begin-1,.78), at(begin-1,.78))
	check(model.count == count + 2 and editor.undo() and editor.current_json() == single, "Вторая точка на том же листе")
	stroke(at(begin-1), at(begin-1))
	check(editor.current_json() == single and model.count == count + 1, "Нет наложения двух головок")
	tool.mode.select(1)
	tool.rows.select(0)
	stroke(at(begin-1, .2), at(begin-1, .2))
	var additional := (begin-1)*11+7
	check(model.by_key.has(additional) and model.by_key[additional].thickness == 0. and model.count > count + 1, "Ряд на листе без накладки")
	tool.mode.select(3)
	stroke(at(begin-1), at(begin-1))
	check(model.count == count, "Снять весь крепёж с участка")
	editor._edit_plan({"kind":"sheet", "frame":begin, "row":7, "material":1, "mm":0.})
	check(model.by_key.size() == 5 and editor.undo() and model.by_key.size() == 6, "Снятый лист не оставляет висящего крепежа")
	var path := "user://rivets_acceptance.json"
	check(editor.save_to(path) and editor.load_from(path), "Сохранение и открытие")
	DirAccess.remove_absolute(path)
	check(editor.current_json() == current and model.count == count, "Точные координаты и настройки")
	var hit: Array = model.by_key[begin*11+7].pins[1]
	var pos := Vector3(hit[0][0], hit[0][2], -hit[0][1])
	var normal := Vector3(hit[1][0], hit[1][2], -hit[1][1])
	var prev = editor.ship
	var bare := JSON.parse_string(prior) as Dictionary
	check(bare.get("rivets", {}).is_empty() and prev.rivet_layout(prior) == "[]", "Старый проект без крепежа")
	var unprotected := shot(prior, pos, normal)
	tool.mode.select(1)
	tool.both.button_pressed = true
	tool.rows.select(2)
	stroke(at(begin), at(last))
	var rows_area := shot(editor.current_json(), pos, normal)
	check(editor.undo() and editor.current_json() == current, "Ряд вместо пояса и возврат")
	TrialSession.reset()
	if TrialSession.launch(current, false, -1, true, false, false, false, true) != OK:
		push_error("Не удалось спустить судно")
		tree.quit(1)
		return
	await tree.scene_changed
	var game = tree.current_scene
	game.slipway.start.pressed.emit()
	game.slipway._process(game.slipway.duration)
	game.slipway.effects.stop(true)
	game.process_mode = Node.PROCESS_MODE_DISABLED
	var ship = game.ship
	check(game.free_sail != null and game.fasteners.count == count and ship.rivet_report().size() == 24, "Клёпка при спуске в рейсе")
	var snapshot: String = ship.trial_save()
	var probe = game.rivet_probe
	probe.target.select(probe.target.get_item_index(begin*11+7))
	game._update_strength()
	check(not probe.strike.disabled, "Испытание доступно после спуска")
	probe.strike.pressed.emit()
	check(probe.result.text.begins_with("Основная пробоина"), "Удар в крепёж через F7")
	var reinforced := primary_area(ship.last_impact_report())
	print("HIT 100 kJ cm² ", unprotected * 10000., " ", rows_area * 10000., " ", reinforced * 10000.)
	check(unprotected > rows_area and rows_area > reinforced and reinforced > 0., "Эффект рядов и стали при одинаковом ударе")
	ship.advance_ticks(8)
	game._steel_state()
	game.inside.refresh(true)
	var marks: PackedVector4Array = ship.side_breach_marks()
	check(marks.size() == 2 and Vector3(marks[0].x, marks[0].y, marks[0].z).distance_to(pos) < .001 and game.skin_steel.get_shader_parameter("breach_count") == 1, "Пробоина на обшивке в точке удара")
	print("AFTER ", ship.rivet_report(), " ", game.fasteners.failed)
	check(game.fasteners.failed.is_empty() and game.fasteners.missing.size() == 2 and game.fasteners.missing.has(Vector2i(begin*11+7,1)), "Местный срыв без потери противоположного пояса")
	var end: String = ship.state_hash()
	var damaged: String = ship.trial_save()
	check(JSON.parse_string(ship.replay_verify()).ok, "Покадровый повтор")
	check(ship.load_trial(snapshot) and ship.queue_impact(2000., 10., pos, normal, "rock"), "Повтор попадания")
	ship.advance_ticks(8)
	check(ship.state_hash() == end, "Тот же исход")
	check(ship.load_trial(damaged) and ship.state_hash() == end, "Срыв переживает загрузку")
	game._update_strength()
	check(probe.detail.text.begins_with("Целы 34 из 36"), "Состояние соединения в приборах")
	probe.strike.pressed.emit()
	var repeated := primary_area(ship.last_impact_report())
	print("HIT AGAIN cm² ", repeated * 10000.)
	check(is_equal_approx(repeated, unprotected), "Повторный удар по сорванному участку")
	ship.advance_ticks(8)
	check(ship.side_breach_marks().size() == 2, "Повторный удар расширяет ту же пробоину")
	check(JSON.parse_string(ship.replay_verify()).ok, "Два попадания воспроизводятся")
	game.queue_free()
	await tree.process_frame
	await tree.process_frame
	print("RIVETS PASS ", good)
	tree.quit(0 if good else 1)
