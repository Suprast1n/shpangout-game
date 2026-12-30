extends Node
## Проверяем оба положения двери. Сверяем
## прошедший через дверь объём независимо с запасом в дальнем трюме.
var good := true

func check(result: bool, message: String) -> void:
	print("SWEEP ",message," ",result)
	if not result:
		good = false
		push_error(message)

func _ready() -> void:
	run.call_deferred()

func run() -> void:
	var tree := get_tree()
	tree.current_scene = null
	tree.change_scene_to_file("res://scenes/panel_lab.tscn")
	await tree.scene_changed
	var panel = tree.current_scene
	for item in panel.desk.get_children():
		if item is Button and item.text=="Волна в трюме":
			item.pressed.emit()
			break
	if tree.current_scene==panel:
		push_error("Нет перехода из опыта с переборкой")
		tree.quit(1)
		return
	await tree.scene_changed
	var lab = tree.current_scene
	lab.set_process(false)
	check(lab.error.is_empty() and lab.opened,"Запуск")
	if not good:
		tree.quit(1)
		return
	var initial: String = lab.trials[1].ship.state_hash()
	var first := ""
	for opened in [true,false]:
		if not opened:
			lab.gate.pressed.emit()
		var control = lab.trials[0]
		var live = lab.trials[1]
		var ship = live.ship
		check(lab.ticks==1 and lab.opened==opened,"Смена положения двери с начала опыта")
		check(control.capacity==0. and live.capacity< -40. and lab.desk.diff[0]>7. and absf(lab.desk.diff[-1])<1e-8,"Волна начинается у листа")
		lab.play.pressed.emit()
		lab.step.pressed.emit()
		check(not lab.running and lab.ticks==4,"Шаг без пуска часов")
		var residual := 0.
		var pair := 0.
		var snapshot := ""
		while lab.ticks<lab.STOP and lab.error.is_empty():
			lab.advance(1)
			residual = maxf(residual,absf(ship.flood_volume_m3()-17.7))
			var sum := 0.
			for v in ship.wall_volume_shifts():
				sum += v
			pair = maxf(pair,absf(sum))
			if lab.ticks==30:
				snapshot = ship.trial_save()
				var before: String = ship.state_hash()
				lab.view.pressed.emit()
				check(lab.hold.water.mesh!=null and lab.hold.skin.sheets.size()==1,"Поле воды и тот же лист в 3D")
				var old: Vector3 = lab.hold.camera.position
				lab.hold.change_angle.emit()
				check(old!=lab.hold.camera.position,"Камера у рейки")
				lab.view.pressed.emit()
				check(before==ship.state_hash(),"Осмотр не меняет опыта")
			if lab.ticks==240 and opened:
				first = control.ship.state_hash()
				print("AT 2s ",control.litres," ",live.litres," ",first)
				check(absf(control.litres-3.40318)<.001 and live.litres>7.,"Вытеснение усиливает поток")
		check(lab.error.is_empty() and lab.ticks==360,"Детальный расчёт до конца")
		check(residual<1e-9 and pair<1e-10,"Вода и парность вместимости на каждом такте")
		var report: Dictionary = JSON.parse_string(ship.flooding_report())
		var received := 0.
		for room in report.compartments:
			var bounds: Array = room.bounds_m
			if bounds[0]==1. and bounds[2]==.2:
				received += room.water_m3
		print("GAUGES ",lab.desk.peak," peaks at ",lab.desk.when," net ",live.litres," residual ",residual," capacity ",pair)
		check(absf(received-4.2-live.litres*.001)<1e-9,"Интеграл расхода совпадает с прибывшей водой")
		if opened:
			check(lab.desk.when.x<lab.desk.when.y and lab.desk.when.y<lab.desk.when.z and lab.desk.peak.z>1.,"Порядок пиков от листа через проём")
			check(live.flow<0. and live.litres>0.,"Обратная волна")
		else:
			check(live.litres==0. and lab.desk.peak.y>3. and lab.desk.peak.z<.1,"Отражение без перетекания")
		var end: String = ship.state_hash()
		var replay: Dictionary = JSON.parse_string(ship.replay_verify())
		check(replay.ok and replay.ticks_compared==360,"Покадровый повтор")
		check(ship.load_trial(snapshot),"Загрузка на фронте волны")
		ship.advance_ticks(330)
		check(ship.state_hash()==end,"Тот же результат при продолжении")
	lab.gate.pressed.emit()
	check(lab.trials[1].ship.state_hash()==initial,"Возврат к открытому варианту")
	var path := OS.get_environment("SWEEP_PREVIOUS")
	if not path.is_empty():
		var legacy = lab.trials[0].ship
		check(legacy.load_trial(FileAccess.get_file_as_string(path)),"Сохранение fc2ad0f")
		legacy.advance_ticks(239)
		check(legacy.state_hash()==first,"Продолжение старого опыта совпало с контролем")
	lab.yard.pressed.emit()
	if tree.current_scene==lab:
		push_error("Не открылась верфь")
		tree.quit(1)
		return
	await tree.scene_changed
	await launch(tree)
	print("SQUEEZE PASS ",good)
	tree.quit(0 if good else 1)

func launch(tree: SceneTree) -> void:
	var editor = tree.current_scene
	for i in 4:
		await tree.process_frame
	editor.handoff_to_simulation(false,false,false,false,false,true)
	if tree.current_scene==editor:
		check(false,"Спуск баржи в свободный рейс")
		return
	await tree.scene_changed
	var game = tree.current_scene
	game.process_mode = Node.PROCESS_MODE_DISABLED
	var ship = game.ship
	check(game.free_sail!=null and game.wall_skin.sheets.size()==1 and ship.flood_volume_m3()==0.,"Сухая баржа в свободном рейсе")
	var net: Dictionary = JSON.parse_string(JSON.parse_string(ship.trial_save()).recipe.flooding_json)
	var id := -1
	for i in net.compartments.size():
		var c: Dictionary = net.compartments[i]
		if c.x_start==-1. and c.base_z==.2 and c.y_center< -1.:
			id = i
			break
	if id<0 or ship.make_side_breach(id,.035,.28,.14,true)<0:
		check(false,"Боковая пробоина")
		return
	var residual := 0.
	for i in 480:
		ship.advance_ticks(1)
		residual = maxf(residual,absf(ship.flood_balance()[5]))
	var gained: float = Array(ship.wall_volume_shifts()).max()
	var level: float = ship.floor_depth_at(id,-.1,-1.7)
	print("SAIL ",gained," depth ",level," water ",ship.flood_volume_m3()," residual ",residual)
	check(gained>1e-6 and level>0. and residual<1e-9,"У пробоины на верфи действует тот же расчёт")
	var replay: Dictionary = JSON.parse_string(ship.replay_verify())
	check(replay.ok and replay.ticks_compared==480,"Повтор свободного рейса")
