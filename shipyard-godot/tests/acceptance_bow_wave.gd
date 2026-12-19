extends Node
## Та же ходовая проба, без ветра и волн. Гребень не связан с винтом.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("BOW WAVE: ",label,": ",value)
	ok=ok and value

func _frame() -> Image:
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	return get_viewport().get_texture().get_image()

func _step(trial: Node, count: int) -> void:
	for i in count:
		trial.ship.advance_ticks(12)
		trial._sync_bow_wave()

func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Килевой катер · проба"):
		tree.quit(1)
		return
	editor.handoff_to_simulation()
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var bow=trial.bow_wave
	var mat: ShaderMaterial=trial.ocean.mesh.material
	trial._set_weather(0.,0.,0)
	_step(trial,8)
	check(ship.wave_count()==0 and bow.strength==0.0,"в штиль у стоящего катера гребня нет")
	ship.set_controls(0.62*ship.trial_thrust_limit(),0.0)
	_step(trial,166)
	var low: float=bow.strength*bow.height_m
	ship.set_controls(ship.trial_thrust_limit(),0.0)
	_step(trial,365)
	var fast: float=bow.strength*bow.height_m
	var speed: float=ship.forward_water_speed()
	var point: Vector2=bow.contact
	var expected: Vector3=trial.hull.to_global(Vector3(6.,0.,0.))
	print("BOW WAVE: тихий ход %.4f м; ход %.3f м/с, гребень %.4f м" % [low,speed,fast])
	check(speed>0.9 and low>0.00015 and fast>1.15*low,"гребень растёт с фактическим ходом")
	check(point.distance_to(Vector2(expected.x,expected.z))<1.6,"привязка к носовой оконечности")
	var force_free: String=ship.state_hash()
	trial._sync_bow_wave()
	check(ship.state_hash()==force_free and bow.strength*bow.height_m==fast,"рендер не меняет физику; пауза держит гребень")
	if DisplayServer.get_name()!="headless":
		trial.set_process(false)
		trial._sync_sea_mask()
		var camera: Camera3D=trial.get_node("Camera")
		camera.set_process(false)
		camera.global_position=trial.hull.to_global(Vector3(10.,6.1,7.3))
		camera.look_at(trial.hull.to_global(Vector3(3.0,0.5,-0.5)))
		camera.make_current()
		trial.get_node("HUD").hide()
		var packet: Vector4=mat.get_shader_parameter("bow_dims")
		var active:=await _frame()
		mat.set_shader_parameter("bow_dims",Vector4.ZERO)
		var baseline:=await _frame()
		mat.set_shader_parameter("bow_dims",packet)
		var changed := 0
		for y in range(0,active.get_height(),2):
			for x in range(0,active.get_width(),2):
				var a:=active.get_pixel(x,y)
				var b:=baseline.get_pixel(x,y)
				if absf(a.r-b.r)+absf(a.g-b.g)+absf(a.b-b.b)>0.09:
					changed+=1
		print("BOW WAVE: затронутых образцов ",changed)
		check(changed>95,"гребень действительно виден в обычном режиме")
	ship.set_controls(0.0,0.0)
	_step(trial,6)
	check(ship.forward_water_speed()>0.25 and bow.strength>0.08,"стоп винта не обрывает волну на выбеге")
	ship.set_controls(-ship.trial_thrust_limit(),0.0)
	_step(trial,730)
	check(ship.forward_water_speed()<-0.15 and bow.strength<=0.002,"при движении кормой вперёд носовой гребень затих")
	check(JSON.parse_string(ship.replay_verify()).ok,"гребень не входит в состояние и повтор испытания")
	print("ACCEPTANCE BOW WAVE: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
