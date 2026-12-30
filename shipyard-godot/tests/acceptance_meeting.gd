extends Node3D
## Два потока в одном проходе, зеркальные опыты на обоих бортах.
var lab = preload("res://scenes/stair_lab.tscn").instantiate()
var ok := true

func check(good: bool, label: String) -> void:
	if not good:
		ok = false
		push_error(label)

func _ready() -> void:
	run.call_deferred()

func run() -> void:
	add_child(lab)
	lab.set_process(false)
	var ship = lab.ship
	var records := []
	var angles := PackedFloat64Array()
	for side in [1, 2]:
		lab.mode.select(side)
		lab.mode.item_selected.emit(side)
		check(lab.lower_gate >= 0 and lab.lower.visible, "Есть нижняя дверь")
		var v: Array = lab.volumes()
		check(absf(v[0]-1024.) < 1e-6 and absf(v[2]-512.) < 1e-6, "Два запаса воды")
		if not ok:
			get_tree().quit(1)
			return
		var snapshot := ""
		var residual := 0.
		var peak := 0.
		var peak_tick := 0
		var moment := 0.
		var heel := 0.
		var first := 0
		lab.toggle.pressed.emit()
		for tick in range(1,721):
			if tick == 301:
				lab.lower.pressed.emit()
			elif tick > 1:
				ship.advance_ticks(1)
			var m: PackedFloat64Array = ship.meeting_sample()
			residual = maxf(residual, absf(ship.flood_volume_m3()-1.536))
			if side == 1:
				angles.append(m[4])
			if tick == 300:
				check(not lab.lower_open and absf(ship.opening_sample(lab.lower_gate)[0]) < 1e-10, "Нижняя дверь держит")
			if tick == 330:
				snapshot = ship.trial_save()
			if m[0] > 0.001 and m[1] > -3.6 and m[1] < -1.2 and absf(m[3]) < 1e-7:
				if first == 0:
					first = tick
				if m[0] > peak:
					peak = m[0]
					peak_tick = tick
			if absf(m[4]) > absf(heel):
				heel = m[4]
			if absf(m[5]) > absf(moment):
				moment = m[5]
			if tick % 60 == 0 and OS.has_environment("MEETING_TRACE"):
				print("TRACE ",side," ",tick," ",m)
		var expected: String = ship.state_hash()
		lab.refresh()
		check(lab.report.text.contains("Крен") and expected == ship.state_hash(), "Показания без изменения мира")
		print("MEETING ",side," first ",first," peak ",peak," tick ",peak_tick," heel ",rad_to_deg(heel)," moment ",moment," residual ",residual," hash ",expected)
		check(first > 300 and peak > 0.005, "Встреча в нижнем проходе")
		check(residual < 1e-9, "Объём с учётом воды в полёте")
		check(absf(moment) > 1. and heel * lab.offset > 0., "Реакция течений и крен на мокрый борт")
		records.append([peak, heel, moment])
		check(not lab.door.visible and not lab.lower_door.visible and lab.lower_open, "Обе двери открыты")
		check(ship.load_trial(snapshot), "Загрузка в ходе перелива")
		ship.advance_ticks(390)
		check(ship.state_hash() == expected, "Совпадение после загрузки")
		var replay: Dictionary = JSON.parse_string(ship.replay_verify())
		check(replay.ok and replay.ticks_compared == 840, "Повтор двух потоков")
	print("MIRROR ",records)
	check(absf(records[0][1]+records[1][1]) < 1e-5, "Зеркальный крен")
	check(absf(records[0][0]-records[1][0]) < 1e-4, "Зеркальный подпор")
	check(absf(records[0][2]+records[1][2]) < 0.01, "Зеркальный момент течений")
	compare_roll(angles)
	# Обычный экран пропускает несколько шагов между кадрами.
	lab.reset()
	lab.toggle.pressed.emit()
	lab._process(0.125)
	for _i in 23:
		lab._process(0.1)
	lab._process(8. / 120.)
	lab.lower.pressed.emit()
	for _i in 12:
		lab._process(0.1)
	check(absf(lab.peak - records[0][0]) < 1e-8, "Пик между кадрами")
	lab.mode.select(0)
	lab.mode.item_selected.emit(0)
	check(not lab.lower.visible and lab.lower_gate < 0 and absf(ship.flood_volume_m3()-1.024)<1e-9,"Возврат к одному потоку")
	var previous := OS.get_environment("MEETING_PREVIOUS")
	if not previous.is_empty():
		check(ship.load_trial(FileAccess.get_file_as_string(previous)), "Рейс ae38c8d")
		var old: Dictionary = JSON.parse_string(ship.replay_verify())
		check(old.ok and old.ticks_compared == 840 and ship.state_hash() == "dee141f1d530d769","Повтор ae38c8d")
	print("MEETING PASS ",ok)
	get_tree().quit(0 if ok else 1)

# Те же начальные объёмы и действия. В одном контроле сохраняем вес
# и перенос воды без реакции течений, во втором используем старый поток.
func compare_roll(angles: PackedFloat64Array) -> void:
	lab.mode.select(1)
	lab.reset()
	var ship = lab.ship
	var recipe: Dictionary = JSON.parse_string(ship.trial_save()).recipe
	for flag in ["current_feedback", "floor_meeting"]:
		# Сохраняем целые номера портов при замене одного параметра.
		var net: String = recipe.flooding_json.replace('"%s":true' % flag, '"%s":false' % flag)
		check(net != recipe.flooding_json, "Флаг контроля " + flag)
		# В ae38c8d ещё не было распределённой инерции настила.
		if flag == "floor_meeting":
			net = net.replace('"distributed_inertia":true', '"distributed_inertia":false')
			net = net.replace('"local_heads":true', '"local_heads":false')
			net = net.replace('"large_angles":true', '"large_angles":false')
			net = net.replace('"wall_contact":true', '"wall_contact":false')
			# В старой сети не было дополнительных рёбер швов. Восстанавливаем
			# прежний порядок проёмов и номера дверей для исходного хеша.
			var earlier: Dictionary = JSON.parse_string(net)
			var seams := []
			for panel in earlier.panels:
				seams.append(int(panel.seam))
			seams.sort()
			seams.reverse()
			for k in seams:
				earlier.openings.remove_at(k)
			earlier.erase("panels")
			lab.prepare_openings(earlier)
			net = JSON.stringify(earlier)
		check(ship.load_blueprint(recipe.blueprint_json, recipe.mass_kg, recipe.kg) and ship.attach_flooding(net), "Сборка контроля")
		ship.advance_ticks(120)
		ship.order_opening(lab.gate, true, 0.)
		var diff := 0.
		var residual := 0.
		for i in angles.size():
			if i == 300:
				ship.order_opening(lab.lower_gate, true, 0.)
			ship.advance_ticks(1)
			var m: PackedFloat64Array = ship.meeting_sample()
			diff = maxf(diff, absf(angles[i]-m[4]))
			residual = maxf(residual, absf(ship.flood_volume_m3()-1.536))
		print("CONTROL ",flag," delta_deg ",rad_to_deg(diff)," residual ",residual)
		check(residual<1e-9 and diff>1e-10, "Крен реагирует на изменение " + flag)
		if flag == "floor_meeting":
			check(ship.state_hash() == "544dcdc9e07e6475", "Совпадение с исходной версией ae38c8d")
