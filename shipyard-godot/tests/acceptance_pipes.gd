extends Node
var ok:=true

func _ready():
	exercise.call_deferred()

func check(value:bool,label:String):
	print("PIPES ",label," ",value)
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
	# Оба варианта пропускаем через тот же сериализатор редактора.
	var setup:Dictionary=y.b.data.duplicate(true)
	for link in setup.links:
		if link.has("pipe"): link.pipe.open=false
	y.b._commit(setup)
	var closed:String=e.canonical
	var legacy:Dictionary=y.b.data.duplicate(true)
	for link in legacy.links: link.erase("pipe")
	y.b._commit(legacy)
	var previous:String=e.canonical
	check(e.undo() and e.undo(),"Возврат к штатным открытым ветвям")
	for i in 3: await tree.process_frame
	var before:String=e.canonical
	var select=preload("res://scripts/bench/selection.gd")
	var copy:Dictionary=select.extract(y.b.data,[1,3])
	var route:Array=copy.links[0].pipe.via_cm.duplicate(true)
	select.transform(copy.blocks,1,true,copy.links)
	check(copy.links[0].pipe.via_cm!=route,"Зеркальное отражение точек")
	select.transform(copy.blocks,1,true,copy.links)
	var dest:={"blocks":[],"links":[]}
	select.paste(dest,copy,Vector3i(select.bounds(copy.blocks).position)+Vector3i(100,0,0))
	check(dest.links[0].pipe.via_cm[0][0]==route[0][0]+100 and copy.links[0].pipe.via_cm==route,"Копирование со смещением без изменения оригинала")
	y._show_pipes(true)
	var p=y.pipe_tool
	check(p.via.size()==3 and y.stage.model.pipes.branches.size()==2,"Две ветви от котлов к машине")
	var stage=y.stage
	stage.yaw=-0.65
	stage.pitch=0.56
	stage.target=Vector3(-1.65,2.4,0.)
	stage.extent=10.
	stage._camera()
	p._straight()
	p._insert()
	p._remove()
	stage.placement.call(stage.camera.unproject_position(Vector3(-2.,p.coords[2].value,1.3)))
	check(p.via.size()==1 and absi(p.via[0][0]+200)<=1 and absi(p.via[0][1]+130)<=1,"ЛКМ на плоскости высоты")
	y._show_pipes(false)
	check(e.canonical==before,"Отмена черновика")
	y._show_pipes(true)
	p=y.pipe_tool
	p.diameter.value=70
	p.points.select(1)
	p.points.item_selected.emit(1)
	p.coords[0].value=-1.60
	var path:PackedVector3Array=p._path()
	var length:=0.
	for i in path.size()-1: length+=path[i].distance_to(path[i+1])
	await snap("pipe-yard")
	p.apply.pressed.emit()
	var after:String=e.canonical
	check(before!=after and e.undo() and e.canonical==before and e.redo() and e.canonical==after,"Отмена и повтор монтажа")
	await tree.process_frame
	check(e.save_to("user://steam-pipes.json") and e.load_from("user://steam-pipes.json") and e.canonical==after,"Повторное открытие проекта")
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
	var key:=Vector2i(3,1)
	var row:Dictionary=panel.controls[key]
	var state:Dictionary=JSON.parse_string(ship.steam_report())
	print("PIPES START ",state.pipes)
	check(absf(state.pipes[0].length-length)<0.00001 and state.pipes[0].bends==3,"Длина и колена совпали в Godot и Rust")
	var power:float=state.boilers[0].kw+state.boilers[1].kw
	check(power>0. and state.pipes.all(func(l):return l.flow>0.),"Обе трубы под нагрузкой")
	panel.pipes_button.button_pressed=true
	check(panel.pipe_scroll.visible and not panel.details.visible,"Управление паропроводами")
	row.damage.pressed.emit()
	ship.advance_ticks(1200)
	trial._update_hud()
	state=JSON.parse_string(ship.steam_report())
	print("PIPES BREAK ",state.pipes)
	var lost:float=state.pipes[0].escaped
	check(row.damage.disabled and lost>0. and state.pipes[0].flow==0. and state.pipes[1].flow>0. and ship.installed_drive_report()[2]>0.,"Разрыв одной ветви, ход сохраняется")
	pipes.jets(ship.simulation_time(),trial.stack_plume.multimesh.mesh)
	check(pipes.vapor.multimesh.visible_instance_count==16,"Выброс пара на муфте")
	var camera:=Camera3D.new()
	pipes.add_child(camera)
	camera.current=true
	camera.position=Vector3(-2.78,3.8,2.46)
	camera.look_at(pipes.to_global(Vector3(-5.18,3.22,0.65)))
	camera.rotate_y(0.26)
	await snap("pipe-controls")
	camera.rotate_y(-0.26)
	trial.get_node("HUD").hide()
	await snap("pipe-leak")
	var initial:Vector3=pipes.branches[key].wheel.position
	row.valve.pressed.emit()
	ship.advance_ticks(240)
	panel.refresh()
	state=JSON.parse_string(ship.steam_report())
	pipes.jets(ship.simulation_time(),trial.stack_plume.multimesh.mesh)
	check(not row.damage.disabled and state.pipes[0].escaped==lost and pipes.vapor.multimesh.visible_instance_count==0 and pipes.branches[key].wheel.position.y<initial.y,"Вентиль перекрыт, потери остановлены")
	await snap("pipe-closed")
	var saved:String=ship.trial_save()
	var hash_at_save:String=ship.state_hash()
	row.damage.pressed.emit()
	row.valve.pressed.emit()
	ship.advance_ticks(360)
	panel.refresh()
	state=JSON.parse_string(ship.steam_report())
	check(not state.pipes[0].broken and state.pipes[0].flow>0. and state.pipes[0].escaped==lost and absf(power-state.boilers[0].kw-state.boilers[1].kw)<0.01,"Ремонт и возврат мощности без возврата потерянной воды")
	check(JSON.parse_string(ship.replay_verify()).ok and ship.load_trial(saved) and ship.state_hash()==hash_at_save and JSON.parse_string(ship.replay_verify()).ok,"Повтор аварии, изоляции и ремонта")
	check(ship.load_trial_design(closed) and ship.stoke(2),"Проект со стартовым закрытием обоих вентилей")
	ship.set_controls(ship.trial_thrust_limit(),0.)
	ship.advance_ticks(120)
	state=JSON.parse_string(ship.steam_report())
	check(state.pipes.size()==2 and state.pipes.all(func(l):return not l.open and l.flow==0.) and state.boilers.all(func(b):return b.kw==0.),"Закрытая подача не даёт мощности")
	check(ship.load_trial_design(previous) and ship.stoke(2),"Прежний контур без маршрута")
	ship.set_controls(ship.trial_thrust_limit(),0.)
	ship.advance_ticks(120)
	state=JSON.parse_string(ship.steam_report())
	check(state.pipes.is_empty() and state.boilers.all(func(b):return b.kw>0.),"Старые соединения дают ход без вентиля")
	print("ACCEPTANCE PIPES ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
