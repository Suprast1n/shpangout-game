extends Node
## Сравнение двух миров, которые отличаются только передачей отражения на сталь.
var good := true

func check(result: bool,message: String) -> void:
	print("STRIKE ",message," ",result)
	if not result:
		good = false
		push_error(message)

func _ready() -> void:
	run.call_deferred()

func run() -> void:
	var tree := get_tree()
	tree.current_scene = null
	tree.change_scene_to_file("res://scenes/squeeze_lab.tscn")
	await tree.scene_changed
	var first = tree.current_scene
	for item in first.desk.get_children():
		if item is Button and item.text=="Удар волны":
			item.pressed.emit()
			break
	if tree.current_scene==first:
		push_error("Нет перехода к удару волны")
		tree.quit(1)
		return
	await tree.scene_changed
	var lab = tree.current_scene
	lab.set_process(false)
	check(lab.error.is_empty() and lab.variant,"Загрузка пары барж")
	if not good:
		tree.quit(1)
		return
	var initial: String = lab.trials[1].ship.state_hash()
	var old := OS.get_environment("STRIKE_PREVIOUS")
	for thin in [true,false]:
		if not thin:
			lab.gate.pressed.emit()
		var control = lab.trials[0]
		var live = lab.trials[1]
		var ship = live.ship
		check(live.profile==(2 if thin else 3) and lab.ticks==1,"Толщина профиля")
		lab.play.pressed.emit()
		lab.step.pressed.emit()
		check(lab.ticks==4 and not lab.running,"Пауза и шаг")
		var residual := 0.
		var total := 0.
		var sea := [0.,0.]
		var received := 0.
		var peak_heel := 0.
		var saved := ""
		var during := ""
		var direct := 0.
		while lab.ticks<lab.stop_ticks and lab.error.is_empty():
			lab.advance(1)
			for i in 2:
				var s = lab.trials[i].ship
				var b: PackedFloat64Array = s.flood_balance()
				sea[i] += b[1]-b[2]-b[3]
				residual = maxf(residual,absf(b[5]))
				total = maxf(total,absf(s.flood_volume_m3()-23.85-sea[i]))
			peak_heel = maxf(peak_heel,absf(live.heel))
			received += live.flow/lab.RATE
			direct = maxf(direct,absf(received-live.litres))
			if lab.ticks==355:
				saved = ship.trial_save()
				var before: String = ship.state_hash()
				lab.view.pressed.emit()
				var pos: Vector3 = lab.hold.camera.position
				lab.hold.change_angle.emit()
				check(lab.hold.water.mesh!=null and lab.hold.skin.sheets.size()==1 and pos.z*lab.hold.camera.position.z<0.,"Один лист, камеры с двух сторон")
				lab.view.pressed.emit()
				check(before==ship.state_hash() and live.litres<1e-7 and live.dynamic>0.,"Набег до течи, смена вида без шага")
			if lab.ticks==540:
				during = ship.trial_save()
		print("THICKNESS ",live.profile," STATIC ",control.peak," PEAK ",live.peak," CAP ",live.capacity," FAILED ",live.failed," LEAK ",live.leaked," L ",live.litres," MAX PA ",live.max_dynamic," ROLL ",peak_heel)
		print("RESIDUAL ",residual," TOTAL ",total," FLOW ",direct," SEA ",sea)
		check(lab.error.is_empty() and lab.ticks==1080 and peak_heel>10. and peak_heel<20.,"Девять секунд бортовой качки")
		check(control.max_dynamic==0. and control.peak<control.capacity and control.failed<0. and control.litres<1e-7,"В контрольном трюме сухо")
		check(residual<1e-10 and total<1e-9 and sea[1]>0.,"Общий баланс с переливом через борт")
		check(direct<1e-6,"Вода за двумя полосами шва равна интегралу расходов")
		check(live.max_dynamic>100. and live.max_dynamic<300.,"Импульс на листе")
		if thin:
			check(lab.desk.loads[1].size()==roundi(live.failed*lab.RATE)+1,"График обрывается при отказе")
			check(live.peak>=live.capacity and live.failed>3. and live.failed<3.2 and live.leaked>live.failed and live.leaked<3.4,"Сначала отказ, затем раскрытие")
			check(live.gap>0. and live.litres>130. and live.litres<150.,"Переток в сухой трюм")
		else:
			check(live.peak<live.capacity and live.failed<0. and live.gap==0. and live.litres<1e-7,"Усиленная стойка сохранила шов")
		for t in lab.trials:
			var replay: Dictionary = JSON.parse_string(t.ship.replay_verify())
			check(replay.ok and replay.ticks_compared==1080,"Повтор до последнего такта")
		var end: String = ship.state_hash()
		for snapshot in [[355,saved],[540,during]]:
			check(ship.load_trial(snapshot[1]),"Загрузка на такте %d"%snapshot[0])
			ship.advance_ticks(lab.stop_ticks-snapshot[0])
			check(ship.state_hash()==end,"Одинаковое состояние после продолжения")
	lab.gate.pressed.emit()
	check(lab.trials[1].ship.state_hash()==initial,"Возврат к тонкой стойке")
	if not old.is_empty():
		var legacy = lab.trials[0].ship
		check(legacy.load_trial(FileAccess.get_file_as_string(old)),"Чтение рейса 2a1f88d")
		legacy.advance_ticks(479)
		check(legacy.state_hash()=="2c87261225d385ed","Совпадение с прежним расчётом")
	# Спускаем усиленный вариант. Данные опыта в него не переносятся.
	lab.gate.pressed.emit()
	lab.yard.pressed.emit()
	if tree.current_scene==lab:
		push_error("Нет перехода на верфь")
		tree.quit(1)
		return
	await tree.scene_changed
	await launch(tree)
	print("STRIKE PASS ",good)
	tree.quit(0 if good else 1)

func launch(tree: SceneTree) -> void:
	var editor = tree.current_scene
	for _i in 4:
		await tree.process_frame
	editor.handoff_to_simulation(false,false,false,false,false,true)
	if tree.current_scene==editor:
		check(false,"Спуск баржи")
		return
	await tree.scene_changed
	var game = tree.current_scene
	game.process_mode = Node.PROCESS_MODE_DISABLED
	var ship = game.ship
	var net: Dictionary = JSON.parse_string(JSON.parse_string(ship.trial_save()).recipe.flooding_json)
	var target := -1
	var panel := -1
	for i in net.compartments.size():
		var c: Dictionary = net.compartments[i]
		if c.x_start==-3. and c.base_z==.2 and c.y_center< -1.:
			target = i
	for i in net.panels.size():
		var p: Dictionary = net.panels[i]
		if p.axis==1 and p.height_m>2. and absf(net.openings[p.seam].xy[0])<.31:
			panel = i
	var posts: Array = JSON.parse_string(ship.brace_report())
	check(game.free_sail!=null and game.wall_skin.sheets.size()==1 and ship.flood_volume_m3()==0.,"Сухая баржа в свободном рейсе")
	check(net.get("floor_strikes",false) and posts.size()==9 and posts[4].capacity_n>19000.,"С верфи пришла усиленная стойка")
	if mini(target,panel)<0 or ship.make_side_breach(target,.10,.26,.12,true)<0:
		check(false,"Пробоина по левому борту")
		return
	var peak := 0.
	var residual := 0.
	for i in 1440:
		ship.advance_ticks(1)
		peak = maxf(peak,absf(ship.panel_strikes_pa()[panel]))
		residual = maxf(residual,absf(ship.flood_balance()[5]))
	print("SEA TEST ",peak," Pa ",ship.flood_volume_m3()," m3")
	check(peak>1. and ship.flood_volume_m3()>2. and residual<1e-9,"Волна от пробоины нагружает продольный лист")
	var replay: Dictionary = JSON.parse_string(ship.replay_verify())
	check(replay.ok and replay.ticks_compared==1440,"Повтор свободного рейса")
