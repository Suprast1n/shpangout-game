extends Node
## Полный пароход в свободном рейсе. WATER_FRAMES — каталог для двух камер.
var ok := true
var ship
var directory := OS.get_environment("WATER_FRAMES")
var camera: Camera3D
var close_up := OS.get_environment("HATCH_IMPACT_FRAMES") == "1"

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	if not value:
		ok = false
		push_error(label)

func exercise() -> void:
	var tree := get_tree()
	tree.current_scene = null
	tree.change_scene_to_file(TrialSession.EDITOR)
	await tree.scene_changed
	var editor = tree.current_scene
	if not editor.load_preset("Грузовой пароход · 136 м"):
		printerr(editor._status.text)
		tree.quit(1)
		return
	editor.find_child("ProjectMenu",true,false).get_popup().id_pressed.emit(10)
	await tree.scene_changed
	var trial = tree.current_scene
	trial.slipway.start.pressed.emit()
	trial.slipway._process(trial.slipway.duration)
	ship = trial.ship
	ship.process_mode = Node.PROCESS_MODE_DISABLED
	ship.advance_ticks(120)
	var hold: Dictionary = JSON.parse_string(ship.working_hold_report())
	check(trial.free_sail != null and trial.working_hold != null and not hold.hatches.is_empty(), "Свободный рейс с грузовым люком")
	if not ok:
		tree.quit(1)
		return
	var initial: String = ship.trial_save()
	check(ship.flood_volume_m3() == 0., "Сухой пароход перед штормом")
	check(ship.order_opening(hold.hatches[0].index, true, 0.), "Открыть люк")
	trial._set_weather(26., 90., 235)
	var snapshot := ""
	var first_deck := 0
	var first_air := 0
	var first_contact := 0
	var first_sheet := 0
	var peak := 0.
	var wall_peaks := PackedFloat64Array([0., 0., 0.])
	var drift_max := 0.
	var spray_peak := 0.
	var spray_tick := 0
	var first_spray := 0
	var splash_save := ""
	var saved_at := 0
	var on_deck := 0.
	var max_error := 0.
	var treads := {}
	var floor_wet := false
	var crossed := 0.
	var ten_liters := 0
	var cubic_meter := 0
	for tick in range(1,721):
		ship.advance_ticks(1)
		var deck: float = ship.deck_water_m3()
		var air: PackedFloat64Array = ship.falling_water_sample()
		var total: float = ship.flood_volume_m3()
		var loads: PackedFloat64Array = ship.wall_loads_n()
		for i in 3:
			wall_peaks[i] = maxf(wall_peaks[i], loads[i])
		var q := 0.
		for gate in hold.hatches:
			q += ship.opening_sample(gate.index)[0]
		crossed += q / 120.
		# Первые следы влаги чувствительны к численному размытию.
		# Отдельно измеряем прохождение конечных объёмов через весь люк.
		if ten_liters == 0 and crossed >= 0.01:
			ten_liters = tick
		if cubic_meter == 0 and crossed >= 1.0:
			cubic_meter = tick
		max_error = maxf(max_error, maxf(absf(ship.flood_balance()[5]), absf(crossed - (total-deck))))
		if first_deck == 0 and deck > 1e-8:
			first_deck = tick
		if first_sheet == 0 and q > 1e-6:
			first_sheet = tick
		if first_air == 0 and air[0] > 1e-8:
			first_air = tick
		if first_contact == 0 and air[1] > 1e-7:
			first_contact = tick
		var spray: float = ship.spray_volume_m3()
		if spray > 0. and first_spray == 0:
			first_spray = tick
		if spray > spray_peak:
			spray_peak = spray
			spray_tick = tick
		if tick in [384,400,416,432]:
			measure_sheet(tick)
		# Время удара зависит от посадки и движения воды по палубе.
		if tick >= 300 and saved_at == 0 and spray > 0.001:
			splash_save = ship.trial_save()
			saved_at = tick
		var flow: PackedFloat64Array = ship.deck_water_report()
		on_deck += (flow[6] - flow[7] - flow[8]) / 120.
		max_error = maxf(max_error, maxf(absf(on_deck - deck), absf(flow[8] - q)))
		check(spray >= 0. and spray <= air[0] + 1e-10, "Брызги входят в объём летящей воды")
		peak = maxf(peak, air[0])
		var drift: Vector3 = ship.hatch_displacement_m()
		if air[0] > 0.01:
			drift_max = maxf(drift_max, Vector2(drift.x, drift.z).length())
		if tick == 300:
			snapshot = ship.trial_save()
		if tick % 60 == 0:
			floor_wet = sample_floor(treads) or floor_wet
			print("STORM ",tick," deck ",deck," hatch ",q," air ",air[0]," landed ",total-deck-air[0]," steps ",treads.size()," drift ",drift," spray ",spray)
		if not directory.is_empty():
			if close_up and tick >= 320 and tick <= 576 and tick % 8 == 0:
				await capture(trial, (tick-312) / 8)
			elif not close_up and tick % 24 == 0:
				await capture(trial, tick / 24)
	var expected: String = ship.state_hash()
	print("STORM wall peaks N ", wall_peaks)
	check(wall_peaks[0] > 0. and wall_peaks[1] > 0. and wall_peaks[2] > 0., "Набег на стены и подступенки, разгрузка")
	print("STORM spray first ",first_spray," peak ",spray_peak," tick ",spray_tick)
	check(first_spray >= first_contact and spray_peak > 0.001, "Разлёт начинается после удара")
	print("STORM drift max m ",drift_max)
	check(drift_max > 0.01, "Вода смещается относительно люка")
	print("STORM wet elevations cm ",treads.keys())
	print("STORM first ",[first_deck, first_sheet, first_air, first_contact]," peak ",peak," residual ",max_error," hash ",expected)
	print("STORM crossed ticks 10 L ", ten_liters, " 1 m3 ", cubic_meter, " total ", crossed)
	check(ten_liters >= first_sheet and cubic_meter > ten_liters, "Через люк прошли 10 л, затем 1 м³")
	check(first_deck > 0 and first_sheet > first_deck and absi(first_air - first_sheet) <= 1 and first_contact > first_air, "Палуба, перелив, удар")
	check(floor_wet and treads.size() >= 2, "Намокли и проступи, и настил")
	check(max_error < 1e-8 and crossed > 0.1, "Расход через люк и баланс всей воды")
	check(saved_at > 0 and saved_at < 720, "Сохранение во время брызг до конца прогона")
	check(ship.load_trial(splash_save) and ship.spray_volume_m3() > 0.001, "Загрузка во время разлёта")
	ship.advance_ticks(720 - saved_at)
	check(ship.state_hash() == expected, "Продолжение с брызгами")
	check(ship.load_trial(snapshot), "Загрузка в момент перелива")
	ship.advance_ticks(420)
	check(ship.state_hash() == expected, "Продолжение с водой в полёте")
	var replay: Dictionary = JSON.parse_string(ship.replay_verify())
	check(replay.ok and replay.ticks_compared == 840, "Повтор шторма")
	# В момент закрытия часть воды уже прошла створку и должна долететь.
	check(ship.load_trial(snapshot), "Возврат к открытому люку")
	var passed: float = ship.flood_volume_m3() - ship.deck_water_m3()
	var flying: float = ship.falling_water_sample()[0]
	check(not ship.hatch_displacement_m().is_zero_approx(), "Поток из люка ещё в воздухе")
	check(ship.order_opening(hold.hatches[0].index, false, 0.), "Закрыть люк под волной")
	# Общий объём в полёте включает каскады со ступеней. Отдельно
	# проверяем исчезновение падающей струи именно из люка.
	var closing_error := 0.
	var stair_samples := 0
	for i in 480:
		ship.advance_ticks(1)
		closing_error = maxf(closing_error, absf(ship.deck_water_report()[8]))
		closing_error = maxf(closing_error, absf(ship.flood_volume_m3()-ship.deck_water_m3()-passed))
		if i >= 240 and not ship.hatch_displacement_m().is_zero_approx():
			closing_error = INF
		# Через две секунды исходная струя уже долетела. Проверяем
		# продолжающийся слив со ступеней отдельно от брызг и люка.
		if i >= 240 and (i + 1) % 60 == 0 and stair_drain():
			stair_samples += 1
	print("STORM stair samples after closing ", stair_samples, "/4")
	check(stair_samples > 0, "После закрытия люка вода продолжает стекать с трапа")
	var after: float = ship.flood_volume_m3() - ship.deck_water_m3()
	print("STORM closing error ", closing_error, " stair cascades ",ship.falling_water_sample()[0])
	check(closing_error < 1e-8 and flying > 0.1,
		"После закрытия падают только ранее выпущенные порции")
	check(ship.spray_volume_m3() < 0.0001, "После закрытия брызги осели")
	print("STORM closing ",passed," flying ",flying," after ",after," spray ",ship.spray_volume_m3())
	check(ship.load_trial(initial), "Возврат к закрытому люку")
	trial._set_weather(26., 90., 235)
	var washed := false
	var leak := 0.
	for tick in 720:
		ship.advance_ticks(1)
		var deck: float = ship.deck_water_m3()
		washed = washed or deck > 1.
		leak = maxf(leak, absf(ship.flood_volume_m3()-deck))
	check(washed and leak < 1e-9 and ship.spray_volume_m3() == 0., "Через закрытый люк нет перелива")
	print("STORM shut ",leak," hash ",ship.state_hash())
	var closed_hash: String = ship.state_hash()
	var curtain := OS.get_environment("STORM_BEFORE_BREAKUP")
	if not curtain.is_empty():
		check(ship.load_trial(FileAccess.get_file_as_string(curtain)), "Рейс 51f7729")
		check(ship.state_hash() == "31e61c84b366e032", "Повтор до распада потока")
		print("STORM before breakup ",ship.state_hash())
	var before := OS.get_environment("STORM_BEFORE_SPRAY")
	if not before.is_empty():
		check(ship.load_trial(FileAccess.get_file_as_string(before)), "Рейс 092b02c")
		check(ship.state_hash() == "be81a09e9466cabe" and ship.spray_volume_m3() == 0., "Повтор до разлёта")
		print("STORM before spray ",ship.state_hash())
	var previous := OS.get_environment("STORM_BEFORE_DRIFT")
	if not previous.is_empty():
		check(ship.load_trial(FileAccess.get_file_as_string(previous)), "Рейс 1d8fe31")
		check(ship.state_hash() == "7a99e75e087a36d7", "Перелив до учёта сноса")
		print("STORM before drift ",ship.state_hash())
	var old := OS.get_environment("STORM_LEGACY")
	if not old.is_empty():
		check(ship.load_trial(FileAccess.get_file_as_string(old)), "Рейс ed5a9f9")
		check(ship.state_hash() == "4ff1ec6d3e223680", "Шесть секунд старого шторма")
		print("STORM legacy ",ship.state_hash())
	print("ACCEPTANCE CARGO STORM ",expected," ",closed_hash," PASS" if ok else " FAIL")
	tree.quit(0 if ok else 1)

func on_stairs(p: Vector3) -> bool:
	return p.x >= 24.39 and p.x <= 32.88 and p.z >= 1.76 and p.z <= 3.28

func stair_drain() -> bool:
	var air: PackedFloat64Array = ship.falling_water_sample()
	if air[0] <= ship.spray_volume_m3() or air[1] <= 0.:
		return false
	var mesh = ship.flood_mesh()
	if not mesh:
		return false
	var data: Array = mesh.surface_get_arrays(0)
	var xyz: PackedVector3Array = data[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array = data[Mesh.ARRAY_TEX_UV]
	# Короткая дуга перелива между уровнями. У струи из люка
	# и разлетающихся капель другие значения UV.y.
	for i in uv.size():
		if uv[i].y >= 18. and uv[i].y <= 19. and xyz[i].y > 4.86 and on_stairs(xyz[i]):
			return true
	return false

func sample_floor(treads: Dictionary) -> bool:
	var mesh = ship.flood_mesh()
	if not mesh:
		return false
	var data: Array = mesh.surface_get_arrays(0)
	var xyz: PackedVector3Array = data[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array = data[Mesh.ARRAY_TEX_UV]
	var wet := false
	var plume := false
	var droplets := 0
	for i in uv.size():
		if uv[i].y >= 21.:
			droplets += 1
		if uv[i].y == 20.:
			plume = true
		if uv[i].y != 1.25 or uv[i].x < 0.00005:
			continue
		var bed := roundi((xyz[i].y - uv[i].x) * 100.)
		if bed == 486:
			wet = true
		elif on_stairs(xyz[i]):
			treads[bed] = true
	if ship.falling_water_sample()[0] > 0.1:
		check(plume, "Есть поверхность свободно падающей воды")
	if ship.spray_volume_m3() > 0.001:
		check(droplets > 0, "Геометрия брызг")
	return wet

func capture(trial, frame: int) -> void:
	if not camera:
		camera = Camera3D.new()
		trial.hull.add_child(camera)
		camera.near = 0.02
		camera.far = 6200.
		trial.water_foam.button_pressed = false
		for node in trial.get_children():
			if node is CanvasLayer or node is Control:
				node.hide()
		camera.make_current()
		trial.onboard.set_openings(JSON.parse_string(trial.ship.flooding_report()).openings)
	trial._process(0.)
	trial.inside.refresh(true)
	if close_up:
		await snap(trial, "impact", frame, Vector3(24.2,5.75,6.65), Vector3(27.5,5.5,3.1), 53.)
		return
	await snap(trial, "deck", frame, Vector3(34,14,11), Vector3(28,9,2), 53.)
	await snap(trial, "hold", frame, Vector3(23.3,6.85,7.36), Vector3(28.3,6.75,2.4), 55.)

func snap(trial, side: String, frame: int, eye: Vector3, aim: Vector3, fov: float) -> void:
	camera.fov = fov
	camera.position = eye
	camera.look_at(trial.hull.to_global(aim), trial.hull.global_basis.y)
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	check(img.save_png(directory.path_join("%s-%03d.png" % [side,frame])) == OK, "Снимок")

# Измеряем просветы через контур падающего потока. Для каждой отметки
# берём пересечения треугольников с горизонтальной плоскостью и объединяем
# их проекции на продольную ось в пределах марша.
func measure_sheet(tick: int) -> void:
	var a: Array = ship.flood_mesh().surface_get_arrays(0)
	var xyz: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV]
	var coverage := []
	var gaps := []
	for height in [5.4,6.0,6.6,7.2,7.8,8.4]:
		var blocked := PackedByteArray()
		blocked.resize(800)
		for k in range(0,uv.size(),3):
			if uv[k].y != 20.:
				continue
			var first := INF
			var last := -INF
			for i in 3:
				var p := xyz[k+i]
				var q := xyz[k+(i+1)%3]
				if (p.y > height) != (q.y > height):
					var x := lerpf(p.x,q.x,(height-p.y)/(q.y-p.y))
					first = minf(first,x)
					last = maxf(last,x)
			if first <= last:
				for j in range(maxi(0,ceili(100.*(first-24.6)-0.5)),mini(800,ceili(100.*(last-24.6)-0.5))):
					blocked[j] = 1
		coverage.append(blocked.count(1))
		# Считаем только зазоры между струями, исключаем сухие края.
		var gap := 0
		var previous := -1
		for j in blocked.size():
			if blocked[j] == 1:
				if previous >= 0:
					gap = maxi(gap, j-previous-1)
				previous = j
		gaps.append(gap)
	print("SHEET ",tick," ",coverage," gaps cm ",gaps)
	if tick == 384:
		check(coverage[4] > 400, "Плотный поток под люком")
	if tick == 400 or tick == 416:
		check(coverage[2] > 80 and coverage[2] < 760 and gaps[2] >= 5,
			"На высоте 6,6 м видны струи с просветом от 5 см, шаг %d" % tick)
