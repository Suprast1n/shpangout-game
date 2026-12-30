extends SubViewportContainer
## Камера в принимающем отсеке. И часы, и сетка воды принадлежат опыту.
signal change_angle
const Grid := preload("res://scripts/bench/chunks.gd")
const WallSkin := preload("res://scripts/wall_skin.gd")
const Trial := preload("res://scripts/brace_trial.gd")
const WATER := preload("res://shaders/inside_surface.gdshader")
var light := preload("res://scripts/hold_light.gd").new()
var skin := WallSkin.new()
var camera := Camera3D.new()
var water := MeshInstance3D.new()
var liquid := ShaderMaterial.new()
var ship

func setup(trial,mm: int) -> void:
	_build(trial.ship,JSON.parse_string(Trial.blueprint(mm)))

func _build(sim,design: Dictionary) -> void:
	ship = sim
	stretch = true
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var viewport := SubViewport.new()
	viewport.own_world_3d = true
	viewport.msaa_3d = Viewport.MSAA_2X
	viewport.render_target_update_mode = SubViewport.UPDATE_WHEN_VISIBLE
	add_child(viewport)
	var stage := Node3D.new()
	viewport.add_child(stage)
	var world := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color("101e24")
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("a8c6d1")
	env.ambient_light_energy = 0.47
	world.environment = env
	stage.add_child(world)
	var grid := Grid.new()
	stage.add_child(grid)
	stage.add_child(skin)
	skin.setup(ship,design,grid)
	_enclose(stage)
	liquid.shader = WATER
	liquid.set_shader_parameter("thin_film",true)
	liquid.set_shader_parameter("hold_base",light.floor_y)
	water.material_override = liquid
	stage.add_child(water)
	camera.near = .016
	camera.fov = 63.
	stage.add_child(camera)
	angle(false)

func _enclose(stage: Node3D) -> void:
	# Границы приёмного отсека испытательного чертежа, верх настила на z=0.
	_box(stage,Vector3(.5,1.5,-3.04),Vector3(1.,3.,.08),Color("435b60"))
	_box(stage,Vector3(1.04,1.5,0.),Vector3(.08,3.,6.),Color("435b60"))
	_box(stage,Vector3(.5,3.04,0.),Vector3(1.,.08,6.),Color("50646a"))
	for i in 3:
		_box(stage,Vector3(.17+.33*i,1.5,-2.98),Vector3(.045,3.,.04),Color("354245"))
	_deck(stage,1.,0.)
	_light(stage,Vector3(.69,2.1,.4),Color("ffe0aa"),1.52,true)
	_light(stage,Vector3(.64,1.44,-1.94),Color("a7dbff"),.95,false)

func _deck(stage: Node3D,length: float,base: float,start:=0.) -> void:
	light.floor_y = base
	var floor_mesh := MeshInstance3D.new()
	var deck := PlaneMesh.new()
	deck.size = Vector2(length,6.)
	floor_mesh.mesh = deck
	deck.center_offset = Vector3(start+.5*length,base,0.)
	light.floor_mat = ShaderMaterial.new()
	light.floor_mat.shader = preload("res://shaders/inner_deck.gdshader")
	light.floor_mat.set_shader_parameter("hold_floor",true)
	floor_mesh.material_override = light.floor_mat
	stage.add_child(floor_mesh)

func _light(stage: Node3D,p: Vector3,tint: Color,power: float,shadows: bool) -> void:
	var lamp := OmniLight3D.new()
	lamp.light_color = tint
	lamp.light_energy = power
	lamp.position = p
	lamp.omni_range = 4.
	lamp.shadow_enabled = shadows
	lamp.shadow_bias = .015
	stage.add_child(lamp)

func _box(stage: Node3D,p: Vector3,extent: Vector3,ink: Color) -> void:
	var node := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = extent
	var mat := StandardMaterial3D.new()
	mat.albedo_color = ink
	node.material_override = mat
	node.position = p
	node.mesh = box
	stage.add_child(node)

func angle(low: bool) -> void:
	camera.position = Vector3(.89,.51,.58) if low else Vector3(.94,1.13,1.38)
	camera.look_at(Vector3(0.,.24,-.55) if low else Vector3(0.,.88,.27))

func refresh() -> void:
	skin.refresh()
	var now: float = ship.simulation_time()
	var hits: PackedVector4Array = ship.flood_impacts()
	liquid.set_shader_parameter("sim_time",now)
	liquid.set_shader_parameter("impacts",hits)
	light.update(now,hits,liquid)
	water.mesh = ship.flood_mesh()

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index==MOUSE_BUTTON_LEFT:
		change_angle.emit()
		accept_event()
