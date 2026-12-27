extends Node
var ok:=true

func _ready():
	exercise.call_deferred()

func check(value:bool,label:String):
	print("STEAM ",label," ",value)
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
	e.yard.refit.button_pressed=true
	e.yard.refit.pressed.emit()
	await snap("steam-yard")
	var json:String=e.canonical
	e.handoff_to_simulation()
	if is_instance_valid(e) and e.is_inside_tree():
		print(e._status.text)
		tree.quit(1)
		return
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process(): trial._toggle_pause()
	var panel=trial.steam_panel
	if not panel:
		print(ship.last_error())
		tree.quit(1)
		return
	var initial:String=ship.trial_save()
	var state:Dictionary=JSON.parse_string(ship.steam_report())
	check(state.fresh and state.boilers.size()==2 and state.boilers.all(func(b):return b.connected),"Контур двух котлов")
	var machine=trial.blocks.rounded.engines[1]
	var aligned:=true
	for degree in range(0,360,5):
		machine.pose(deg_to_rad(degree),0.)
		for i in 3:
			var end:Vector3=machine.rods[i].transform*(Vector3.UP*machine.rod_length)
			var slider:Vector3=machine.sliders[i].position
			var pin:Vector3=machine.rods[i].position-machine.bearings[i]
			aligned=aligned and end.distance_to(slider)<0.00001 and absf(slider.z)<0.00001
			aligned=aligned and pin.distance_to(Vector3.UP.rotated(Vector3.RIGHT,deg_to_rad(degree+120*i))*machine.radius)<0.00001
	check(aligned,"Три кривошипа через 120°, ход ползунов и длина шатунов за оборот")
	machine.pose(0.,0.)
	var fuel:float=state.coal
	panel.start.pressed.emit()
	ship.set_controls(ship.trial_thrust_limit(),0.)
	ship.advance_ticks(120)
	state=JSON.parse_string(ship.steam_report())
	print("COLD ",state)
	check(state.coal<fuel and state.boilers[0].temp>20. and ship.installed_drive_report()[2]==0. and not ship.stoke(2),"Нет тяги на холодном котле и повторного быстрого пуска")
	check(ship.load_trial(initial),"Возврат к началу")
	panel.refresh()
	panel.quick.pressed.emit()
	ship.set_controls(ship.trial_thrust_limit(),0.)
	ship.advance_ticks(480)
	state=JSON.parse_string(ship.steam_report())
	var drive:PackedFloat64Array=ship.installed_drive_report()
	print("HOT ",state," ",drive)
	check(drive[2]>0. and drive[3]>0. and state.boilers[0].feed>0. and state.boilers[0].flow>0. and state.coal<fuel,"Тяга и возврат конденсата")
	trial._update_hud()
	check(trial.blocks.rounded.grates[3][0].material_override.emission_enabled,"Огонь в топке")
	await snap("steam-trial")
	var motion:PackedFloat64Array=ship.drive_motion()
	trial.blocks.sync_drives(motion)
	check(motion[3]==drive[2] and machine.angle==motion[2] and machine.rpm>0. and
		trial.blocks.drives[18].part.basis.is_equal_approx(machine.shaft.basis) and
		trial.blocks.drives[19].part.basis.is_equal_approx(machine.shaft.basis),"Одна фаза машины, вала и винта")
	panel.inspect.pressed.emit()
	var viewer=panel.viewer
	viewer.cut.pressed.emit()
	for i in 3: await tree.process_frame
	check(not viewer.model.jackets.visible and machine.jackets.visible and viewer.model.angle==machine.angle and
		ship.drive_motion()==motion,"Осмотр на паузе не сдвигает вал и не меняет обшивку машины в судне")
	await snap("steam-pistons")
	var wheel:=InputEventMouseButton.new()
	wheel.position=viewer.surface.get_global_rect().get_center()
	wheel.button_index=MOUSE_BUTTON_WHEEL_UP
	wheel.pressed=true
	get_viewport().push_input(wheel,true)
	var drag:=InputEventMouseMotion.new()
	drag.position=wheel.position
	drag.button_mask=MOUSE_BUTTON_MASK_LEFT
	drag.relative=Vector2(45.,15.)
	get_viewport().push_input(drag,true)
	check(viewer.zoom<1. and viewer.yaw< -0.52,"Колесо и вращение окна осмотра")
	var escape:=InputEventKey.new()
	escape.keycode=KEY_ESCAPE
	escape.pressed=true
	get_viewport().push_input(escape,true)
	await tree.process_frame
	check(not is_instance_valid(viewer) and tree.current_scene==trial,"Esc закрывает только осмотр")
	panel.stop.pressed.emit()
	ship.advance_ticks(60)
	panel.refresh()
	state=JSON.parse_string(ship.steam_report())
	check(not state.boilers[0].lit and state.boilers[0].burn==0. and state.boilers[0].kw>0. and not trial.blocks.rounded.grates[3][0].material_override.emission_enabled,"Остаточный пар после остановки подачи топлива")
	ship.set_telegraph(true,0.,-1.,0.)
	ship.advance_ticks(420)
	check(ship.installed_drive_report()[2]<0.,"Реверс по телеграфу")
	var reverse:PackedFloat64Array=ship.drive_motion()
	trial.blocks.sync_drives(reverse)
	check(machine.rpm<0. and machine.angle==reverse[2],"Обратный ход машины")
	var saved:String=ship.trial_save()
	var hash_at_save:String=ship.state_hash()
	var report:String=ship.steam_report()
	ship.set_telegraph(true,0.,0.,0.)
	ship.advance_ticks(360)
	var stopped:PackedFloat64Array=ship.drive_motion()
	ship.advance_ticks(24)
	check(stopped[3]==0. and stopped==ship.drive_motion(),"Выбег до полной остановки без дрейфа фазы")
	check(ship.load_trial(saved) and ship.drive_motion()==reverse and ship.state_hash()==hash_at_save and ship.steam_report()==report and JSON.parse_string(ship.replay_verify()).ok,"Восстановление теплового состояния и повтор")
	check(ship.load_trial_design(json),"Перезапуск установки")
	var prior:String=FileAccess.get_file_as_string("res://blueprints/ladoga.json")
	check(ship.load_trial_design(prior) and ship.steam_report()=="{}","Обычная Ладога без бункеров")
	ship.set_controls(ship.trial_thrust_limit(),0.)
	ship.advance_ticks(60)
	var legacy:String=ship.trial_save().replace('"steam_plant":true,',"")
	check(ship.installed_drive_report()[2]>0. and ship.load_trial(legacy) and JSON.parse_string(ship.replay_verify()).ok,"Прежний рецепт без паровой модели")
	print("ACCEPTANCE STEAM ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
