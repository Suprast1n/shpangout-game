extends "res://tests/acceptance_water_lock.gd"
## Два спуска с верфи. Отличается только крепление нижнего края листа.
const CASCADE_SAMPLE := "Клёпка · два трюма"
var first_hit: Array=[]
var trace: FileAccess

func exercise() -> void:
	tree=get_tree()
	tree.current_scene=null
	tree.root.content_scale_size=Vector2i(1440,900)
	tree.root.size=Vector2i(1440,900)
	if not capture.is_empty():
		trace=FileAccess.open(capture.path_join("seam.csv"),FileAccess.WRITE)
		if trace:
			trace.store_csv_line(["rows","tick","time_s","lost","lock_pa","area_m2","to_bow_m3_s","bow_m3","external_m3"])
	for rows in [1,2]:
		await voyage(rows)
		if not ok:
			break
	if trace:
		trace.close()
	print("SEAM CASCADE PASS ",ok)
	tree.quit(0 if ok else 1)

func voyage(rows: int) -> void:
	TrialSession.reset()
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not choose(editor,CASCADE_SAMPLE):
		check(false,"Нет образца в меню")
		return
	for dialog in editor.get_children():
		if dialog is ConfirmationDialog and dialog.visible:
			dialog.confirmed.emit()
			dialog.hide()
			break
	await tree.process_frame
	var file: String=editor.current_json()
	var yard=editor.yard
	if not yard.fields.has("wall_seam"):
		check(false,"Выбор соединения на странице переборки")
		return
	check(yard.fields.wall_seam.selected==1,"Исходный шов в один ряд")
	if rows==2:
		yard.fields.wall_seam.item_selected.emit(2)
		await tree.process_frame
		var reinforced: String=editor.current_json()
		check(JSON.parse_string(reinforced).parts[0].seam_rows==2,"Тип шва в чертеже")
		check(editor.undo() and editor.current_json()==file,"Отмена усиления")
		check(editor.redo() and editor.current_json()==reinforced,"Повтор усиления")
		check(editor.load_json(reinforced),"Открытие чертежа с двумя рядами")
	if not choose(editor,LAUNCH) or not editor.has_node("HoldTrial"):
		check(false,"Диалог запуска рейса")
		return
	editor.get_node("HoldTrial").confirmed.emit()
	await tree.scene_changed
	game=tree.current_scene
	game.slipway.start.pressed.emit()
	game.slipway._process(game.slipway.duration)
	game.slipway.effects.stop(true)
	if game.ship.process_mode!=Node.PROCESS_MODE_DISABLED:
		game._toggle_pause()
	game.process_mode=Node.PROCESS_MODE_DISABLED
	var ship=game.ship
	var total: float=ship.flood_volume_m3()
	check(absf(total-62.3690390073529)<1.e-8,"Точный объём трюма")
	game.strength_panel.visible=true
	for key in ["overview","voyage","helm"]:
		game.voyage_panels.entries[key].hidden=true
	game.voyage_panels._refresh_visibility()
	game._sync_sea_mask()
	game.inside.show_onboard(true)
	update_view()
	lens=tree.root.get_camera_3d()
	lens.near=.012
	var probe=game.ice_probe
	probe.energy.select(1)
	probe.aim.button_pressed=true
	probe.bottom.text_submitted.emit("-1,50 -0,75")
	var lost:=0
	var saved:=""
	var at:=0
	var moved:=0.
	var changes:=0
	var peak:=0.
	var external:=0.
	var first:=0.
	for tick in range(1,121):
		if tick<=7:
			check(probe.step_button.visible,"Пошаговое испытание на паузе")
			probe.step_button.pressed.emit()
			check(ship.tick()==tick and ship.process_mode==Node.PROCESS_MODE_DISABLED,"Кнопка продвинула рейс на один шаг")
		else:
			ship.advance_ticks(1)
		var pins: PackedFloat64Array=ship.panel_rivets(0)
		if pins.size()!=33 or pins[0]!=rows:
			check(false,"25 колонок на пяти метрах")
			return
		var wall: PackedFloat64Array=ship.panel_sample(0)
		var state: Dictionary=JSON.parse_string(ship.crush_report())
		var pressure: float=state.get("lock_pa",0.)
		peak=maxf(peak,pressure)
		moved+=absf(pins[7])/120.
		if tick==1:
			var hit: Array=[ship.skin_damage()[1],pressure,wall[0],wall[3],probe._last_point]
			if rows==1:
				first_hit=hit
			else:
				check(first_hit==hit,"Один и тот же удар, прогиб и начальный перепад")
			check(pins[2]==0 and pins[6]==0. and pins[7]==0.,"Без разрыва нет течи")
		var changed:=int(pins[2])!=lost
		if changed or tick in [1,30,60,120]:
			print("Ряды ",rows," · шаг ",tick," · потеря ",pins[2]," · пик Н ",pins[3]," · щель см² ",pins[6]*10000.," · л/с ",pins[7]*1000.," · Па ",pressure," · принято л ",minf(wall[9],wall[10])*1000.)
		if changed:
			changes+=1
			check(pins[2]>lost and pins[6]>0.,"Необратимый срыв и раскрытие")
			lost=int(pins[2])
			if changes==1:
				first=pressure
				check(lost<25 and absf(pins[7])>0.,"Частичный отрыв и первый расход")
		if tick==1 or (changed and changes==1) or (tick==30 and rows==2) or tick==120:
			update_view()
			game.wall_skin.refresh(12)
			if tick==1 or (changed and changes==1) or rows==2:
				check_jet(lost)
			var sheet=game.wall_skin.sheets[0]
			check(sheet.layout.heads.multimesh.visible_instance_count==rows*25-lost,"Видимые стержни совпадают с целыми")
			if changed and changes==1:
				var tex: Image=sheet.image
				check(absf(tex.get_pixel(tex.get_width()/2,0).g-pins[5])<1.e-7,"Просвет на месте срыва")
				check(tex.get_pixel(tex.get_width()/4,0).g==0.,"Целая кромка остаётся прижатой")
			check(probe.panel_load.text.contains("Сорвано заклёпок"),"Индикация F7")
			game.repairs.sync(ship)
			check(game.repairs.info.text.contains("сорвано %d из %d"%[lost,25*rows]),"Выбранный шов в F4")
			if tick!=120 and tick!=1:
				saved=ship.trial_save()
				at=tick
			if rows==1 or tick==120:
				await photo("row-%d-%d"%[rows,tick],Vector3(0.,.63,0.),Vector3(.80,.17,-.28))
		var balance: PackedFloat64Array=ship.flood_balance()
		external+=balance[1]-balance[2]-balance[3]
		if trace:
			trace.store_csv_line([str(rows),str(tick),str(tick/120.),str(lost),str(pressure),str(pins[6]),str(-pins[7]),str(wall[9]),str(external)])
		if tick==120:
			print("Запас ",ship.flood_volume_m3()," · в трюмах ",wall[9]+wall[10]," · внешний обмен ",external," · шаг ",balance)
		check(absf(ship.flood_volume_m3()-total-external)<1.e-8 and absf(balance[5])<1.e-8,"Баланс рейса")
		check(absf(wall[9]+wall[10]-total)<1.e-8,"Замкнутые трюмы")
		check(absf(minf(wall[9],wall[10])-moved)<1.e-8,"Объём соседнего трюма равен интегралу расхода")
		if tick==120:
			if rows==1:
				check(changes>=2 and first>pressure and moved>0.,"Нарастающий разрыв, сброс и переток")
			else:
				check(lost==0 and moved==0. and pressure>0.,"Два ряда удержали нагрузку")
	check(peak>70000. and not saved.is_empty(),"Есть подпор и сохранение")
	var expected: String=ship.state_hash()
	check(JSON.parse_string(ship.replay_verify()).ok,"Повтор рейса")
	if not saved.is_empty():
		check(ship.load_trial(saved),"Загрузка в ходе испытания")
		ship.advance_ticks(120-at)
		check(ship.state_hash()==expected,"Крепёж и переток после загрузки")


# Поперечная течь имеет UV.y от 32 до 33. На первом разрыве в опыте
# свободны только три центральные колонки, от −0,30 до +0,30 м.
func check_jet(lost: int) -> void:
	var mesh: Mesh=game.inside.mesh
	if not mesh:
		check(false,"Вид воды из трюма")
		return
	var surface:=mesh.surface_get_arrays(0)
	var pts: PackedVector3Array=surface[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array=surface[Mesh.ARRAY_TEX_UV]
	var extent:=0.
	var reach:=0.
	var height:=0.
	for i in uv.size():
		if uv[i].y<32. or uv[i].y>33.:
			continue
		reach=maxf(reach,pts[i].x)
		if uv[i].x<1.e-7:
			extent=maxf(extent,absf(pts[i].z))
			height=maxf(height,pts[i].y)
	if not lost:
		check(reach==0. and extent==0.,"Целый шов без струи")
		return
	print("Струя · полуширина ",extent," м · высота кромки ",height," м · вылет ",reach," м")
	check(absf(extent-.3)<.001 and height>.57 and height<.583,"Выход в пределах трёх разорванных участков по скуле")
	check(reach>.02 and reach<.5,"Струя направлена в сухой трюм и заканчивается у настила")
