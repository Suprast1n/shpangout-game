extends Node
## Идём от кнопки опыта до приёмного трюма и консоли. Считаем
## отдельно расходы четырёх швов и прирост воды по помещениям.
var good := true

func check(result: bool, label: String) -> void:
	print("SEAM ", label, " ", result)
	if not result:
		good = false
		push_error(label)

func _ready() -> void:
	run.call_deferred()

func run() -> void:
	var tree := get_tree()
	tree.current_scene = null
	tree.change_scene_to_file("res://scenes/repair_lab.tscn")
	await tree.scene_changed
	var entry = tree.current_scene
	for item in entry.desk.get_children():
		if item is Button and item.text == "Цепная авария":
			item.pressed.emit()
			break
	if tree.current_scene == entry:
		push_error("Нет перехода к повреждению шва")
		tree.quit(1)
		return
	await tree.scene_changed
	var lab = tree.current_scene
	lab.set_process(false)
	check(lab.error.is_empty() and lab.variant, "Две баржи")
	if not good:
		tree.quit(1)
		return
	var live = lab.trials[1]
	var base = lab.trials[0]
	var ship = live.ship
	var initial: String = ship.state_hash()
	var before := ""
	var source: int = live.panels[1][0]
	for thin in [true, false]:
		if not thin:
			lab.gate.pressed.emit()
		var snapshots := {}
		var volumes := PackedFloat64Array([0., 0., 0., 0.])
		var residual := 0.
		var imbalance := 0.
		var sealed := true
		while lab.error.is_empty():
			var tick: int = lab.ticks
			var sum := 0.
			for i in 4:
				sum += live.transfer[i]
				volumes[i] += live.rates[i] / lab.RATE
			imbalance = maxf(imbalance, absf(sum))
			residual = maxf(residual, absf(ship.flood_volume_m3() - 23.85))
			sealed = sealed and live.rates[1] == 0. and ship.panel_work_sample(source)[2] == 1.
			if tick == 330:
				var dv: PackedFloat64Array = live.transfer
				print("FORCES ", dv)
				check(dv[1] < -1100. and absf(dv[0] - dv[2]) < 1e-8 and dv[3] == 0., "Нагрузка обоим соседям")
				check(base.transfer.count(0.) == 4 and live.force > base.force, "Целая кромка в контроле")
				if thin:
					before = ship.trial_save()
			if tick in [330, 1080]:
				snapshots[tick] = ship.trial_save()
			if tick == 1080 and thin:
				var hash_before: String = ship.state_hash()
				lab.view.pressed.emit()
				check(lab.hold.water.mesh != null and lab.hold.skin.sheets.size() > 0, "Деформированная переборка и вода")
				var old: Vector3 = lab.hold.camera.position
				lab.hold.change_angle.emit()
				check(old != lab.hold.camera.position, "Второй ракурс")
				lab.view.pressed.emit()
				check(ship.state_hash() == hash_before, "Осмотр без изменения расчёта")
			if tick == lab.stop_ticks:
				break
			lab.advance(1)
		check(lab.error.is_empty() and lab.ticks == 2520, "Шесть периодов волны")
		print("RESULT ", thin, " F ", base.peak, " ", live.peak, " / ", live.capacity, " failure ", live.failed, " flow ", live.first_flow, " L ", volumes, " measured ", live.litres, " error ", residual, " N ", imbalance)
		check(imbalance < 1e-8 and residual < 1e-9, "Баланс сил и запас воды на каждом шаге")
		check(sealed and volumes[0] == 0. and volumes[1] == 0., "Пластырь держит, слева течи нет")
		check(absf(live.litres - volumes[2] - volumes[3]) < 1e-7, "Два расхода объясняют весь приток")
		check(base.failed < 0. and base.litres == 0., "Целая переборка выдержала")
		if thin:
			check(live.peak > live.capacity and absf(live.failed - 3.175) < .001, "Отказ стойки №6")
			check(live.first_flow > live.failed and volumes[2] > 0. and volumes[3] > 0. and absf(live.litres - 449.928) < .01, "Разошлись оба соседних шва")
		else:
			check(live.capacity > 19000. and live.failed < 0. and live.first_flow < 0. and live.litres == 0., "Стойка 3 мм остановила цепочку")
		var end: String = ship.state_hash()
		for t in [base, live]:
			var replay: Dictionary = JSON.parse_string(t.ship.replay_verify())
			check(replay.ok and replay.ticks_compared == 2520, "Покадровый повтор")
		for tick in snapshots:
			check(ship.load_trial(snapshots[tick]), "Загрузка на такте %d" % tick)
			ship.advance_ticks(2520 - tick)
			check(ship.state_hash() == end, "Совпадение после загрузки")
	lab.gate.pressed.emit()
	check(ship.state_hash() == initial, "Возврат к тонкой стойке")
	var menu = lab.length_menu
	for mm in [300, 420, 360]:
		var option: int = menu.get_item_index(mm)
		menu.select(option)
		menu.item_selected.emit(option)
		check(live.crack_mm == mm and lab.ticks == 1 and lab.variant, "Изменение только длины разрыва")
		if mm == 360:
			check(ship.state_hash() == initial, "Восстановление исходной трещины")
			break
		lab.advance(lab.stop_ticks - 1)
		print("LENGTH ", mm, " N ", live.peak, " failure ", live.failed, " L ", live.litres)
		if mm == 300:
			check(live.failed < 0. and live.litres == 0., "Короткая трещина под тем же пластырем")
		else:
			check(live.failed >= 0. and live.failed < 3.175 and live.litres > 0., "При длинной трещине стойка отказывает раньше")
	var path := OS.get_environment("SEAM_PREVIOUS")
	if not path.is_empty():
		check(ship.load_trial(FileAccess.get_file_as_string(path)), "Сохранение 3553bbc")
		ship.advance_ticks(965)
		check(ship.state_hash() == "a8dd4c523de94514" and live.litres == 0., "Прежний исход до передачи нагрузки")
		check(JSON.parse_string(ship.replay_verify()).ok, "Повтор старой версии")
	await console(tree, before, source)
	print("SEAM PASS ", good)
	tree.quit(0 if good else 1)

func console(tree: SceneTree, snapshot: String, idx: int) -> void:
	TrialSession.reset()
	TrialSession.pending = snapshot
	TrialSession.mode = "editor"
	tree.change_scene_to_file(TrialSession.TRIAL)
	await tree.scene_changed
	var game = tree.current_scene
	game.process_mode = Node.PROCESS_MODE_DISABLED
	game.dcc.show()
	game._update_hud()
	var panel = game.repairs
	panel.picker.select(idx)
	panel.picker.item_selected.emit(idx)
	check(panel.info.text.contains("Передано соседям"), "Разгруженный шов в консоли")
	panel.picker.select(idx + 1)
	panel.picker.item_selected.emit(idx + 1)
	check(panel.info.text.contains("От соседей"), "Дополнительная нагрузка в консоли")
