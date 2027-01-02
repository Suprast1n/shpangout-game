extends "res://tests/acceptance_shell_storage.gd"
## Один и тот же лист и удар при разных начальных условиях.
const CLOSED := "Подпор воды · закрытый трюм"
const LAUNCH := "Рейс с водой в трюме…"

# Сумма объёмов под треугольниками листа на сетке контакта при обходе.
func wall_volume(surface: Dictionary) -> float:
	var body:=StaticBody3D.new()
	game.wall_skin.add_child(body)
	var contact:=preload("res://scripts/wall_contact.gd").new()
	contact.setup(body,surface.root.get_child(0),surface.layout,[])
	contact.update(surface.data)
	var vertices:=contact.shape.get_faces()
	var volume:=0.
	for i in range(0,vertices.size(),3):
		var a:=vertices[i]
		var b:=vertices[i+1]
		var c:=vertices[i+2]
		volume+=absf((b-a).cross(c-a).z)*(a.z+b.z+c.z)/6.
	body.queue_free()
	return volume

func trial_result(sim, title: String) -> Array:
	var plate: PackedFloat64Array=sim.panel_sample(0)
	var report: Dictionary=JSON.parse_string(sim.crush_report())
	var pin: PackedFloat64Array=sim.rivet_detail(40)
	var d: float=sim.skin_damage()[1]
	var load: float=report.get("lock_pa",0.)
	print(title," · прогиб ",d," м · подпор ",load," Па · стенка ",plate[0]," Па, ",plate[3]," м · крепёж ",pin," · вода ",sim.flood_volume_m3())
	return [d,load,plate[0],plate[3],pin[1]]

func reference() -> void:
	var sim=ClassDB.instantiate("ShipSim")
	var saved:=FileAccess.get_file_as_string("res://tests/fixtures/hold-dd9d64d.json")
	check(sim.load_trial(saved) and sim.state_hash()=="c7456a9fbf713fd8" and JSON.parse_string(sim.replay_verify()).ok,"Повтор до ввода подпора")
	var old:=trial_result(sim,"dd9d64d · полный")
	var file: String=JSON.parse_string(saved).recipe.blueprint_json
	for v in [0.,10.,-1.]:
		check(sim.load_design(file) and sim.attach_build() and sim.attach_structure("[]"),"Сборка")
		check(not sim.start_hold_water(-1,0.,true) and not sim.start_hold_water(0,1000.,false),"Проверка границ")
		check(sim.start_hold_water(0,v,v<0.),"Начальный запас")
		var total: float=sim.flood_volume_m3()
		check(sim.queue_impact(500.,10.,POINT,NORMAL.normalized(),"ice"),"Удар 25 кДж")
		sim.advance_ticks(1)
		var r:=trial_result(sim,"Новый · "+("полный" if v<0. else str(v)+" м³"))
		check(sim.flood_volume_m3()==total and absf(sim.flood_balance()[5])<1.e-10,"Вода осталась в трюме")
		check(not sim.start_hold_water(0,1.,false),"Начальные условия нельзя менять в пути")
		if v>=0.:
			check(r[0]==old[0] and r[1]==0.,"Свободного объёма достаточно")
		else:
			check(r[0]<old[0] and r[1]>0.,"Уменьшение остаточного прогиба")
			check(absf(r[2]-old[2]+r[1])<1.e-6 and absf(r[3])>absf(old[3]),"Перепад и отклик стенки")
			check(r[4]>old[4],"Дополнительная нагрузка на крепёж")
		check(JSON.parse_string(sim.replay_verify()).ok,"Побитовый повтор")
	sim.free()

func exercise() -> void:
	tree=get_tree()
	tree.current_scene=null
	tree.root.content_scale_size=Vector2i(1440,900)
	tree.root.size=Vector2i(1440,900)
	TrialSession.reset()
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not choose(editor,CLOSED):
		check(false,"Образец в меню «Создать»")
		tree.quit(1)
		return
	for dialog in editor.get_children():
		if dialog is ConfirmationDialog and dialog.visible:
			dialog.confirmed.emit()
			dialog.hide()
			break
	var file: String=editor.current_json()
	var design: Dictionary=JSON.parse_string(file)
	check(design.parts.size()==1 and design.fit_walls and design.decks.size()==1,"Редактируемые палуба и подогнанная переборка")
	reference()
	if not choose(editor,LAUNCH) or not editor.has_node("HoldTrial"):
		check(false,"Диалог запуска рейса")
		tree.quit(1)
		return
	var initial=editor.get_node("HoldTrial")
	check(initial.room.item_count==2 and initial.full.button_pressed,"Без открытых участков палубы")
	initial.full.button_pressed=false
	initial.amount.value=10.
	initial.canceled.emit()
	initial.hide()
	await tree.process_frame
	check(TrialSession.initial_water.is_empty() and editor.current_json()==file,"Отмена пробы сохраняет проект")
	choose(editor,LAUNCH)
	initial=editor.get_node("HoldTrial")
	if not capture.is_empty():
		for i in 4:
			await RenderingServer.frame_post_draw
		tree.root.get_texture().get_image().save_png(capture.path_join("lock-dialog.png"))
	check(initial.size.y<600 and initial.get_ok_button().visible,"Кнопки запуска помещаются в окне")
	initial.confirmed.emit()
	if not TrialSession.free_sail or TrialSession.initial_water.is_empty():
		check(false,"Начальные условия рейса")
		tree.quit(1)
		return
	await tree.scene_changed
	game=tree.current_scene
	game.slipway.start.pressed.emit()
	game.slipway._process(game.slipway.duration)
	game.slipway.effects.stop(true)
	game.process_mode=Node.PROCESS_MODE_DISABLED
	var ship=game.ship
	var total: float=ship.flood_volume_m3()
	check(absf(total-62.3690390073529)<1.e-8,"Точный объём трюма")
	game.strength_panel.visible=true
	for key in ["overview","voyage","helm"]:
		game.voyage_panels.entries[key].hidden=true
	game.voyage_panels._refresh_visibility()
	game._sync_sea_mask()
	update_view()
	lens=tree.root.get_camera_3d()
	lens.near=.025
	var target:=POINT+Vector3(.32,.23,0.)
	var eye:=Vector3(.68,.48,-1.08)
	check(game.hull.get_node("LoftMembers").walls.mesh!=null and not game.onboard.deck_model.meshes.is_empty(),"Отрисованы переборка и палуба")
	var start: String=ship.trial_save()
	var probe=game.ice_probe
	probe.energy.select(1)
	probe.aim.button_pressed=true
	probe.bottom.text_submitted.emit("-1,50 -0,75")
	ship.advance_ticks(1)
	update_view()
	var result:=trial_result(ship,"Свободный рейс")
	game.wall_skin.refresh(12)
	if game.wall_skin.sheets.size()!=1:
		check(false,"Подрезанный лист подключён к отображению прогиба")
		tree.quit(1)
		return
	var surface=game.wall_skin.sheets[0]
	var center:=Vector2i(surface.image.get_width()/2,surface.image.get_height()/2)
	var bow: float=surface.image.get_pixelv(center).r
	print("Прогиб в текстуре листа · ",bow," м")
	check(bow>0. and absf(bow+result[3])<1.e-6,"Лист сместился в сухой трюм на рассчитанную стрелу")
	check(surface.image.get_pixel(center.x,0).r==0. and surface.image.get_pixel(0,center.y).r==0.,"Кромки закреплены")
	var actual:=wall_volume(surface)
	var expected_volume:=5.*2.49*8./15.*bow
	print("Объём прогиба стенки · в 3D ",actual," м³ · по расчёту ",expected_volume," м³")
	check(absf(actual-expected_volume)<.015*expected_volume,"Объём прогиба на сетке обхода")
	check(result[1]>0. and probe.report.text.contains("Подпор воды"),"Замер F7")
	check(absf(ship.flood_volume_m3()-total)<1.e-8,"Водный баланс в рейсе")
	await photo("lock-impact",target,eye)
	await photo("lock-wall",Vector3(0.,1.55,.18),Vector3(3.12,.23,-1.87))
	var saved: String=ship.trial_save()
	# Тот же рейс с прежним решателем. Сохраняем полную точность исходной ленты.
	var control=ClassDB.instantiate("ShipSim")
	var legacy:=start.replace(',"water_lock":true','')
	if legacy==start or not control.load_trial(legacy):
		check(false,"Контроль до удара · "+control.last_error())
		control.free()
		tree.quit(1)
		return
	var point: Array=probe._last_point
	check(control.queue_impact(500.,10.,point[0],point[1],"ice"),"Тот же удар в контрольном рейсе")
	control.advance_ticks(1)
	var previous:=trial_result(control,"Та же палуба без подпора")
	check(previous[1]==0. and previous[0]>result[0] and absf(previous[2]-result[2]-result[1])<1.e-6,"Одинаковая посадка до удара")
	control.free()
	ship.advance_ticks(60)
	var expected: String=ship.state_hash()
	check(JSON.parse_string(ship.replay_verify()).ok,"Повтор рейса")
	check(ship.load_trial(saved),"Загрузка после удара")
	ship.advance_ticks(60)
	check(ship.state_hash()==expected,"Тот же результат при продолжении рейса")
	game.queue_free()
	await tree.process_frame
	await tree.process_frame
	print("WATER LOCK PASS ",ok)
	tree.quit(0 if ok else 1)
