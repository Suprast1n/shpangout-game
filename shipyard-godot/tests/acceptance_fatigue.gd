extends Node
## Полный путь от качки до микротечи. Новый и повреждённый швы
## работают на одинаковых баржах. Повторяем весь опыт в штиль.
var good := true

func check(result: bool,message: String) -> void:
	print("FATIGUE ",message," ",result)
	if not result:
		good = false
		push_error(message)

func _ready() -> void:
	run.call_deferred()

func run() -> void:
	var tree := get_tree()
	tree.current_scene = null
	tree.change_scene_to_file("res://scenes/strike_lab.tscn")
	await tree.scene_changed
	var first = tree.current_scene
	for item in first.desk.get_children():
		if item is Button and item.text=="Усталость шва":
			item.pressed.emit()
			break
	if tree.current_scene==first:
		push_error("Нет перехода к усталости шва")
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
	for rough in [true,false]:
		if not rough:
			lab.gate.pressed.emit()
		var control = lab.trials[0]
		var live = lab.trials[1]
		var ship = live.ship
		check(live.index==control.index and absf(live.depth-1.69)<1e-12 and absf(control.depth-.1)<1e-12,"Локальный дефект у пятой стойки")
		check(not ship.weld_warning().is_empty() and control.ship.weld_warning().is_empty(),"Предупреждение в консоли")
		lab.play.pressed.emit()
		lab.step.pressed.emit()
		check(lab.ticks==421 and not lab.running and live.through<0.,"Первая волна без течи")
		var hash_at_step: String = ship.state_hash()
		lab.view.pressed.emit()
		lab.hold.change_angle.emit()
		check(lab.hold.zoom==lab.close and ship.state_hash()==hash_at_step,"Срез и приближение не меняют физику")
		lab.view.pressed.emit()
		var balance := 0.
		var max_drift := 0.
		var max_diff := 0.
		var peak_delta := 0.
		var previous: float = live.depth
		var monotone := true
		var before := ""
		var tick_at_break := -1
		var after := ""
		var bend := 0.
		var neighbor := 0.
		while lab.ticks<lab.stop_ticks and lab.error.is_empty():
			lab.advance(1)
			monotone = monotone and live.depth>=previous
			previous = live.depth
			balance = maxf(balance,absf(ship.flood_balance()[5]))
			max_drift = maxf(max_drift,absf(ship.flood_volume_m3()-23.85))
			bend = maxf(bend,absf(ship.panel_sample(live.index)[4]))
			if live.through<0.:
				peak_delta = maxf(peak_delta,absf(live.stress-control.stress))
			elif tick_at_break<0:
				tick_at_break = lab.ticks
				check(live.cycles>=20. and live.ml_s>0. and live.area_mm2>0.,"Сквозной дефект и первый расход на одном такте")
			if lab.ticks%60==0:
				max_diff = maxf(max_diff,absf(live.litres*1000.-live.integrated_ml))
				neighbor = maxf(neighbor,absf(ship.weld_sample(live.strips[1][0])[0]-.0001))
			if rough and lab.ticks==8639:
				before = ship.trial_save()
			if rough and lab.ticks==10000:
				after = ship.trial_save()
		print("ROUGH ",rough," PEAK ",live.largest," BREAK ",tick_at_break," TIME ",live.through," GROWTH ",live.cycles," AREA ",live.area_mm2," LENGTH ",live.length_mm," ML ",live.integrated_ml," END ",ship.state_hash())
		print("RESIDUAL ",balance," DRIFT ",max_drift," FLOW ",max_diff," STRESS ",peak_delta)
		check(lab.error.is_empty() and lab.ticks==10920 and monotone,"91 с без самозалечивания")
		check(peak_delta<1e-8 and bend==0. and neighbor<1e-12,"Одна нагрузка до прорыва, без пластического раскрытия и переноса на соседний шов")
		check(absf(control.depth-.1)<1e-12 and control.length_mm==0. and control.litres==0.,"Новый шов сохранил герметичность")
		check(balance<1e-10 and max_drift<1e-9 and max_diff<1e-6,"Баланс и интеграл расхода совпали с запасом справа")
		if rough:
			check(live.through>70. and live.through<82. and live.length_mm>20. and live.integrated_ml>10. and live.integrated_ml<16.,"Течь только после серии циклов")
			check("сквозная" in ship.weld_warning(),"Сообщение о прорыве")
			var end: String = ship.state_hash()
			var replay: Dictionary = JSON.parse_string(ship.replay_verify())
			check(replay.ok and replay.ticks_compared==10920,"Повтор до последнего такта")
			check(ship.load_trial(before),"Загрузка внутри незамкнутого цикла")
			var reopened := -1
			for i in range(8640,lab.stop_ticks+1):
				ship.advance_ticks(1)
				if reopened<0 and ship.weld_sample(live.index)[3]>0.:
					reopened = i
			check(reopened==tick_at_break and ship.state_hash()==end,"Тот же такт прорыва и итоговое состояние")
			check(ship.load_trial(after),"Загрузка с уже открытой течью")
			ship.advance_ticks(lab.stop_ticks-10000)
			check(ship.state_hash()==end,"Тот же расход после загрузки")
		else:
			check(live.through<0. and live.cycles==0. and absf(live.depth-1.69)<1e-12 and live.litres==0.,"В штиль надрез не растёт")
	lab.gate.pressed.emit()
	check(lab.trials[1].ship.state_hash()==initial,"Возврат к волнению")
	var path := OS.get_environment("FATIGUE_PREVIOUS")
	if not path.is_empty():
		var old = lab.trials[0].ship
		check(old.load_trial(FileAccess.get_file_as_string(path)),"Запись 85805aa")
		old.advance_ticks(662)
		check(old.state_hash()=="ba92a45667b09bfb" and old.weld_sample(8).is_empty(),"Старое продолжение без усталости")
	print("FATIGUE PASS ",good)
	tree.quit(0 if good else 1)
