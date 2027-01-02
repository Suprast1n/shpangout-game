extends "res://tests/acceptance_skin_form.gd"
## Один и тот же удар в днище. На верфи меняется только толщина листов.
const AT := Vector3(-1.52,.55+.1*.75/1.234375,.75)
const NORMAL := Vector3(0.,-1.,.1/1.234375)
const LESSON := "Излом шпангоута · днище"

func sync_damage() -> Dictionary:
	game._steel_state()
	game.inside.refresh(true)
	game._update_strength()
	return JSON.parse_string(game.ship.crush_report())

func check_flow(count: int, last_water: float) -> void:
	var hits: PackedVector4Array=game.ship.flood_impacts_at(PackedVector4Array())
	var streams:=0
	var flow:=0.
	for point in hits:
		if point.w>0.:
			streams+=1
			flow+=point.w
	var actual: float=(game.ship.flood_volume_m3()-last_water)*120.
	print("Струй ",streams," · расход ",flow," м³/с · по объёму воды ",actual," м³/с")
	check(streams==count and absf(actual-flow)<1.e-8,"Все струи соответствуют притоку в трюм")

func control(file: String, gauge: int, neighbor: int, single := false) -> void:
	var sim=ClassDB.instantiate("ShipSim")
	var second: String=sim.edit_blueprint(file,JSON.stringify({"kind":"sheet","frame":3,"row":10,"material":1,"mm":neighbor}))
	var first: String=sim.edit_blueprint(second,JSON.stringify({"kind":"sheet","frame":2,"row":10,"material":1,"mm":gauge}))
	check(sim.load_design(first) and sim.attach_build() and sim.attach_structure("[]"),"Контрольный корпус")
	var point:=AT if not single else Vector3(-1.5,AT.y,AT.z)
	var start: float=sim.draft()
	sim.queue_impact(500.,10.,point,NORMAL.normalized(),"ice")
	sim.advance_ticks(120)
	if single:
		sim.advance_ticks(480)
		var loss: float=JSON.parse_string(sim.crush_report()).lost_m3
		print("Сухой корпус · потеря ",loss," м³ · прирост осадки ",sim.draft()-start," м")
		check(loss>.1 and loss<.11 and sim.draft()>start+.002,"Осадка растёт из-за вмятины")
	else:
		sim.queue_impact(100.,10.,point,NORMAL.normalized(),"ice")
	sim.advance_ticks(1200-sim.tick())
	var state: Dictionary=JSON.parse_string(sim.crush_report())
	print("Контроль ",gauge," / ",neighbor," мм · вода ",sim.flood_volume_m3()," м³ · ",state)
	if gauge==10:
		check(state.broken==0 and sim.flood_volume_m3()==0.,"Целые опоры, герметичное днище")
	elif neighbor==7:
		check(state.broken==1 and sim.rivet_slits().size()==4 and sim.flood_volume_m3()>.009,"Два разрыва при одинаковых условиях")
	else:
		check(state.broken==1 and state.plates.size()==2 and state.plates[0].opening!=null and state.plates[1].opening==null,"Усиленный сосед выдержал")
	check(JSON.parse_string(sim.replay_verify()).ok,"Повтор контрольного рейса")
	sim.free()

func exercise() -> void:
	tree=get_tree()
	tree.current_scene=null
	tree.root.content_scale_size=Vector2i(1440,900)
	tree.root.size=Vector2i(1440,900)
	var previous=ClassDB.instantiate("ShipSim")
	var prior:=FileAccess.get_file_as_string("res://tests/fixtures/dent-4b3fbb3.json")
	check(previous.load_trial(prior) and previous.state_hash()=="e09ba127d75dd161" and JSON.parse_string(previous.replay_verify()).ok,"Повтор с вмятиной до поправки плавучести")
	previous.free()
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	check(editor.load_preset(LESSON),"Проба шпангоута на верфи")
	var file: String=editor.current_json()
	check(JSON.parse_string(file).name==LESSON,"Самостоятельный редактируемый образец")
	control(file,10,10,true)
	control(file,10,10)
	control(file,6,10)
	control(file,6,7)
	TrialSession.reset()
	if TrialSession.launch(file,false,-1,true,false,false,false,true)!=OK:
		tree.quit(1)
		return
	await tree.scene_changed
	game=tree.current_scene
	game.slipway.start.pressed.emit()
	game.slipway._process(game.slipway.duration)
	game.slipway.effects.stop(true)
	game.process_mode=Node.PROCESS_MODE_DISABLED
	var ship=game.ship
	ship.advance_ticks(8)
	game._update_hud()
	game.strength_panel.visible=true
	for key in ["overview","voyage","helm"]:
		game.voyage_panels.entries[key].hidden=true
	game.voyage_panels._refresh_visibility()
	game._sync_sea_mask()
	game._update_strength()
	lens=tree.root.get_camera_3d()
	lens.near=.025
	var center:=AT+Vector3(.09,.15,0.)
	var camera:=Vector3(.37,.32,-.4)
	var original: String=ship.trial_save()
	var probe=game.ice_probe
	probe.aim.button_pressed=true
	probe.bottom.text_submitted.emit("1")
	probe.bottom.text_submitted.emit("50 0")
	check(probe.aim.button_pressed and not probe.aim.disabled,"Ошибка координат не расходует удар")
	probe.bottom.text_submitted.emit("-1,52 -0,75")
	check(not probe.aim.button_pressed and probe.aim.disabled,"Прицел по днищу через F7")
	ship.advance_ticks(120)
	sync_damage()
	check(ship.skin_damage()[1]>.12 and ship.rib_breaks().is_empty(),"Днище прогнулось, рама ещё держит")
	await photo("loaded",center,camera)
	probe.energy.select(0)
	check(probe.repeat_hit.visible and not probe.repeat_hit.disabled,"Доступен повтор по той же точке")
	probe.repeat_hit.pressed.emit()
	ship.advance_ticks(1)
	var state:=sync_damage()
	print("Излом ",state)
	if state.broken!=1 or state.plates.size()!=2:
		check(false,"После 25 + 5 кДж два соседних листа потеряли опору")
		tree.quit(1)
		return
	check(ship.flood_volume_m3()==0. and state.plates[0].span==3. and state.plates[1].span==3.,"Излом без мгновенного пробоя")
	check(game.skin_form.fractures.size()==1 and probe.report.text.contains("Изломов"),"Излом виден в 3D и F7")
	await photo("broken",center,camera)
	var moments: Array[int]=[]
	var saved: String
	var after_first: String
	var start: int=ship.tick()-1
	for tick in range(2,1081):
		var before: float=ship.flood_volume_m3()
		ship.advance_ticks(1)
		if tick==180 or tick==1080:
			check_flow(1 if tick==180 else 2,before)
		if tick==180:
			sync_damage()
			await photo("first",AT+Vector3(-.78,.09,0.),Vector3(.3,.4,-.54))
		var data: Dictionary=JSON.parse_string(ship.crush_report())
		if moments.size()<2 and data.plates[moments.size()].opening!=null:
			moments.append(tick)
			print("Разрыв ",moments.size()," через ",tick," шагов · вода ",ship.flood_volume_m3()," м³")
			if moments.size()==1:
				check(data.plates[1].opening==null,"Первым потёк лист 6 мм")
				saved=ship.trial_save()
				after_first=ship.state_hash()
	state=sync_damage()
	var water: float=ship.flood_volume_m3()
	print("Через 9 с · вода ",water," м³ · ",state)
	check(moments.size()==2 and moments[0]>1 and moments[1]>moments[0] and water>0.,"Последовательные разрывы")
	check(ship.rivet_slits().size()==4 and ship.side_breach_marks().is_empty(),"Две прорези без повторного пробоя")
	var target:=AT+Vector3(.4,.06,0.)
	var eye:=Vector3(.0,1.02,-1.7)
	await photo("torn",target,eye)
	var end: String=ship.state_hash()
	for plate in state.plates:
		if plate.opening!=null:
			check(ship.order_patch(int(plate.opening),0.,0.),"Заделка разрыва")
	ship.advance_ticks(120)
	sync_damage()
	check(ship.flood_volume_m3()==water and ship.rib_breaks().size()==1,"Пластырь не выправил раму, вода сохранилась")
	check_flow(0,water)
	check(probe.report.text.count("пластырь")==2,"Обе заделки видны в F7")
	await photo("patched",target,eye)
	check(JSON.parse_string(ship.replay_verify()).ok,"Повтор с ремонтом")
	check(ship.load_trial(saved) and ship.state_hash()==after_first,"Сохранение между разрывами")
	ship.advance_ticks(start+1080-ship.tick())
	check(ship.state_hash()==end,"Второй разрыв после загрузки на том же шаге")
	check(ship.load_trial(original),"Перезапуск до аварии")
	sync_damage()
	check(game.skin_form.fractures.is_empty() and ship.rivet_slits().is_empty(),"Возврат к целому набору")
	game.queue_free()
	await tree.process_frame
	await tree.process_frame
	print("RIB LOSS PASS ",ok)
	tree.quit(0 if ok else 1)
