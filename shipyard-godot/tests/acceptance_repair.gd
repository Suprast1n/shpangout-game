extends Node
## Два спуска с одним надрезом. Повторяем приказ до и после прорыва,
## затем открываем ту же конструкцию в свободном рейсе.
const END := 18480
var good := true

func check(result: bool, label: String) -> void:
	print("REPAIR ", label, " ", result)
	if not result:
		good = false
		push_error(label)

func _ready() -> void:
	run.call_deferred()

func run() -> void:
	var tree := get_tree()
	tree.current_scene = null
	tree.change_scene_to_file("res://scenes/fatigue_lab.tscn")
	await tree.scene_changed
	var first = tree.current_scene
	for item in first.desk.get_children():
		if item is Button and item.text == "Аварийный ремонт":
			item.pressed.emit()
			break
	if tree.current_scene == first:
		push_error("Нет перехода к аварийному ремонту")
		tree.quit(1)
		return
	await tree.scene_changed
	var lab = tree.current_scene
	lab.set_process(false)
	check(lab.error.is_empty() and lab.variant, "Сцена ремонта и автопауза")
	if not good:
		tree.quit(1)
		return
	var live = lab.trials[1]
	var base = lab.trials[0]
	var ship = live.ship
	var jobs = lab.jobs
	var idx: int = live.index
	check(ship.state_hash() == base.ship.state_hash(), "Одинаковые повреждения и нагрузки")
	check(jobs.patch.disabled and not ship.order_panel_work(idx, true, true), "Пластырь только на разрыв")
	check(not ship.order_panel_work(-1, false, true) and not ship.order_panel_work(99999, false, true), "Проверка номера листа")
	lab.advance(4200 - lab.ticks)
	lab.refresh()
	jobs.shore.pressed.emit()
	check(jobs.state[4] == 15. and jobs.shore.disabled and not ship.order_panel_work(idx, false, true), "Приказ без дубликата")
	lab.advance(1800)
	check(ship.panel_work_sample(idx)[0] == 0. and live.stress == base.stress, "За 15 с до исполнения усилие не меняется")
	var peak := 0.
	var peak_control := 0.
	var reaction := 0.
	var drift := 0.
	while lab.ticks < END and lab.error.is_empty() and lab.running:
		lab.advance(1)
		peak = maxf(peak, absf(live.stress))
		peak_control = maxf(peak_control, absf(base.stress))
		reaction = maxf(reaction, ship.panel_work_sample(idx)[1])
		drift = maxf(drift, absf(ship.flood_volume_m3() - 23.85))
	lab.refresh()
	print("PREVENT ", peak_control, " -> ", peak, " MPa, N ", reaction, " depth ", live.depth, " control ml ", base.integrated_ml, " drift ", drift)
	check(lab.ticks == END and base.through > 76. and base.through < 77. and base.litres > 0.06, "Контрольная баржа дала течь")
	check(live.through < 0. and live.litres == 0. and live.depth > 1.69 and live.depth < 1.72, "Распорка сохранила шов без залечивания")
	check(peak < 50. and peak_control > 140. and reaction > 3000. and reaction < 4000. and drift < 1e-9, "Нагрузка перешла на упор")
	var replay: Dictionary = JSON.parse_string(ship.replay_verify())
	check(replay.ok and replay.ticks_compared == END, "Повтор раннего подкрепления")

	lab.restart()
	lab.advance(9660)
	lab.refresh()
	check(lab.ticks == 9208 and lab.stopped_on_leak and not lab.running and not jobs.patch.disabled, "Пауза на первом расходе")
	lab.play.pressed.emit()
	lab.advance(9660 - lab.ticks)
	lab.refresh()
	check(live.ml_s > 0. and live.litres > 0. and live.integrated_ml == base.integrated_ml, "Вода уже перетекает")
	jobs.patch.pressed.emit()
	jobs.shore.pressed.emit()
	check(jobs.state[4] == 15. and jobs.state[5] == 10., "Две работы на одном шве")
	lab.advance(600)
	var pending: String = ship.trial_save()
	lab.advance(600)
	check(ship.panel_work_sample(idx)[2] == 0. and live.ml_s > 0., "До прижатия течь сохраняется")
	var wet: float = live.litres
	lab.advance(1)
	lab.refresh()
	check(jobs.state[2] == 1. and jobs.state[6] == 0. and live.ml_s == 0. and live.area_mm2 > 0., "Пластырь перекрыл расход, кромки раскрыты")
	lab.advance(600)
	var fixed: String = ship.trial_save()
	lab.advance(14700 - lab.ticks)
	lab.refresh()
	var covered: String = ship.state_hash()
	lab.view.pressed.emit()
	check(lab.graphs and ship.state_hash() == covered, "Графики без вмешательства в расчёт")
	check(jobs.state[0] == 1. and live.length_mm > 20. and absf(live.litres - wet) < 1e-10, "Вода осталась, трещина растёт под накладкой")
	jobs.patch.pressed.emit()
	lab.advance(600)
	check(live.ml_s == 0., "Снятие за 5 секунд")
	lab.advance(1)
	lab.refresh()
	check(jobs.state[0] == 1. and jobs.state[2] == 0. and live.ml_s > 0. and live.ml_s < base.ml_s, "Повторная течь под распоркой")
	lab.advance(END - lab.ticks)
	var end: String = ship.state_hash()
	print("COVER ", wet*1000., " ml, end ", live.litres*1000., " vs ", base.litres*1000., " hash ", end)
	check(absf(live.litres*1000. - live.integrated_ml) < 1e-6 and absf(ship.flood_volume_m3() - 23.85) < 1e-9, "Баланс и интеграл расхода")
	replay = JSON.parse_string(ship.replay_verify())
	check(replay.ok and replay.ticks_compared == END, "Повтор с установкой и снятием")
	for mark in [[10260, pending], [11461, fixed]]:
		check(ship.load_trial(mark[1]), "Загрузка на такте %d" % mark[0])
		var sample: PackedFloat64Array = ship.panel_work_sample(idx)
		if mark[0] == 10260:
			check(sample[4] == 10. and sample[5] == 5., "Сроки не сброшены")
		ship.advance_ticks(14700 - mark[0])
		check(ship.state_hash() == covered, "Продолжение до снятия")
		check(ship.order_panel_work(idx, true, false), "Снятие после загрузки")
		ship.advance_ticks(END - 14700)
		check(ship.state_hash() == end, "Совпадение после повторной течи")
	var path := OS.get_environment("REPAIR_PREVIOUS")
	if not path.is_empty():
		check(ship.load_trial(FileAccess.get_file_as_string(path)), "Старая запись d7ac64d")
		ship.advance_ticks(1260)
		check(ship.state_hash() == "e233e883df3bd702", "Прежний хеш на 91 с")
	var design: String = live.drawing()
	await console(tree, pending, idx)
	await voyage(tree, design, idx)
	print("REPAIR PASS ", good)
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
	check(game.weather_label.text.contains("1.44") and panel.picker.selected == idx, "Поперечная волна и выбор аварийного шва")
	check(panel.jobs.state[4] == 10. and panel.jobs.state[5] == 5., "Обе работы видны в консоли")
	game.ship.advance_ticks(1201)
	game._update_hud()
	check(panel.jobs.state[2] == 1. and panel.jobs.state[6] == 0. and panel.jobs.state[3] == 1., "Заделанный шов остаётся доступен")
	panel.jobs.patch.pressed.emit()
	game.ship.advance_ticks(601)
	game._update_hud()
	check(panel.jobs.state[2] == 0. and absf(panel.jobs.state[7]) > 0., "Возврат течи из консоли")
	game.dcc.get_node("Scroll/DCCBox/Heading/Close").pressed.emit()
	check(not game.dcc.visible and game._voyage_controls.visible, "Возврат к приборам после закрытия")

func voyage(tree: SceneTree, design: String, idx: int) -> void:
	TrialSession.reset()
	if TrialSession.launch(design, false, -1, true, false, false, false, true) != OK:
		check(false, "Спуск")
		return
	await tree.scene_changed
	var game = tree.current_scene
	game.slipway.start.pressed.emit()
	game.slipway._process(game.slipway.duration)
	game.process_mode = Node.PROCESS_MODE_DISABLED
	game.dcc.show()
	game._update_hud()
	var panel = game.repairs
	var ship = game.ship
	check(game.free_sail != null and panel.visible and panel.picker.item_count > idx, "Выбор шва в консоли свободного рейса")
	if not good:
		return
	var recipe: Dictionary = JSON.parse_string(JSON.parse_string(ship.trial_save()).recipe.flooding_json)
	var target := -1
	for i in recipe.compartments.size():
		var c: Dictionary = recipe.compartments[i]
		if c.x_start == -3. and c.base_z == .2 and c.y_center < -1.:
			target = i
	if target < 0 or ship.make_side_breach(target, .10, .26, .12, true) < 0:
		check(false, "Пробоина по левому борту")
		return
	ship.advance_ticks(1200)
	panel.picker.select(idx)
	panel.picker.item_selected.emit(idx)
	panel.jobs.shore.pressed.emit()
	ship.advance_ticks(360)
	game._update_hud()
	check(panel.jobs.state[4] == 12. and game.pending_label.text.contains("распорку"), "Отсчёт в консоли")
	TrialSession.save_path = "user://repair_acceptance.save"
	check(TrialSession.save_trial(ship) == OK, "Сохранение свободного рейса")
	ship.advance_ticks(1560)
	game._update_hud()
	var end: String = ship.state_hash()
	print("FREE ", panel.jobs.state, " ", panel.info.text)
	check(panel.jobs.state[0] == 1. and panel.jobs.state[1] > 0. and panel.jobs.patch.disabled, "Вода из пробоины нагружает распорку")
	check(ship.panel_work_sample(idx + 1)[0] == 0., "Соседняя полоса без распорки")
	check(JSON.parse_string(ship.replay_verify()).ok, "Повтор свободного рейса")
	if TrialSession.resume_trial() != OK:
		check(false, "Чтение свободного рейса")
		return
	await tree.scene_changed
	game = tree.current_scene
	game.process_mode = Node.PROCESS_MODE_DISABLED
	ship = game.ship
	ship.advance_ticks(1560)
	check(game.free_sail != null and ship.state_hash() == end, "Одинаковая реакция после загрузки рейса")
	check(ship.order_panel_work(idx, false, false), "Снятие упора")
	ship.advance_ticks(601)
	check(ship.panel_work_sample(idx)[0] == 0. and ship.panel_work_sample(idx)[1] == 0., "Упор больше не несёт нагрузку")
	DirAccess.remove_absolute(TrialSession.save_path)
