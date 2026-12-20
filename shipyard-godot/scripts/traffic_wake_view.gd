extends Node3D
## Координаты парохода и возраст пакета берутся с одного тика ShipSim.
var _ship: Node
var _water: ShaderMaterial
var _boat := Node3D.new()
var navigation := preload("res://scripts/navigation_lights.gd").new()
var readout := Label.new()
var marker: Variant = null
var heading := Vector2.LEFT


func setup(source: Node, water: ShaderMaterial, column: Control) -> void:
	_ship=source
	_water=water
	_boat.name="PortPacket"
	_boat.rotation.y=PI
	_boat.scale=Vector3.ONE*0.20
	_boat.hide()
	add_child(_boat)
	var shell:=MeshInstance3D.new()
	shell.mesh=source.passing_mesh()
	shell.material_override=_finish(Color("#233448"))
	_boat.add_child(shell)
	_box(Vector3(89.0,4.0,18.6),Vector3(-6,19,0),Color("#cfd0c7"))
	_box(Vector3(32.0,4.2,15.2),Vector3(10,23,0),Color("#c1c6b8"))
	_box(Vector3(98.0,0.55,20.0),Vector3(-4,21.1,0),Color("#7f6550"))
	_box(Vector3(31.0,0.52,16.0),Vector3(10,25.5,0),Color("#89705a"))
	_box(Vector3(37.0,0.9,8.0),Vector3(57,18.5,0),Color("#514337"))
	for x: float in [1.0,9.0,17.0]:
		for z: float in [-7.65,7.65]:
			_box(Vector3(4.0,1.4,0.23),Vector3(x,23.4,z),Color("#354b59"))
	_cylinder(Vector3(-19,27.0,0),9.2,2.4,Color("#bf8a57"))
	_cylinder(Vector3(-19,31.7,0),1.2,2.42,Color("#2b3338"))
	for x: float in [-70.0,63.0]:
		_cylinder(Vector3(x,24.0,0),16.0,0.42,Color("#b28c65"))
	_boat.add_child(navigation)
	navigation.build_for_packet()
	readout.name="TrafficWakeReadout"
	readout.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	readout.hide()
	column.add_child(readout)


func sync(active: bool, viewer: Vector3) -> void:
	if not active:
		marker=null
		_boat.hide()
		readout.hide()
		_water.set_shader_parameter("traffic_clock",Vector4.ZERO)
		return
	var p: PackedFloat64Array=_ship.traffic_wake_report()
	if p.size()!=17:
		return
	_water.set_shader_parameter("traffic_path",Vector4(p[0],p[1],p[2],p[3]))
	_water.set_shader_parameter("traffic_shape",Vector4(p[10],p[11],p[12],p[13]))
	var shared: bool = _ship.coupled_water()
	_water.set_shader_parameter("traffic_clock",Vector4.ZERO if shared else Vector4(p[6],p[14],p[4],p[5]))
	heading=Vector2(p[2],p[3])
	var pose: Transform3D = _ship.traffic_water_pose() if shared else Transform3D.IDENTITY
	if pose==Transform3D.IDENTITY:
		pose = Transform3D(Basis(Vector3.UP,atan2(-heading.y,heading.x)),Vector3(p[7],p[16]-2.9,p[8]))
	_boat.transform=pose.scaled_local(Vector3.ONE*0.2)
	_boat.visible=p[9]>0.0
	if _boat.visible:
		navigation.sync(get_viewport().get_camera_3d())
	marker=Vector2(p[7],p[8]) if _boat.visible else null
	var near:=Vector2(viewer.x,viewer.z).distance_to(Vector2(p[7],p[8]))<245.0
	readout.visible=absf(p[15])>0.025 or (_boat.visible and near)
	readout.text="Кильватерная волна у борта" if absf(p[15])>0.025 else "Портовый пароход проходит мимо"


func _finish(color: Color) -> StandardMaterial3D:
	var finish:=StandardMaterial3D.new()
	finish.albedo_color=color
	finish.roughness=0.76
	return finish


func _box(size: Vector3, pos: Vector3, color: Color) -> void:
	var mesh:=BoxMesh.new()
	mesh.size=size
	mesh.material=_finish(color)
	_place(mesh,pos)


func _cylinder(pos: Vector3, height: float, radius: float, color: Color) -> void:
	var mesh:=CylinderMesh.new()
	mesh.height=height
	mesh.top_radius=radius*0.86
	mesh.bottom_radius=radius
	mesh.radial_segments=12
	mesh.material=_finish(color)
	_place(mesh,pos)


func _place(mesh: Mesh, pos: Vector3) -> void:
	var node:=MeshInstance3D.new()
	node.mesh=mesh
	node.position=pos
	_boat.add_child(node)
