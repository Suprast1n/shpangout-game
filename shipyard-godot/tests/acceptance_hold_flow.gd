extends "res://tests/acceptance_cargo_breach.gd"
## Растекание в настоящем рейсе, ввод от одной боковой пробоины.
func run_case() -> void:
	ship.advance_ticks(120)
	trial._process(0.)
	trial._set_weather(18.,90.,42)
	if not directory.is_empty():
		await film()
		get_tree().quit(0 if ok else 1)
		return
	var snapshot := ""
	var last_hash := ""
	var residual := 0.
	for tick in range(241,901):
		ship.advance_ticks(1)
		var balance: PackedFloat64Array = ship.flood_balance()
		residual=maxf(residual,absf(balance[5]))
		if tick not in [255,315,385,465,585,900]:
			continue
		var report: Dictionary = JSON.parse_string(ship.flooding_report())
		var liters := []
		for i in [382,332,287,237,187,137]:
			liters.append(1000.*report.compartments[i].water_m3)
		var u: Array = report.compartments[382].current_m_s
		print("FLOW ",tick," ",liters," total ",ship.flood_volume_m3()*1000.," u ",u," heel ",rad_to_deg(ship.rotation.x)," hash ",ship.state_hash())
		check(liters[5]==0.,"Удалённый участок №138 сухой")
		if tick==315:
			check(liters[0]>25. and liters[1]==0. and u[1]>0.,"Вода и импульс локальны")
		if tick==465:
			check(u[1]>0. and rad_to_deg(ship.rotation.x)>3.,"Вода продолжает двигаться по инерции")
		if tick==585:
			check(u[1]<0.,"Течение развернулось")
			snapshot=ship.trial_save()
		if tick==900:
			last_hash=ship.state_hash()
	print("FLOW MAX RESIDUAL ",residual)
	check(residual<1e-9,"Баланс каждого шага")
	check(not snapshot.is_empty() and ship.load_trial(snapshot),"Загрузка текущего рейса")
	ship.advance_ticks(315)
	check(ship.state_hash()==last_hash,"Совпадение после продолжения сохранённого рейса")
	var replay: Dictionary=JSON.parse_string(ship.replay_verify())
	check(replay.ok and replay.ticks_compared==900,"Покадровый повтор")
	var legacy := OS.get_environment("FLOW_LEGACY")
	if not legacy.is_empty():
		check(ship.load_trial(FileAccess.get_file_as_string(legacy)) and ship.state_hash()=="48e1d4d8d12432f4","Рейс 64da65b на шаге 585")
	get_tree().quit(0 if ok else 1)

func film() -> void:
	camera.make_current()
	camera.position=Vector3(5.7,6.52,5.25)
	camera.fov=65.
	var frame:=0
	for tick in range(240,841,8):
		ship.advance_ticks(tick-ship.tick())
		trial._process(0.)
		camera.look_at(trial.hull.to_global(Vector3(5.,4.89,7.36)),Vector3.UP)
		trial.inside.refresh(true)
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var img=get_viewport().get_texture().get_image()
		check(img.save_png(directory.path_join("deck-%03d.png"%frame))==OK,"Кадр %d"%tick)
		frame+=1
