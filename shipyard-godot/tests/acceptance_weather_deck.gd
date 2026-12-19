extends Node
## Один корпус и один гребень, разница только в положении палубного люка.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("WEATHER DECK: ", label, ": ", value)
	ok = ok and value

func _frame() -> Image:
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	return get_viewport().get_texture().get_image()

const DESIGN := "res://tests/fixtures/weather_deck.json"

func _spectral() -> void:
	var tree := get_tree()
	# Оставляем тот же настил, но загружаем катер балластом до осадки 2.53 м.
	# Вставка готового блока сохраняет целочисленные сантиметры исходного JSON.
	var data := FileAccess.get_file_as_string(DESIGN).replace('"blocks": [', '''"blocks": [
		{"id":204,"kind":"solid","at":[-420,-55,95],"size":[840,110,103],"axes":[1,2,3],
		 "material":"steel","colors":["464a4d","464a4d","464a4d","464a4d","464a4d","464a4d"],
		 "glow":[false,false,false,false,false,false],"name":"Балласт","limit":90.0,"active":false},''')
	TrialSession.launch(data)
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var graph: Dictionary=JSON.parse_string(ship.flooding_report())
	var gates: Array=graph.get("openings",[]).filter(func(o): return o.kind=="hatch")
	check(not gates.is_empty() and ship.draft()>2.4 and ship.flood_volume_m3()==0.,
		"катер с балластом начинает испытание сухим")
	if gates.is_empty():
		return
	var before: String=ship.trial_save()
	var results: Array[Vector2] = []
	for open in [false,true]:
		if open:
			check(ship.load_trial(before), "тот же катер с балластом")
			for o in gates:
				ship.order_opening(int(o.index),true,0.0)
		trial._set_weather(24.,90.,23)
		var peak:=0.0
		for i in 550:
			ship.advance_ticks(8)
			peak=maxf(peak,ship.deck_water_m3())
		results.append(Vector2(peak,ship.flood_volume_m3()-ship.deck_water_m3()))
	print("WEATHER DECK: спектр, максимум на палубе %.4f м³; под палубой %.4f / %.4f м³"
		% [results[0].x,results[0].y,results[1].y])
	check(results[0].x>0.05 and absf(results[0].y)<1e-8 and results[1].y>0.03,
		"в обычном боковом шторме палубу заливает, закрытый люк держит")

func exercise() -> void:
	var tree := get_tree()
	tree.current_scene=null
	TrialSession.launch(FileAccess.get_file_as_string(DESIGN))
	await tree.scene_changed
	var trial=tree.current_scene
	if not is_instance_valid(trial) or not "ship" in trial:
		printerr(TrialSession.notice)
		tree.quit(1)
		return
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var graph: Dictionary=JSON.parse_string(ship.flooding_report())
	if not graph.has("openings"):
		printerr("WEATHER DECK: ", ship.last_error(), " / ", TrialSession.notice)
		tree.quit(1)
		return
	var gates: Array=graph.openings.filter(func(o): return o.kind=="hatch")
	check(not gates.is_empty() and gates.all(func(o): return o.a>=0 and o.b>=0 and not o.open),
		"палубный люк соединяет две реальные ячейки")
	if gates.is_empty():
		tree.quit(1)
		return
	ship.advance_ticks(120)
	check(ship.deck_water_m3()==0.0 and ship.flood_volume_m3()==0.0, "в штиль сухо")
	var start: String=ship.trial_save()
	# Гребень около носовой кромки, первым намокает настил.
	ship.set_wave(3.8, 13.0, -TAU*3.6/13.0)
	trial._sync_ocean()
	var wet_tick := -1
	for tick in range(1,181):
		ship.advance_ticks(1)
		if ship.deck_water_m3()>0.06 and tick>=34:
			wet_tick=tick
			break
	check(wet_tick>0, "гребень перелился через кромку")
	if wet_tick<0:
		tree.quit(1)
		return
	var deck: float=ship.deck_water_m3()
	check(absf(ship.flood_volume_m3()-deck)<1e-8, "при закрытом люке вода осталась на палубе")
	trial._sync_sea_mask()
	trial.inside.refresh(true)
	check(trial.inside.visible and trial.inside.mesh!=null, "геометрия в обычном режиме без рентгена")
	if DisplayServer.get_name()!="headless":
		trial.set_process(false)
		var cam: Camera3D=trial.get_node("Camera")
		cam.set_process(false)
		cam.global_position=trial.hull.to_global(Vector3(2.9,8.0,3.8))
		cam.look_at(trial.hull.to_global(Vector3(2.5,3.13,0.0)))
		cam.make_current()
		trial.get_node("HUD").hide()
		var wet:=await _frame()
		trial.inside.hide()
		var dry:=await _frame()
		trial.inside.show()
		var changed := 0
		for y in range(0,wet.get_height(),2):
			for x in range(0,wet.get_width(),2):
				var a:=wet.get_pixel(x,y)
				var b:=dry.get_pixel(x,y)
				if absf(a.r-b.r)+absf(a.g-b.g)+absf(a.b-b.b)>0.20:
					changed+=1
		check(changed>25, "видны вода и пена за пределами маски корпуса")
	ship.advance_ticks(135)
	var blocked: float=ship.flood_volume_m3()-ship.deck_water_m3()
	ship.set_calm()
	ship.advance_ticks(1200)
	check(ship.deck_water_m3()<0.03*deck, "после гребня вода стекает обратно")
	check(ship.load_trial(start), "возврат к одному и тому же исходному состоянию")
	for o in gates:
		check(ship.order_opening(int(o.index),true,0.0), "открытие существующего люка")
	ship.set_wave(3.8, 13.0, -TAU*3.6/13.0)
	ship.advance_ticks(wet_tick+135)
	var passed: float=ship.flood_volume_m3()-ship.deck_water_m3()
	print("WEATHER DECK: настил %.5f м³; под палубой: %.5f / %.5f м³" % [deck,blocked,passed])
	check(absf(blocked)<1e-8 and passed>0.005, "тот же гребень прошёл внутрь через открытый люк")
	var state: String=ship.state_hash()
	var saved: String=ship.trial_save()
	check(ship.load_trial(saved) and ship.state_hash()==state and JSON.parse_string(ship.replay_verify()).ok,
		"сохранение и воспроизведение не меняют результат")
	await _spectral()
	print("ACCEPTANCE WEATHER DECK: ", "PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
