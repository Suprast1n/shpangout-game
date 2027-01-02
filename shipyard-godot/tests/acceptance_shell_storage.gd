extends "res://tests/acceptance_skin_form.gd"
## Вместимость трюма при смятии днища. Вода приходит только до заделки.
const POINT := Vector3(-1.5,.55+.1*.75/1.234375,.75)
const SAMPLE := "Смятие днища · два трюма"
const NORMAL := Vector3(0.,-1.,.1/1.234375)

func level(ship) -> float:
	return JSON.parse_string(ship.flooding_report()).compartments[0].level_m

func compare(file: String) -> void:
	var sim=ClassDB.instantiate("ShipSim")
	var saved:=FileAccess.get_file_as_string("res://tests/fixtures/hold-1eb9863.json")
	check(sim.load_trial(saved) and sim.state_hash()=="c78471fe3654345a" and JSON.parse_string(sim.replay_verify()).ok,"Старый повтор с водой и ударом")
	var old:=level(sim)
	check(not JSON.parse_string(sim.crush_report()).has("capacity_loss_m3"),"Старый режим вместимости")
	# Сохраняем исходную сеть со старта записи, включая ровно 10 м³ воды.
	var tank: String=JSON.parse_string(saved).recipe.flooding_json
	check(sim.load_design(file) and sim.attach_build() and sim.attach_structure("[]") and sim.attach_flooding(tank),"Идентичный трюм")
	var start:=level(sim)
	check(sim.queue_impact(500.,10.,POINT,NORMAL.normalized(),"ice"),"Удар в днище")
	sim.advance_ticks(120)
	var data: Dictionary=JSON.parse_string(sim.crush_report())
	print("10 м³ · до ",start," м · старый ",old," м · новый ",level(sim)," м · ",data)
	check(absf(start-old)<1.e-9 and level(sim)>old+.002,"Раньше уровень не менялся")
	check(absf(level(sim)-start-data.level_rise_m)<1.e-9,"Рост уровня соответствует показанию F7")
	# Независимая квадратура по 480² малым треугольникам на грань,
	# отсечённым на отметке 0,7748244 м. Выше уровня остаётся часть скулы.
	var area:=12.*3.7445575
	check(absf(data.level_rise_m*area-.10240966)<2.e-5,"Отсечённый по воде объём вмятины")
	check(absf(data.capacity_loss_m3-.10274545)<1.e-6 and sim.flood_volume_m3()==10.,"При смятии не появилась вода")
	check(JSON.parse_string(sim.replay_verify()).ok,"Повтор с изменённой вместимостью")
	var full:=tank.replace('"water":10.0,','"water":20.0,')
	check(sim.load_design(file) and sim.attach_build() and sim.attach_structure("[]") and sim.attach_flooding(full),"Загрузка воды до полного покрытия вмятины")
	start=level(sim)
	sim.queue_impact(500.,10.,POINT,NORMAL.normalized(),"ice")
	sim.advance_ticks(1)
	data=JSON.parse_string(sim.crush_report())
	print("20 м³ · подъём ",level(sim)-start," м")
	check(sim.flood_volume_m3()==20. and absf(level(sim)-start-data.capacity_loss_m3/area)<1.e-9,"Весь прогиб ниже уровня воды")
	sim.free()

func update_view() -> void:
	game._steel_state()
	game.inside.refresh(true)
	game._update_strength()

# Пересекаем плоскость верхней грани меша вертикалью посередине
# кормового трюма в координатах корпуса. Одна и та же точка в обоих опытах.
func local_height() -> float:
	var edges: Array=JSON.parse_string(game.ship.flooding_report()).compartments[0].transverse_z_m
	return .5*(edges[0]+edges[1])

func visible_height() -> float:
	var mesh: ArrayMesh=game.inside.mesh
	if not mesh:
		return -1.
	var arrays:=mesh.surface_get_arrays(0)
	var xyz: PackedVector3Array=arrays[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array=arrays[Mesh.ARRAY_TEX_UV]
	for i in range(0,xyz.size(),3):
		if uv[i].y!=1.:
			continue
		var a:=xyz[i]
		var b:=xyz[i+1]
		var c:=xyz[i+2]
		var point=Geometry3D.ray_intersects_triangle(Vector3(-3.,4.,0.),Vector3.DOWN,a,b,c)
		if point!=null:
			return point.y
	return -1.

func choose(editor, title: String) -> bool:
	for item in editor.find_child("EditorBar",true,false).get_children():
		if not item is MenuButton or not item.is_visible_in_tree():
			continue
		var popup: PopupMenu=item.get_popup()
		for i in popup.item_count:
			if popup.get_item_text(i)==title and not popup.is_item_disabled(i):
				popup.id_pressed.emit(popup.get_item_id(i))
				return true
	return false

func exercise() -> void:
	tree=get_tree()
	tree.current_scene=null
	tree.root.content_scale_size=Vector2i(1440,900)
	tree.root.size=Vector2i(1440,900)
	var file:=FileAccess.get_file_as_string("res://blueprints/rivet_seam.json")
	compare(file)
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not choose(editor,SAMPLE):
		check(false,"Образец в меню «Создать»")
		tree.quit(1)
		return
	for dialog in editor.get_children():
		if dialog is ConfirmationDialog and dialog.visible:
			dialog.confirmed.emit()
			dialog.hide()
			break
	file=editor.current_json()
	var hull: Dictionary=JSON.parse_string(file)
	if hull.name!=SAMPLE or hull.get("parts",[]).size()!=1 or hull.parts[0].kind!="wall":
		check(false,"Редактируемая стенка")
		tree.quit(1)
		return
	TrialSession.reset()
	if not choose(editor,"Свободный выход с верфи…") or not TrialSession.free_sail:
		check(false,"Выход в свободный рейс через меню «Проект»")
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
	game.dcc.visible=true
	game._update_hud()
	var plan=game.flood_plan
	plan.selected=0
	plan.area.value=600
	game._update_hud()
	var hole: int=ship.opening_count()
	plan.leak.pressed.emit()
	if ship.opening_count()!=hole+1:
		check(false,"Пробоина с плана F4")
		tree.quit(1)
		return
	var seal: Button
	for row in game._open_rows:
		if row.index==hole:
			seal=row.button
	if not seal or seal.text!="Заделать" or seal.disabled:
		check(false,"Полная заделка в F4")
		tree.quit(1)
		return
	seal.pressed.emit()
	ship.advance_ticks(7320)
	game.dcc.visible=false
	var water: float=ship.flood_volume_m3()
	var before:=level(ship)
	var intact: String=ship.trial_save()
	print("Рейс · ",ship.tick()," шагов · вода ",water," м³ · уровень ",before," м")
	check(water>1. and ship.opening_sample(hole)[1]==0.,"Трюм частично затоплен, течь остановлена")
	# Сравниваем в один и тот же момент, включая фазу качки.
	ship.advance_ticks(1)
	var reference: PackedFloat64Array=ship.panel_sample(0)
	if reference.size()<11:
		check(false,"Нагрузка на поперечную переборку доступна")
		tree.quit(1)
		return
	var ref_level:=level(ship)
	game._update_hud()
	game.strength_panel.visible=true
	for key in ["overview","voyage","helm"]:
		game.voyage_panels.entries[key].hidden=true
	game.voyage_panels._refresh_visibility()
	game._sync_sea_mask()
	game.inside.show_onboard(true)
	update_view()
	lens=tree.root.get_camera_3d()
	lens.near=.025
	var target:=POINT+Vector3(.32,.23,0.)
	var eye:=Vector3(.68,.48,-1.08)
	var ref_mesh:=visible_height()
	var ref_local:=local_height()
	await photo("hold-before",target,eye)
	check(ship.load_trial(intact),"Возврат перед ударом")
	update_view()
	var probe=game.ice_probe
	probe.energy.select(1)
	probe.aim.button_pressed=true
	probe.bottom.text_submitted.emit("-1,50 -0,75")
	ship.advance_ticks(1)
	update_view()
	var data: Dictionary=JSON.parse_string(ship.crush_report())
	var panel: PackedFloat64Array=ship.panel_sample(0)
	var rise:=level(ship)-ref_level
	var mesh_level:=visible_height()
	print("Меш · ",ref_mesh," → ",mesh_level," м · подъём ",mesh_level-ref_mesh," м")
	var local:=local_height()
	print("Местный расчёт · ",ref_local," → ",local," м")
	check(ref_mesh>.55 and mesh_level>ref_mesh and absf(ref_mesh-ref_local)<1.e-5 and absf(mesh_level-local)<1.e-5,"Видимая вода соответствует местному расчёту с учётом наклона")
	print("Переборка · контроль ",reference," · удар ",panel)
	check(absf(panel[0])>absf(reference[0]) and absf(panel[3])>absf(reference[3]),"Растут перепад и прогиб стенки")
	check(minf(panel[9],panel[10])==0. and probe.panel_load.visible,"Соседний трюм сухой, замер в F7")
	print("Рейс · подъём ",rise," м · ",data," · баланс ",ship.flood_balance())
	check(data.broken==0 and data.plates.is_empty(),"Пробоя и излома нет")
	check(rise>.002 and absf(rise-data.level_rise_m)<1.e-5 and probe.report.text.contains("Подъём воды"),"Вытеснение через F7")
	check(ship.flood_volume_m3()==water and absf(ship.flood_balance()[5])<1.e-10,"Вода сохранилась на шаге удара")
	var shifts: PackedFloat64Array=ship.wall_volume_shifts()
	check(shifts.size()==2 and absf(shifts[0]+shifts[1]+data.capacity_loss_m3)<1.e-9,"Потеря объёма учтена однократно")
	await photo("hold-after",target,eye)
	var dented: String=ship.trial_save()
	ship.advance_ticks(240)
	var ending: String=ship.state_hash()
	check(ship.flood_volume_m3()==water and absf(level(ship)-ref_level-rise)<1.e-5,"Две секунды без потери воды")
	check(JSON.parse_string(ship.replay_verify()).ok,"Повтор рейса")
	check(ship.load_trial(dented),"Загрузка после смятия")
	ship.advance_ticks(240)
	check(ship.state_hash()==ending,"Загрузка и продолжение побитово совпали")
	check(ship.load_trial(intact) and absf(level(ship)-before)<1.e-9 and JSON.parse_string(ship.crush_report()).capacity_loss_m3==0.,"Загрузка до удара возвращает исходный трюм")
	game.queue_free()
	await tree.process_frame
	await tree.process_frame
	print("SHELL STORAGE PASS ",ok)
	tree.quit(0 if ok else 1)
