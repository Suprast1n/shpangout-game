extends Node
var ok:=true

func _ready():
	exercise.call_deferred()

func check(value:bool,label:String):
	print("HEADER ",label," ",value)
	ok=ok and value

func snap(title:String):
	var path:=OS.get_environment("STEAM_FRAMES")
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
	y._show_pipes(true)
	var tool=y.pipe_tool
	var stage=y.stage
	check(not tool.header.button_pressed and stage.model.pipes.headers.is_empty(),"Отдельные трубы по умолчанию")
	tool.header.button_pressed=true
	check(stage.model.pipes.headers.size()==1 and e.canonical==original,"Один коллектор в предпросмотре")
	stage.yaw=-1.05
	stage.pitch=0.46
	stage.target=Vector3(-3.7,2.85,0.)
	stage.extent=7.6
	stage._camera()
	await snap("header-yard")
	tool.apply.pressed.emit()
	var updated:String=e.canonical
	check(updated!=original and e.undo() and e.canonical==original and e.redo() and e.canonical==updated,"Общий монтаж, отмена и повтор")
	for i in 3: await tree.process_frame
	check(e.save_to("user://header.json") and e.load_from("user://header.json") and e.canonical==updated,"Сохранение и открытие")
	e.handoff_to_simulation()
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process(): trial._toggle_pause()
	var panel=trial.steam_panel
	var pipes=trial.blocks.pipes
	panel.quick.pressed.emit()
	ship.set_controls(ship.trial_thrust_limit(),0.)
	ship.advance_ticks(480)
	trial._update_hud()
	var state:Dictionary=JSON.parse_string(ship.steam_report())
	var initial:float=state.boilers[0].kw+state.boilers[1].kw
	var gauge=pipes.headers[1]
	var master=panel.headers[1]
	var row=panel.controls[Vector2i(3,1)]
	var bar:float=state.headers[0].bar
	check(initial>0. and state.pipes.all(func(l):return l.header and l.flow>0.) and bar>8.,"Прогретые котлы дают пар")
	check(absf(gauge.needle.rotation.x-deg_to_rad(-120.+bar*15.))<0.00001,"Стрелка показывает давление Rust")
	panel.pipes_button.button_pressed=true
	var camera:=Camera3D.new()
	pipes.add_child(camera)
	camera.current=true
	camera.fov=52.
	camera.position=Vector3(-7.23,3.98,1.08)
	camera.look_at(pipes.to_global(Vector3(-5.59,3.38,0.12)))
	trial.get_node("HUD").hide()
	await snap("header-engine")
	row.damage.pressed.emit()
	ship.advance_ticks(1200)
	trial._update_hud()
	state=JSON.parse_string(ship.steam_report())
	var lost:float=state.pipes[0].escaped
	var power:float=state.boilers[1].kw
	var rpm:float=ship.installed_drive_report()[2]
	print("HEADER RESERVE ",state," RPM ",rpm)
	check(lost>0. and state.pipes[0].flow==0. and absf(power-initial)<0.0001 and rpm>0.,"Второй котёл берёт нагрузку")
	check(state.headers[0].flow==state.pipes[1].flow and state.boilers[0].kw==0.,"Утечка отделена обратным клапаном")
	camera.fov=65.
	camera.position=Vector3(-7.38,3.98,1.58)
	camera.look_at(pipes.to_global(Vector3(-5.5,3.49,0.37)))
	camera.rotate_y(0.16)
	trial.get_node("HUD").show()
	await snap("header-reserve")
	var lifted:float=gauge.wheel.position.y
	master.valve.pressed.emit()
	ship.advance_ticks(120)
	panel.refresh()
	state=JSON.parse_string(ship.steam_report())
	check(not state.headers[0].open and state.headers[0].flow==0. and state.headers[0].bar>8. and gauge.wheel.position.y<lifted,"Стопорный клапан закрыт, давление перед ним сохраняется")
	check(state.pipes[0].escaped>lost and row.damage.disabled,"Разрыв до стопорного клапана продолжает выпускать пар")
	var saved:String=ship.trial_save()
	var at_save:String=ship.state_hash()
	lost=state.pipes[0].escaped
	row.valve.pressed.emit()
	master.valve.pressed.emit()
	ship.advance_ticks(120)
	panel.refresh()
	state=JSON.parse_string(ship.steam_report())
	check(state.pipes[0].escaped==lost and not row.damage.disabled and absf(state.boilers[1].kw-initial)<0.001,"Изоляция повреждения и повторная подача")
	await snap("header-isolated")
	row.damage.pressed.emit()
	row.valve.pressed.emit()
	ship.advance_ticks(120)
	check(JSON.parse_string(ship.replay_verify()).ok and ship.load_trial(saved) and ship.state_hash()==at_save and JSON.parse_string(ship.replay_verify()).ok,"Повтор и восстановление обоих клапанов")
	# Контрольная серия на исходном чертеже с теми же приказами и временем.
	TrialSession.blueprint=original
	check(trial._start_new() and ship.stoke(2),"Исходное судно в тех же условиях")
	ship.set_controls(ship.trial_thrust_limit(),0.)
	ship.advance_ticks(480)
	check(ship.pipe_order(3,1,2),"Тот же разрыв на четвёртой секунде")
	ship.advance_ticks(1200)
	state=JSON.parse_string(ship.steam_report())
	var control:float=state.boilers[1].kw
	var original_rpm:float=ship.installed_drive_report()[2]
	print("HEADER CONTROL ",state," RPM ",original_rpm)
	check(state.headers.is_empty() and absf(power-2.*control)<0.001 and original_rpm<rpm,"Без коллектора при разрыве доступна половина мощности")
	print("ACCEPTANCE HEADER ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
