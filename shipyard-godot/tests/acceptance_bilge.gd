extends Node
var ok:=true

func _ready():
	exercise.call_deferred()

func check(value:bool,label:String):
	print("BILGE ",label," ",value)
	ok=ok and value

func snap(title:String):
	var path:=OS.get_environment("BILGE_FRAMES")
	if path!="":
		for i in 3: await get_tree().process_frame
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(path.path_join(title+".png"))

func exercise():
	var tree:=get_tree()
	# В headless окно 64×64 оставляет нулевую высоту для области осмотра.
	if DisplayServer.get_name()=="headless": tree.root.size=Vector2i(1280,720)
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var e=tree.current_scene
	if not e.load_preset("Ладога · паровая проба"):
		print(e._status.text)
		tree.quit(1)
		return
	for i in 3: await tree.process_frame
	e.yard.open_page(5)
	var y=e.yard
	var original:String=e.canonical
	y._show_pipes(true,true)
	var tool=y.pipe_tool
	var stage=y.stage
	check(tool.pumps.is_empty() and not tool.apply.disabled,"Питательный насос не попал в список")
	stage.yaw=-0.65
	stage.pitch=0.56
	stage.target=Vector3(-1.85,1.53,1.6)
	stage.extent=5.8
	stage._camera()
	var pts:Array=tool.via.duplicate(true)
	tool._insert()
	tool._remove()
	stage.placement.call(stage.camera.unproject_position(Vector3(-1.2,0.76,2.76)))
	check(tool.via==pts and e.canonical==original,"Приёмник под курсором, исходник без изменений")
	await snap("bilge-yard")
	tool.apply.pressed.emit()
	var built:String=e.canonical
	print("MOUNT ",e._status.text)
	check(built!=original and e.undo() and e.canonical==original and e.redo() and e.canonical==built,"Монтаж, отмена и повтор")
	for i in 3: await tree.process_frame
	check(e.save_to("user://bilge-trial.json") and e.load_from("user://bilge-trial.json") and e.canonical==built,"Открытие проекта")
	for i in 3: await tree.process_frame
	y.open_page(5)
	y._show_pipes(true,true)
	tool=y.pipe_tool
	check(tool.pumps.size()==1 and tool.via==pts,"Повторное редактирование осушения")
	y._show_pipes(false)
	for menu in e.find_children("*","MenuButton",true,false):
		if not menu.text.begins_with("Создать"): continue
		var popup:PopupMenu=menu.get_popup()
		for i in popup.item_count:
			if popup.get_item_text(i)=="Ладога · осушение":
				popup.id_pressed.emit(popup.get_item_id(i))
				for dialog in e.get_children():
					if dialog is ConfirmationDialog and dialog.visible:
						dialog.confirmed.emit()
						dialog.hide()
	check(y.page==5 and e.canonical==built.replace("Ладога · паровая проба","Ладога · осушение"),"Готовый пример из меню совпадает с ручным монтажом")
	for i in 3: await tree.process_frame
	e.handoff_to_simulation()
	if is_instance_valid(e) and e.is_inside_tree():
		print("ERROR ",e._status.text)
		tree.quit(1)
		return
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process(): trial._toggle_pause()
	var pumps:Array=JSON.parse_string(ship.flooding_report()).pumps
	if pumps.size()!=1 or not pumps[0].has("bilge"):
		print("BAD PUMP ",pumps)
		tree.quit(1)
		return
	print("BILGE PUMP ",pumps)
	check(not pumps[0].on and absf(pumps[0].bilge.intake[2]-0.76)<0.0001,"Высота от основной линии и закрытый кран")
	check(ship.stoke(2),"Котлы под парами")
	trial.dcc.show()
	trial._update_hud()
	if not trial._pump_rows[0].has("breach"):
		print("Нет кнопки пробы")
		tree.quit(1)
		return
	trial._pump_rows[0].breach.pressed.emit()
	var hole_data:Dictionary=JSON.parse_string(ship.flooding_report()).openings.back()
	var hole:int=hole_data.index
	check(hole_data.kind=="breach" and absf(hole_data.area_m2-0.06)<1e-6,"Пробоина в машинном отделении")
	var start:String=ship.trial_save()
	ship.advance_ticks(120*30)
	var without:float=ship.flood_volume_m3()
	print("BILGE CLOSED ",without)
	check(ship.load_trial(start),"Возврат к той же аварии")
	trial._update_hud()
	trial.dcc.show()
	trial._pump_rows[0].button.pressed.emit()
	ship.advance_ticks(120*9)
	check(not JSON.parse_string(ship.flooding_report()).pumps[0].on,"Задержка приказа")
	ship.advance_ticks(120*21)
	trial._update_hud()
	var pump:Dictionary=JSON.parse_string(ship.flooding_report()).pumps[0]
	var with_pump:float=ship.flood_volume_m3()
	print("BILGE OPEN ",with_pump," ",pump," BALANCE ",ship.flood_balance())
	check(pump.on and pump.bilge.total>0. and pump.bilge.consumed>0. and with_pump<without,"Откачка уменьшила объём воды")
	check(balanced(ship),"Баланс воды")
	await snap("bilge-trial")
	if OS.get_environment("BILGE_FRAMES")!="":
		var cam:=Camera3D.new()
		trial.blocks.add_child(cam)
		cam.current=true
		cam.fov=55.
		cam.position=Vector3(-3.25,2.1,3.55)
		cam.look_at(trial.blocks.to_global(Vector3(-1.80,1.05,2.4)))
		trial.get_node("HUD").hide()
		await snap("bilge-intake")
	var saved:String=ship.trial_save()
	var hash_at_save:String=ship.state_hash()
	check(ship.order_patch(hole,0.,0.),"Заделка пробоины")
	ship.advance_ticks(120*20)
	var n:Dictionary=JSON.parse_string(ship.flooding_report())
	print("BILGE PATCH ",n.total_water_m3," ",n.pumps[0])
	check(n.total_water_m3>0. and n.total_water_m3<=with_pump+0.001 and n.pumps[0].bilge.rate==0. and balanced(ship),"После заделки сохраняется слой под приёмником")
	check(JSON.parse_string(ship.replay_verify()).ok and ship.load_trial(saved) and ship.state_hash()==hash_at_save and JSON.parse_string(ship.replay_verify()).ok,"Восстановление и повтор")
	print("ACCEPTANCE BILGE ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)

func balanced(ship)->bool:
	return absf(ship.flood_balance()[5])<1e-8
