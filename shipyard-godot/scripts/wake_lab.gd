extends Node3D
## Одинаковая буксировочная программа для обоих вариантов воды.
const SeaOptics := preload("res://scripts/sea_optics.gd")
const Volume := preload("res://scripts/loft_volume.gd")
const DESIGN := "res://blueprints/cargo_steamer.json"
@onready var ship = $Ship
@onready var mat: ShaderMaterial = $Ocean.mesh.material
@onready var camera: Camera3D = $Camera
var patch := preload("res://scripts/coupled_water.gd").new()
var wake := preload("res://scripts/hull_wake.gd").new()
var bow := preload("res://scripts/bow_wave.gd").new()
var old := preload("res://scripts/reactive_water.gd").new()
var spray := preload("res://scripts/slam_spray.gd").new()
var mode := OptionButton.new()
var depth := OptionButton.new()
var speed := OptionButton.new()
var view := OptionButton.new()
var storm := CheckButton.new()
var foam := CheckButton.new()
var lines := CheckButton.new()
var pause := Button.new()
var readout := Label.new()
var seabed: MeshInstance3D
var remainder := 0.0
var azimuth := -0.24
var pitch := 0.56
var radius := 163.0
var lighting := preload("res://scripts/trial_lighting.gd").new()
var design_json := FileAccess.get_file_as_string(DESIGN)
var rings: Array[PackedVector3Array]

func _ready() -> void:
	$Sun.rotation_degrees = Vector3(-34,-37,0)
	lighting.setup($WorldEnvironment,$Sun)
	var region := preload("res://scripts/coastal_region.gd").new()
	$Ocean.mesh = region.ocean_mesh(Vector2(512,512),512)
	mat = mat.duplicate()
	SeaOptics.use_surface(mat)
	$Ocean.material_override = mat
	seabed = SeaOptics.flat_lab_bed(self,Vector2(512,512))
	region.free()
	ship.process_mode = Node.PROCESS_MODE_DISABLED
	if not ship.load_design(design_json):
		push_error(ship.last_error())
		return
	var design: Dictionary = JSON.parse_string(design_json)
	var hull: MeshInstance3D = $Ship/Hull
	hull.mesh = ship.build_mesh(24)
	rings = Volume.rings_for(design,hull.mesh,24)
	Volume.bind(rings,[mat])
	var blocks := preload("res://scripts/bench/chunks.gd").new()
	hull.add_child(blocks)
	blocks.sync(design.workbench.blocks,Vector3i(2147483647,2147483647,2147483647))
	var spans := preload("res://scripts/bench/span_mesh.gd").new()
	hull.add_child(spans)
	spans.rebuild(design.workbench,ship,design_json)
	var decks := preload("res://scripts/deck_surface.gd").new()
	hull.add_child(decks)
	decks.rebuild(design,design_json,ship)
	add_child(spray)
	spray.setup(mat)
	_box(Vector3(22,3,6),Vector3(0,1.5,0),Color("ab4524"))
	_box(Vector3(22,0.12,6),Vector3(0,3,0),Color("c89c69"))
	_box(Vector3(4,2.4,4),Vector3(-7,4.2,0),Color("e1e2d9"))
	_box(Vector3(4.1,0.8,4.1),Vector3(-7,4.7,0),Color("1a3349"))
	_box(Vector3(4.6,0.13,4.6),Vector3(-7,5.46,0),Color("d8dfe5"))
	_controls()
	restart()

func _box(size_m: Vector3, pos: Vector3, color: Color) -> void:
	var box := MeshInstance3D.new()
	box.mesh = BoxMesh.new()
	box.mesh.size = size_m
	box.position = pos
	var paint := StandardMaterial3D.new()
	paint.albedo_color = color
	box.material_override = paint
	$Barge.add_child(box)

func _choices(button: OptionButton, options: Array) -> void:
	for title in options:
		button.add_item(title)
	button.item_selected.connect(func(_i): restart())

func _controls() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var panel := PanelContainer.new()
	layer.add_child(panel)
	panel.position = Vector2(16,16)
	var layout := VBoxContainer.new()
	panel.add_child(layout)
	var top := HBoxContainer.new()
	var bottom := HBoxContainer.new()
	layout.add_child(top)
	layout.add_child(bottom)
	_choices(mode,["Новая вода","Старая вода","Детальная вода · проба"])
	_choices(depth,["Глубина 200 м","Мелководье 8 м"])
	_choices(speed,["Ход 6 → 10 м/с","Ход 6 м/с","Ход 10 м/с","Ход 3 уз","Ход 6 уз"])
	view.add_item("Оба судна")
	view.add_item("За пароходом")
	view.add_item("У баржи")
	view.item_selected.connect(func(i):
		radius = [163.0,126.0,55.0][i]
		_camera())
	storm.text = "Шторм"
	foam.text = "Пена"
	lines.text = "Изолинии 5 см"
	storm.toggled.connect(func(_on): restart())
	foam.toggled.connect(func(_on): sync_view(0.0))
	lines.toggled.connect(func(_on): sync_view(0.0))
	pause.text = "Пауза"
	pause.toggle_mode = true
	pause.toggled.connect(func(on): pause.text = "Пуск" if on else "Пауза")
	var reset := Button.new()
	reset.text = "Заново"
	reset.pressed.connect(restart)
	var back := Button.new()
	back.text = "Меню"
	back.pressed.connect(_exit_lab)
	for item in [mode,depth,speed,storm,foam,lines]:
		top.add_child(item)
	for item in [pause,reset,view,back]:
		bottom.add_child(item)
	readout.add_theme_color_override("font_color",Color("a7e4f2"))
	layout.add_child(readout)
	var hint := Label.new()
	hint.text = "ПКМ · обзор     Колесо · зум     Пробел · пауза     Shift · быстрее"
	hint.add_theme_font_size_override("font_size",13)
	layout.add_child(hint)

func _pack(values: PackedFloat32Array) -> PackedVector4Array:
	var packed := PackedVector4Array()
	for i in range(0, values.size(), 4):
		packed.append(Vector4(values[i], values[i+1], values[i+2], values[i+3]))
	return packed

func restart() -> void:
	remainder = 0.0
	patch.clear(mat)
	if not ship.load_design(design_json):
		push_error(ship.last_error())
		return
	if mode.selected == 2:
		ship.set_detailed_water(true)
	else:
		ship.set_coupled_water(mode.selected == 0)
	if not ship.start_wake_run([200.0,8.0][depth.selected],[0.0,6.0,10.0,3.0*1852.0/3600.0,6.0*1852.0/3600.0][speed.selected]):
		push_error("Не удалось запустить проход")
		return
	if storm.button_pressed:
		ship.set_directed_spectrum("jonswap",18.0,80000.0,42,80.0)
		mat.set_shader_parameter("waves_a",_pack(ship.wave_uniforms_a()))
		mat.set_shader_parameter("waves_b",_pack(ship.wave_uniforms_b()))
		mat.set_shader_parameter("height_scale",JSON.parse_string(ship.active_weather()).height*0.5)
	lighting.weather(JSON.parse_string(ship.active_weather()),storm.button_pressed)
	SeaOptics.sync_sky(mat,$WorldEnvironment.environment,1.0)
	seabed.position.y = -[200.0,8.0][depth.selected]
	seabed.visible = depth.selected == 1
	mat.set_shader_parameter("water_turbidity",0.22 if depth.selected == 1 else 0.0)
	mat.set_shader_parameter("wind_chop",0.76 if storm.button_pressed else 0.0)
	mat.set_shader_parameter("wave_count",ship.wave_count())
	wake.setup(rings,$Ship/Hull.get_aabb(),mat,ship.global_transform)
	bow.setup(mat,wake)
	old = preload("res://scripts/reactive_water.gd").new()
	old.setup(mat,wake.rings,136.4)
	sync_view(0.0)

func _process(delta: float) -> void:
	if pause.button_pressed:
		return
	remainder += minf(delta,0.2)*120.0*(4.0 if Input.is_key_pressed(KEY_SHIFT) else 1.0)
	var ticks := floori(remainder)
	if ticks > 0:
		ship.advance_ticks(ticks)
		remainder -= ticks
		sync_view(ticks/120.0)

func sync_view(dt: float) -> void:
	var time: float = ship.simulation_time()
	var v: PackedFloat64Array = ship.wake_observations()
	$Barge.transform = ship.receiver_pose()
	mat.set_shader_parameter("show_foam",foam.button_pressed)
	mat.set_shader_parameter("depth_lines",lines.button_pressed)
	mat.set_shader_parameter("ship_world_to_local",ship.global_transform.affine_inverse())
	mat.set_shader_parameter("sim_time",time)
	if ship.coupled_water():
		patch.publish(ship,mat)
	else:
		wake.follow(ship.global_transform,dt,true,1e6)
		bow.sync(ship.global_transform,v[5],time,true,1e6)
		old.follow(ship.global_transform,dt,true,1e6,Vector2.ZERO)
	spray.sync(ship.slam_visual_events(),time,not foam.button_pressed)
	var arrival := "—" if v[0]<0.0 else "%.2f с" % v[0]
	readout.text = "Пароход 136 м    %05.1f с    %.2f м/с    курс %03.0f°     крен %+.2f°" % [time,v[5],rad_to_deg(v[8]),v[9]]
	readout.text += "\nБаржа    след %+.1f см    |η| ≥ 1 см в %s    крен %+.3f°    пик %.3f°" % [v[3]*100,arrival,v[4],v[1]]
	_camera()

func _camera() -> void:
	var focus: Vector3 = ship.position.lerp($Barge.position,0.42)
	if view.selected == 1:
		focus = ship.position
	elif view.selected == 2:
		focus = $Barge.position
	focus.y = 4.0
	var distance := radius
	if view.selected == 0:
		distance *= maxf(1.0,ship.position.distance_to($Barge.position)/128.0)
	camera.position = focus + distance*Vector3(sin(azimuth)*cos(pitch),sin(pitch),cos(azimuth)*cos(pitch))
	camera.look_at(focus)

func _exit_lab() -> void:
	get_tree().change_scene_to_file("res://scenes/main_menu.tscn")

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and event.button_mask & MOUSE_BUTTON_MASK_RIGHT:
		azimuth -= event.relative.x*0.006
		pitch = clampf(pitch+event.relative.y*0.005,0.05,1.53)
	elif event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			radius = maxf(10.0,radius/1.12)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			radius = minf(340.0,radius*1.12)
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_SPACE:
			pause.button_pressed = not pause.button_pressed
		elif event.keycode == KEY_ESCAPE:
			_exit_lab()
	_camera()
