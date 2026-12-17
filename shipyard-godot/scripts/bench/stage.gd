extends SubViewportContainer
## Камера и проекция курсора. Плоскость строительства перемещается независимо от среза.
const Grid := preload("res://scripts/bench/chunks.gd")
const Select := preload("res://scripts/bench/selection.gd")
signal action(button: int, hit: Dictionary, shift: bool)
signal hovered(at: Vector3i)
var viewport := SubViewport.new()
var camera := Camera3D.new()
var model := Grid.new()
var shell := MeshInstance3D.new()
var skin := ShaderMaterial.new()
var opaque := ShaderMaterial.new()
var guides := MeshInstance3D.new()
var grid := MeshInstance3D.new()
var ghost := MeshInstance3D.new()
var selected := MeshInstance3D.new()
var links := MeshInstance3D.new()
var dots := Node3D.new()
var marks := Node3D.new()
var yaw := -0.5
var pitch := 0.53
var target := Vector3(0,1.5,0)
var extent := 20.0
var deck_cm := 300
var plane := 300
var step := 25
var cut := Vector3i(2000,1000,1000)
var blocks: Array = []
var brush := Vector3i(25,25,25)
var building := true
var xray := false
var pick_inside := false
var visible_grid := true
var plane_only := false
var has_steel_shell := false
var show_cladding := true

func _ready() -> void:
	stretch = true
	size_flags_horizontal = SIZE_EXPAND_FILL
	size_flags_vertical = SIZE_EXPAND_FILL
	viewport.own_world_3d = true
	viewport.msaa_3d = Viewport.MSAA_2X
	add_child(viewport)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color("122132")
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("c1dcf3")
	env.ambient_light_energy = 0.64
	camera.environment = env
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.far = 6000
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-48,-34,0)
	sun.light_energy = 1.24
	for node in [camera,sun,shell,model,grid,guides,ghost,selected,links,dots,marks]:
		viewport.add_child(node)
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode cull_disabled;
#include "res://shaders/riveted_plating.gdshaderinc"
uniform vec3 cut;
uniform float opacity;
varying vec3 ship;
varying vec3 shell_normal;
void vertex(){
	ship = vec3(VERTEX.x,-VERTEX.z,VERTEX.y);
	shell_normal = vec3(NORMAL.x,-NORMAL.z,NORMAL.y);
}
void fragment(){
	if(any(greaterThan(ship,cut+vec3(0.0001)))) discard;
	ALBEDO = ship.z < 1.0 ? vec3(0.38,0.10,0.075) : vec3(0.14,0.32,0.48);
	if(abs(ship.z-1.0)<0.035) ALBEDO=vec3(0.92,0.65,0.26);
	if(riveted_steel) ALBEDO = steel_cladding(ALBEDO,ship,shell_normal);
	ROUGHNESS = 0.6;
	ALPHA = opacity;
}
"""
	skin.shader = shader
	opaque.shader = Shader.new()
	opaque.shader.code = shader.code.replace("ALPHA = opacity;","")

	shell.material_override = skin
	ghost.mesh = BoxMesh.new()
	ghost.material_override = _flat(Color("6cf6ba97"),true)
	ghost.hide()
	mouse_exited.connect(ghost.hide)
	resized.connect(_camera)
	_camera()

func _flat(color: Color, overlay := false) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = color
	if color.a < 1 or overlay:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.no_depth_test = overlay
	return m

func _camera() -> void:
	var direction := Vector3(sin(yaw)*cos(pitch),sin(pitch),cos(yaw)*cos(pitch))
	camera.position = target + direction*maxf(50,extent*2)
	camera.look_at(target)
	camera.size = extent*1.35*minf(1.0,maxf(0.25,size.y/maxf(1,size.x)))

func fit(length_m: float, z: float) -> void:
	extent = maxf(1,length_m)
	target = Vector3(0,z*0.5,0)
	_camera()

func _lines(node: MeshInstance3D, points: PackedVector3Array, color: Color, overlay := false) -> void:
	node.mesh = null
	if points.is_empty():
		return
	var arr := []
	arr.resize(Mesh.ARRAY_MAX)
	arr[Mesh.ARRAY_VERTEX] = points
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_LINES,arr)
	node.mesh = mesh
	node.material_override = _flat(color,overlay)

func _box(points: PackedVector3Array, box: AABB) -> void:
	for i in 8:
		var edge := box.get_endpoint(i)
		for k in 3:
			if edge[k] == box.position[k]:
				var end := edge
				end[k] = box.end[k]
				points.append(Grid.pos(edge))
				points.append(Grid.pos(end))

func update_grid() -> void:
	grid.visible = visible_grid
	if not visible_grid:
		return
	var pts := PackedVector3Array()
	# На общем плане показываем крупные деления, не меняя снап деталей.
	var half_span := extent*75.0
	var spacing := step*maxi(1,ceili(half_span/(step*100.0)))
	var n := clampi(ceili(half_span/spacing),6,100)
	var cx := roundi(target.x*100.0/spacing)*spacing
	var cy := roundi(-target.z*100.0/spacing)*spacing
	var edge := n*spacing
	for i in range(-n,n+1):
		var d := i*spacing
		pts.append(Grid.pos(Vector3(cx-edge,cy+d,plane)))
		pts.append(Grid.pos(Vector3(cx+edge,cy+d,plane)))
		pts.append(Grid.pos(Vector3(cx+d,cy-edge,plane)))
		pts.append(Grid.pos(Vector3(cx+d,cy+edge,plane)))
	_lines(grid,pts,Color("79acd31e"))

func set_cladding_visible(visible_in_editor: bool) -> void:
	show_cladding = visible_in_editor
	skin.set_shader_parameter("riveted_steel",show_cladding and has_steel_shell)
	opaque.set_shader_parameter("riveted_steel",show_cladding and has_steel_shell)

func geometry(hull: Dictionary, mesh: ArrayMesh) -> void:
	shell.mesh = mesh
	has_steel_shell = mesh != null and not hull.frames.is_empty() and hull.frames.all(
		func(f): return f.get("material",{}).get("name","") == "Сталь")
	set_cladding_visible(show_cladding)
	var pts := PackedVector3Array()
	for f in hull.frames:
		for i in f.section.size():
			var a: Dictionary = f.section[i-1]
			var b: Dictionary = f.section[i]
			pts.append(Vector3(f.station,a.y,-a.x))
			pts.append(Vector3(f.station,b.y,-b.x))
	for p in hull.get("parts",[]):
		var a := Vector3(p.a[0],p.a[1],p.a[2])*100
		var b := Vector3(p.b[0],p.b[1],p.b[2])*100
		_box(pts,AABB(a,(b-a).max(Vector3.ONE*4)))
	_lines(guides,pts,Color("90c5d889"))
	update_grid()

func _dot(parent: Node3D, p: Vector3, color: Color, radius: float) -> void:
	var ball := MeshInstance3D.new()
	ball.mesh = SphereMesh.new()
	ball.scale = Vector3.ONE*radius*2
	ball.material_override = _flat(color,true)
	ball.position = p
	parent.add_child(ball)

func centers(report: Dictionary) -> void:
	for child in marks.get_children():
		child.queue_free()
	if report.is_empty():
		return
	for k in ["cg","cb"]:
		var p: Array = report[k]
		_dot(marks,Vector3(p[0],p[2],-p[1]),Color("ffb454") if k=="cg" else Color("4aeeff"),extent*0.009)

func update_model(data: Dictionary, ids: Array, channel: String) -> void:
	blocks = data.blocks
	step = data.step_cm
	model.sync(blocks,cut)
	model.xray(xray or channel!="")
	shell.material_override = skin if xray or channel!="" or plane < deck_cm else opaque
	opaque.set_shader_parameter("cut",Vector3(cut)*0.01)
	skin.set_shader_parameter("cut", Vector3(cut)*0.01)
	skin.set_shader_parameter("opacity",0.15)
	guides.visible = xray
	var pts := PackedVector3Array()
	var group := blocks.filter(func(b):return int(b.id) in ids)
	if not group.is_empty():
		_box(pts,Select.bounds(group).grow(1))
	_lines(selected,pts,Color("ffcc69"),true)
	for child in dots.get_children():
		child.queue_free()
	pts.clear()
	if not channel.is_empty():
		var ports := {}
		for b in blocks:
			if b.kind in ["block","solid","girder","beam","webframe","pillar","decor"]:
				continue
			var center := Grid.pos(Vector3(Grid.xyz(b.at))+Vector3(Grid.xyz(b.size))*0.5)
			ports[int(b.id)] = center
			_dot(dots,center,Color("69eabb"),extent*0.006)
		for l in data.links:
			if l.channel == channel and ports.has(int(l.a)) and ports.has(int(l.b)):
				pts.append(ports[int(l.a)])
				pts.append(ports[int(l.b)])
	_lines(links,pts,Color("72ffd1"),true)
	ghost.hide()

func pick(pixel: Vector2) -> Dictionary:
	var o := camera.project_ray_origin(pixel)
	var d := camera.project_ray_normal(pixel)
	var origin := Vector3(o.x,-o.z,o.y)*100
	var dir := Vector3(d.x,-d.z,d.y)
	var hit := {"id":-1, "face":-1}
	var best := INF
	var at := Vector3.ZERO
	for b in blocks:
		var low := Grid.xyz(b.at)
		var high := (low+Grid.xyz(b.size)).min(cut)
		if low.x>=high.x or low.y>=high.y or low.z>=high.z:
			continue
		var box := AABB(Vector3(low),Vector3(high-low))
		var p = box.intersects_ray(origin,dir)
		if p == null:
			continue
		var distance := origin.distance_squared_to(p)
		# В рентгене выбираем элементы за полупрозрачной обшивкой.
		if pick_inside and b.kind in ["solid","block"]:
			distance += 1.0e14
		if distance>=best:
			continue
		best = distance
		var local: Vector3 = (p-box.get_center())/box.size
		var k := local.abs().max_axis_index()
		hit.id = int(b.id)
		hit.face = k*2+int(local[k]>0)
		at = ((p-dir*0.01)/step).floor()*step
		at[k] = high[k] if local[k]>0 else low[k]-brush[k]
	if hit.id < 0 or (plane_only and building):
		if absf(dir.z)<0.00001:
			return {}
		var t := (plane-origin.z)/dir.z
		if t<=0:
			return {}
		at = ((origin+t*dir)/step).floor()*step
		at.z = plane
	hit.at = Vector3i(at)
	return hit

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		if event.button_mask & MOUSE_BUTTON_MASK_RIGHT:
			yaw -= event.relative.x*0.008
			pitch = clampf(pitch+event.relative.y*0.008,-1.54,1.54)
			_camera()
			ghost.hide()
			return
		if event.button_mask & MOUSE_BUTTON_MASK_MIDDLE:
			target += (camera.basis.y*event.relative.y-camera.basis.x*event.relative.x)*camera.size/maxf(1,size.y)
			_camera()
			update_grid()
			return
		var hit := pick(event.position)
		ghost.visible = building and not hit.is_empty()
		if not hit.is_empty():
			ghost.position = Grid.pos(Vector3(hit.at)+Vector3(brush)*0.5)
			ghost.scale = Grid.pos(Vector3(brush)).abs()
			hovered.emit(hit.at)
	if event is InputEventMouseButton and event.pressed:
		if event.button_index in [MOUSE_BUTTON_WHEEL_UP,MOUSE_BUTTON_WHEEL_DOWN]:
			extent = clampf(extent*(0.84 if event.button_index==MOUSE_BUTTON_WHEEL_UP else 1.0/0.84),0.25,2000)
			_camera()
			update_grid()
		elif event.button_index == MOUSE_BUTTON_LEFT:
			var hit := pick(event.position)
			if not hit.is_empty():
				action.emit(event.button_index,hit,event.shift_pressed)
