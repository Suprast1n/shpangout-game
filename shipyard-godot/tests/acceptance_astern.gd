extends Node
## Полный ход, перекладка руля и реверс в штиль. Вне следа нет фоновых волн.
var lab = preload("res://scenes/breach_lab.tscn").instantiate()
var directory := OS.get_environment("WATER_FRAMES")
var ok := true

func _ready() -> void:
	run.call_deferred()

func check(value: bool, label: String) -> void:
	if not value:
		push_error(label)
		ok = false

func drive(name_: String, thrust: float, angle: float, seconds: int) -> void:
	var ship = lab.ship
	ship.set_controls(thrust,angle)
	var speed := 0.
	for i in seconds:
		var old: Vector3 = ship.position
		ship.advance_ticks(120)
		speed = (ship.position-old).dot(ship.basis.x)
	# Высоты с обеих сеток у бортов, без вклада спектра.
	var points := PackedVector2Array()
	for x in range(-16,17):
		for z in [-3.15,3.15]:
			var p: Vector3 = ship.to_global(Vector3(x,1.26,z))
			points.append(Vector2(p.x,p.z))
	var grid: PackedFloat64Array = ship.wave_surface_heights(points)
	var focus: Vector3 = ship.position
	lab.get_node("Ocean").position = Vector3(roundf(focus.x),0,roundf(focus.z))
	var yaw := rad_to_deg(atan2(-ship.basis.x.z,ship.basis.x.x))
	var height: float = Array(grid).max() - Array(grid).min()
	print(name_," forward_m_s=",speed," position=",focus," heading=",yaw," range_m=",height)
	check(height>0.005,"Рельеф следа")
	if name_=="ahead":
		check(speed>1.0,"Передний ход")
	elif name_=="turn":
		check(absf(yaw)>10.0,"Поворот")
	else:
		check(speed< -1.0,"Задний ход")
	var mat: ShaderMaterial = lab.mat
	mat.set_shader_parameter("ship_world_to_local",ship.global_transform.affine_inverse())
	lab.patch.publish(ship,mat)
	check(not mat.get_shader_parameter("show_foam"),"Пена отключена")
	if directory.is_empty():
		return
	var camera: Camera3D = lab.get_node("Camera")
	var side: Vector3 = ship.basis.z
	var along: Vector3 = ship.basis.x*signf(speed)
	camera.global_position = focus + 13.*side + 17.*along
	camera.global_position.y = 1.25
	camera.look_at(focus+3.*along)
	await RenderingServer.frame_post_draw
	check(get_viewport().get_texture().get_image().save_png(directory.path_join(name_+".png"))==OK,"Кадр")
	camera.global_position = focus + 24.*side - 24.*along
	camera.global_position.y = 31.
	camera.look_at(focus-7.*along)
	await RenderingServer.frame_post_draw
	check(get_viewport().get_texture().get_image().save_png(directory.path_join(name_+"-wake.png"))==OK,"Общий план")

func run() -> void:
	add_child(lab)
	lab.set_process(false)
	var ship = lab.ship
	for n in lab.get_children():
		if n is CanvasLayer:
			n.hide()
	check(ship.load_blueprint(FileAccess.get_file_as_string(lab.Trial.HULL),154980.,1.2),"Баржа")
	lab.plug.show()
	lab.patch.clear(lab.mat)
	lab.mat.set_shader_parameter("wave_count",0)
	lab.mat.set_shader_parameter("wind_chop",0.)
	ship.set_detailed_water(true)
	await drive("ahead",120000.,0.,10)
	await drive("turn",95000.,0.46,5)
	await drive("astern",-200000.,0.,13)
	check(JSON.parse_string(ship.replay_verify()).ok,"Повтор реверса")
	print("ASTERN PASS=",ok)
	get_tree().quit(0 if ok else 1)
