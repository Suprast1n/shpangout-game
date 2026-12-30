extends Node3D
## Два ракурса одного опыта. Камера не меняет время, граф и поле волн.
const Trial := preload("res://scripts/hold_trial.gd")
const Volume := preload("res://scripts/loft_volume.gd")
const Optics := preload("res://scripts/sea_optics.gd")
const PAINT := Color("394954")
const STEEL := Color("26313b")
const PRIMER := Color("884433")
const MARK := Color("e4a957")
@onready var ship = $Ship
@onready var mat: ShaderMaterial = $Ocean.mesh.material.duplicate()
var water := ShaderMaterial.new()
var patch := preload("res://scripts/coupled_water.gd").new()
var pool := MeshInstance3D.new()
var plug: MeshInstance3D
var readout := Label.new()
var view := Button.new()
var seal := Button.new()
var pause := Button.new()
var cases := OptionButton.new()
var inside := false
var opening := -1
var remainder := 0.0

func _ready() -> void:
	ship.process_mode = Node.PROCESS_MODE_DISABLED
	$Sun.rotation_degrees = Vector3(-27,-65,0)
	$Sun.light_cull_mask = 5
	$Ocean.layers = 4
	$Sun.directional_shadow_max_distance = 36.
	var region := preload("res://scripts/coastal_region.gd").new()
	$Ocean.mesh = region.ocean_mesh(Vector2(36,36),288)
	region.free()
	Optics.use_surface(mat)
	$Ocean.material_override = mat
	Optics.sync_sky(mat,$WorldEnvironment.environment,1.)
	mat.set_shader_parameter("show_foam",false)
	mat.set_shader_parameter("wind_chop",0.26)
	water.shader = preload("res://shaders/inside_surface.gdshader")
	pool.material_override = water
	pool.layers = 2
	pool.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ship.add_child(pool)
	_build()
	_controls()
	restart()
	if opening >= 0:
		var hull: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(Trial.HULL))
		Volume.bind(Volume.rings_for(hull,ship.build_mesh(24),24),[mat,water])

func _plate(at: Vector3, size: Vector3, tint: Color) -> MeshInstance3D:
	var plate := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = size
	plate.mesh = box
	plate.position = at
	var paint := StandardMaterial3D.new()
	paint.albedo_color = tint
	paint.metallic = 0.32
	paint.roughness = 0.52
	plate.material_override = paint
	ship.add_child(plate)
	return plate

func _build() -> void:
	var p := Trial.LIP
	var h := Trial.SIZE.y
	var w := Trial.SIZE.x
	var side := (20.-w)*0.5
	var low := p.y-h/2.
	var high := p.y+h/2.
	_plate(Vector3(0,-0.025,0),Vector3(20,0.05,6),STEEL)
	_plate(Vector3(0,3.025,0),Vector3(20,0.05,6),PAINT)
	_plate(Vector3(0,1.5,-3),Vector3(20,3,0.05),PAINT)
	_plate(Vector3(0,low/2.,3),Vector3(20,low,0.05),PRIMER)
	_plate(Vector3(0,(3.+high)/2.,3),Vector3(20,3.-high,0.05),PAINT)
	for sign_ in [-1,1]:
		var x: float = sign_*(w+side)/2.
		_plate(Vector3(x,p.y,3),Vector3(side,h,0.05),PAINT)
		_plate(Vector3(10*sign_,1.5,0),Vector3(0.06,3,6),PAINT)
		_plate(Vector3(3.37*sign_,1.5,0),Vector3(0.07,3,6),PAINT)
		_plate(Vector3(sign_*(w/2.+0.035),p.y,3),Vector3(0.07,h,0.14),MARK)
		_plate(Vector3(0,p.y+sign_*(h/2.+0.035),3),Vector3(w+0.14,0.07,0.14),MARK)
		if sign_<0:
			_plate(Vector3(0,1.5,-2.95),Vector3(20,0.08,0.13),STEEL)
		_plate(Vector3(0,3.08,sign_*3.02),Vector3(20,0.16,0.15),STEEL)
		_plate(Vector3(0,2.62,sign_*3.03),Vector3(20,0.1,0.025),Color("eae1ca"))
		_plate(Vector3(0,2.32,sign_*2.92),Vector3(20,0.09,0.15),STEEL)
		for j in 12:
			var at := Vector3(sign_*(j+0.5)*0.84,1.5,2.885)
			_plate(at,Vector3(0.065,3,0.19),PAINT)
			_plate(at-Vector3(0,0,0.095),Vector3(0.14,3,0.04),STEEL)
			_plate(at+Vector3(0,1.405,-2.885),Vector3(0.12,0.18,6),STEEL)
			_plate(at+Vector3(0,0,0.148),Vector3(0.021,3,0.018),STEEL)
		for j in 3:
			_plate(Vector3(0,0.3+j*0.36,sign_*2.965),Vector3(20,0.043,0.065),STEEL)
	for j in 24:
		var mark := 0.14 if j%5==0 else 0.072
		_plate(Vector3(-0.74,j*0.1+0.15,3.032),Vector3(mark,0.018,0.01),Color("ece6d8"))
		_plate(Vector3(-0.74,j*0.1+0.15,2.969),Vector3(mark,0.018,0.01),Color("ece6d8"))
	for j in range(-3,4):
		_plate(Vector3(j,0.002,0),Vector3(0.016,0.004,6),Color("121f29"))
	plug = _plate(p,Vector3(w,h,0.055),Color("b7562e"))
	for i in [-1,1]:
		var light := OmniLight3D.new()
		ship.add_child(light)
		light.position = Vector3(i*1.65,2.44,1.66)
		light.light_color = Color("ffe4bc") if i<0 else Color("cde6ff")
		light.light_cull_mask = 3
		light.light_energy = 2.7
		light.omni_range = 5.6
		light.shadow_enabled = true
		_plate(light.position+Vector3.UP*0.18,Vector3(0.78,0.055,0.18),Color("ffedd6"))

func _controls() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var panel := PanelContainer.new()
	layer.add_child(panel)
	panel.position = Vector2(16,16)
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color("0d1925ed")
	bg.set_corner_radius_all(7)
	for i in 4:
		bg.set_content_margin(i,10)
	panel.add_theme_stylebox_override("panel",bg)
	var layout := VBoxContainer.new()
	panel.add_child(layout)
	var row := HFlowContainer.new()
	layout.add_child(row)
	for title in ["Открыто","Закрыто","Подпор из трюма"]:
		cases.add_item(title)
	cases.item_selected.connect(func(_i): restart())
	row.add_child(cases)
	var reset := Button.new()
	reset.text = "Сначала"
	reset.pressed.connect(restart)
	view.pressed.connect(func(): camera_inside(not inside))
	seal.text = "Пластырь"
	seal.pressed.connect(repair)
	pause.toggle_mode = true
	pause.text = "Пауза"
	pause.toggled.connect(func(on): pause.text = "Пуск" if on else "Пауза")
	var back := Button.new()
	back.text = "Меню"
	back.pressed.connect(func(): get_tree().change_scene_to_file("res://scenes/main_menu.tscn"))
	var stairs := Button.new()
	stairs.text = "Вода на трапе"
	stairs.pressed.connect(func(): get_tree().change_scene_to_file("res://scenes/stair_lab.tscn"))
	var wide := Button.new()
	wide.text = "Широкий трюм"
	wide.pressed.connect(func(): get_tree().change_scene_to_file("res://scenes/wide_hold.tscn"))
	var panel_lab := Button.new()
	panel_lab.text = "Переборка"
	panel_lab.pressed.connect(func(): get_tree().change_scene_to_file("res://scenes/panel_lab.tscn"))
	for button in [view,seal,pause,reset,stairs,wide,panel_lab,back]:
		button.focus_mode = Control.FOCUS_NONE
		row.add_child(button)
	readout.add_theme_color_override("font_color",Color("d6edf0"))
	readout.add_theme_font_size_override("font_size",15)
	layout.add_child(readout)

func _pack(values: PackedFloat32Array) -> PackedVector4Array:
	var packed := PackedVector4Array()
	for i in range(0,values.size(),4):
		packed.append(Vector4(values[i],values[i+1],values[i+2],values[i+3]))
	return packed

func restart() -> void:
	remainder = 0.
	patch.clear(mat)
	opening = Trial.start(ship,cases.selected)
	if opening < 0:
		readout.text = ship.last_error()
		set_process(false)
		return
	mat.set_shader_parameter("waves_a",_pack(ship.wave_uniforms_a()))
	mat.set_shader_parameter("waves_b",_pack(ship.wave_uniforms_b()))
	mat.set_shader_parameter("wave_count",ship.wave_count())
	mat.set_shader_parameter("height_scale",JSON.parse_string(ship.active_weather()).height*0.5)
	ship.advance_ticks(1)
	sync_view()

func repair() -> void:
	if not seal.disabled and ship.order_patch(opening,0.,0.):
		ship.advance_ticks(1)
		sync_view()

func camera_inside(on: bool) -> void:
	inside = on
	view.text = "За борт" if inside else "В трюм"
	if inside:
		$Camera.global_position = ship.to_global(Vector3(2.84,1.55,-0.88))
		$Camera.look_at(ship.to_global(Vector3(0,0.85,2.15)),ship.global_basis.y)
	else:
		var eye: Vector3 = ship.to_global(Vector3(-2.78,2.1,6.1))
		eye.y = 0.82
		$Camera.global_position = eye
		$Camera.look_at(ship.to_global(Vector3(0,1.48,3)))

func sync_view() -> void:
	var v: PackedFloat64Array = ship.opening_sample(opening)
	mat.set_shader_parameter("ship_world_to_local",ship.global_transform.affine_inverse())
	patch.publish(ship,mat)
	water.set_shader_parameter("sim_time",ship.simulation_time())
	water.set_shader_parameter("impacts",ship.flood_impacts())
	pool.mesh = ship.flood_mesh()
	plug.visible = v[1]<=0.
	var title := "Заделано" if cases.selected==Trial.OPEN and plug.visible else "Открыто"
	if cases.get_item_text(Trial.OPEN)!=title:
		cases.set_item_text(Trial.OPEN,title)
	seal.disabled = plug.visible
	camera_inside(inside)
	readout.text = "%05.2f с     Крен %+.2f°     Над порогом %.2f м     %+.1f л/с     Трюм %.1f л" % [
		ship.simulation_time(),rad_to_deg(ship.rotation.x),v[2],1000.*v[0],1000.*ship.flood_volume_m3()]

func _process(delta: float) -> void:
	if pause.button_pressed:
		return
	remainder += minf(delta,0.16)*120.
	var n := floori(remainder)
	if n>0:
		ship.advance_ticks(n)
		remainder -= n
		sync_view()

func _unhandled_key_input(event: InputEvent) -> void:
	if event.is_pressed() and not event.is_echo():
		match event.keycode:
			KEY_C: camera_inside(not inside)
			KEY_P: repair()
			KEY_SPACE: pause.button_pressed = not pause.button_pressed
			KEY_R: restart()
			KEY_ESCAPE: get_tree().change_scene_to_file("res://scenes/main_menu.tscn")
