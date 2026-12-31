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
var fasteners := preload("res://scripts/bench/rivet_view.gd").new()
var guides := MeshInstance3D.new()
var decks := preload("res://scripts/deck_surface.gd").new()
var fittings := preload("res://scripts/bench/fixtures.gd").new()
var frame_profiles := preload("res://scripts/bench/loft_members.gd").new()
var grid := MeshInstance3D.new()
var ghost := MeshInstance3D.new()
var selected := MeshInstance3D.new()
var links := MeshInstance3D.new()
var dots := Node3D.new()
var marks := Node3D.new()
var handles: Control
var manual
var spans := preload("res://scripts/bench/span_mesh.gd").new()
var placement: Callable
var orbit := true
var drag := {}
var stretch_axis := -1 # −2 отключено, −1 плоскость, 0…2 ось профиля
var square := false
var drag_start := Vector2.ZERO
var grid_center := Vector2.ZERO
var distance_m := 12.0
signal measured(dims: Vector3i)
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
var is_shell_preview := false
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
	camera.set_perspective(58.0,0.015,6000.0)
	focus_mode = Control.FOCUS_CLICK
	camera.far = 6000
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-48,-34,0)
	sun.light_energy = 1.24
	for node in [camera,sun,shell,model,spans,grid,guides,decks,fittings,frame_profiles,ghost,selected,links,dots,marks]:
		viewport.add_child(node)
	shell.add_child(fasteners)
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode cull_disabled;
#include "res://shaders/riveted_plating.gdshaderinc"
uniform vec3 cut;
uniform float opacity;
uniform bool custom_paint = false;
uniform float hull_paint_line = 1.0;
uniform vec4 hull_upper : source_color;
uniform vec4 hull_lower : source_color;
varying vec3 ship;
varying vec3 shell_normal;
void vertex(){
	ship = vec3(VERTEX.x,-VERTEX.z,VERTEX.y);
	shell_normal = vec3(NORMAL.x,-NORMAL.z,NORMAL.y);
}
void fragment(){
	if(any(greaterThan(ship,cut+vec3(0.0001)))) discard;
	ALBEDO = ship.z < 1.0 ? vec3(0.38,0.10,0.075) : vec3(0.14,0.32,0.48);
	if (custom_paint) ALBEDO = ship.z < hull_paint_line ? hull_lower.rgb : hull_upper.rgb;
	else if(abs(ship.z-1.0)<0.035) ALBEDO=vec3(0.92,0.65,0.26);
	ROUGHNESS = 0.6;
	if(UV.x>0.5) ALBEDO=vec3(0.35,0.39,0.43);
	if(riveted_steel){ ALBEDO=shell_plate(ALBEDO,ship,shell_normal,VERTEX,UV.x,UV2,NORMAL,ROUGHNESS); METALLIC=0.36; }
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
	visibility_changed.connect(cancel_drag)
	get_window().focus_exited.connect(cancel_drag)
	_camera()

func _flat(color: Color, overlay := false) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = color
	if color.a < 1 or overlay:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.no_depth_test = overlay
	return m

func _direction() -> Vector3:
	return Vector3(sin(yaw)*cos(pitch),sin(pitch),cos(yaw)*cos(pitch))

func _camera() -> void:
	distance_m = extent * 0.66 / tan(deg_to_rad(camera.fov*0.5)) / minf(1.7,maxf(0.5,size.x/maxf(1,size.y)))
	camera.position = target + _direction()*distance_m
	camera.look_at_from_position(camera.position,target)

func fit(length_m: float, z: float) -> void:
	cancel_drag()
	extent = maxf(1,length_m)
	target = Vector3(0,z*0.5,0)
	_camera()
	update_grid()

func fit_blocks(box: AABB) -> void:
	cancel_drag()
	target=Grid.pos(box.get_center())
	extent=maxf(1,box.size.length()*0.01)
	_camera()
	# Оставляем поля в перспективе даже для ближайшего к камере угла.
	var slope := tan(deg_to_rad(camera.fov*0.5))*0.89
	var aspect := maxf(0.5,size.x/maxf(1,size.y))
	distance_m=0.25
	for i in 8:
		var corner := camera.basis.inverse()*(Grid.pos(box.get_endpoint(i))-target)
		distance_m=maxf(distance_m,corner.z+maxf(absf(corner.y),absf(corner.x)/aspect)/slope)
	camera.position=target+_direction()*distance_m
	update_grid()

func _move(delta: Vector3) -> void:
	camera.position += delta
	target += delta
	if (Vector2(camera.position.x,camera.position.z)-grid_center).length() > extent*0.25:
		update_grid()

func _process(dt: float) -> void:
	if handles and (handles.index >= 0 or handles.pending_station>=0 or handles.paint_start.x>=0):
		return
	if orbit or not is_visible_in_tree() or not drag.is_empty() or not get_window().has_focus():
		return
	var focus := get_viewport().gui_get_focus_owner()
	if focus is LineEdit or focus is TextEdit or not Rect2(Vector2.ZERO,size).has_point(get_local_mouse_position()):
		return
	if Input.is_key_pressed(KEY_CTRL) or Input.is_key_pressed(KEY_ALT):
		return
	var v := Vector3(int(Input.is_physical_key_pressed(KEY_D))-int(Input.is_physical_key_pressed(KEY_A)),
		int(Input.is_physical_key_pressed(KEY_E))-int(Input.is_physical_key_pressed(KEY_Q)),
		int(Input.is_physical_key_pressed(KEY_S))-int(Input.is_physical_key_pressed(KEY_W)))
	if not v.is_zero_approx():
		_move((camera.basis.x*v.x+Vector3.UP*v.y+camera.basis.z*v.z).normalized()*dt*(15.0 if Input.is_key_pressed(KEY_SHIFT) else 3.0))
		_preview(get_local_mouse_position())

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
	grid_center = Vector2(camera.position.x,camera.position.z)
	var anchor := target if orbit else camera.position-_direction()*clampf((camera.position.y-plane*0.01)/maxf(0.1,_direction().y),0.0,distance_m)
	var cx := roundi(anchor.x*100.0/spacing)*spacing
	var cy := roundi(-anchor.z*100.0/spacing)*spacing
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
	fasteners.visible = show_cladding
	spans.plating(show_cladding)
	skin.set_shader_parameter("riveted_steel",show_cladding and has_steel_shell)
	opaque.set_shader_parameter("riveted_steel",show_cladding and has_steel_shell)


const BARE_STEEL := "41464b"

static func has_all_steel_frames(hull: Dictionary) -> bool:
	var frames: Array = hull.get("frames",[])
	return not frames.is_empty() and frames.all(
		func(f): return f.get("material",{}).get("name","")=="Сталь")

func geometry(hull: Dictionary, mesh: ArrayMesh, bridge=null, json := "") -> void:
	shell.mesh = mesh
	frame_profiles.rebuild(hull,bridge,json)
	model.beams=frame_profiles.beams
	fittings.rebuild(hull)
	fasteners.rebuild(hull, bridge, json)
	is_shell_preview = hull.has("lofted_shell") and not hull.lofted_shell
	has_steel_shell = not is_shell_preview and mesh != null and has_all_steel_frames(hull)
	set_cladding_visible(show_cladding)
	set_hull_colors(skin,hull)
	set_hull_colors(opaque,hull)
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

static func set_hull_colors(mat: ShaderMaterial, hull: Dictionary) -> void:
	mat.set_shader_parameter("steel_wear",float(hull.get("steel_wear",0))*0.01)
	var paint: Array = hull.get("shell_paint",[])
	if paint.is_empty() and has_all_steel_frames(hull):
		paint=[BARE_STEEL,BARE_STEEL]
	var active := paint.size()==2
	mat.set_shader_parameter("custom_paint",active)
	if active:
		mat.set_shader_parameter("hull_upper",Color(paint[0]))
		mat.set_shader_parameter("hull_lower",Color(paint[1]))
		var bottom := INF
		var top := -INF
		for f in hull.frames:
			for p in f.section:
				bottom=minf(bottom,p.y)
				top=maxf(top,p.y)
		mat.set_shader_parameter("hull_paint_line",lerpf(bottom,top,0.4))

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
	model.sync(blocks,cut,{},data.links)
	spans.section(cut,xray or channel!="")
	model.xray(xray or channel!="")
	shell.material_override = skin if (handles and handles.toggle.button_pressed) or is_shell_preview or xray or channel!="" or plane < deck_cm else opaque
	fasteners.clip(Vector3(cut)*0.01)
	opaque.set_shader_parameter("cut",Vector3(cut)*0.01)
	skin.set_shader_parameter("cut", Vector3(cut)*0.01)
	skin.set_shader_parameter("opacity", 0.19 if is_shell_preview else 0.15)
	guides.visible = xray
	frame_profiles.visible = is_shell_preview or xray or (handles and (handles.toggle.button_pressed or (handles.plating.button_pressed and not handles.rivet.toggle.button_pressed)))
	var pts := PackedVector3Array()
	var group := blocks.filter(func(b):return int(b.id) in ids)
	if group.size()==1 and model.beams.has(str(int(group[0].id))):
		pts=Grid.DeckBeam.outline(model.beams[str(int(group[0].id))],group[0].size[2]*0.01)
	elif not group.is_empty():
		_box(pts,Select.bounds(group).grow(1))
	_lines(selected,pts,Color("ffcc69"),true)
	for child in dots.get_children():
		child.queue_free()
	pts.clear()
	if not channel.is_empty():
		var ports := {}
		for b in blocks:
			if b.kind in ["block","solid","keel","girder","beam","webframe","pillar","decor"]:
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

func pick(pixel: Vector2, ignore_plane := false) -> Dictionary:
	var o := camera.project_ray_origin(pixel)
	var d := camera.project_ray_normal(pixel)
	var origin := Vector3(o.x,-o.z,o.y)*100
	var dir := Vector3(d.x,-d.z,d.y)
	var hit := {"id":-1, "face":-1}
	var best := INF
	var at := Vector3.ZERO
	for b in blocks:
		if model.beams.has(str(int(b.id))):
			var node=model.meshes.get("arch%d"%b.id)
			if not node: continue
			var arch:Dictionary=Grid.DeckBeam.pick(node.mesh,o,d)
			if arch.is_empty(): continue
			var distance:=origin.distance_squared_to(arch.point)
			if distance<best:
				best=distance
				hit.id=int(b.id)
				hit.face=arch.face
				at=((arch.point-dir*0.01)/step).floor()*step
			continue
		var low := Grid.xyz(b.at)
		var high := (low+Grid.xyz(b.size)).min(cut)
		if low.x>=high.x or low.y>=high.y or low.z>=high.z:
			continue
		var box := AABB(Vector3(low),Vector3(high-low))
		# Undo the post shear before ray testing the original upright box.
		var shear := Vector3.ZERO
		if b.has("tip"):
			shear=Vector3(b.tip[0],b.tip[1],0)/float(b.size[2])
		var start := origin-shear*(origin.z-low.z)
		var p = box.intersects_ray(start,dir-shear*dir.z)
		if p == null or box.has_point(start):
			continue
		var local: Vector3 = (p-box.get_center())/box.size
		var shift: Vector3=shear*(p.z-low.z)
		p+=shift
		var distance := origin.distance_squared_to(p)
		# В рентгене выбираем элементы за полупрозрачной обшивкой.
		if pick_inside and b.kind in ["solid","block"]:
			distance += 1.0e14
		if distance>=best:
			continue
		best = distance
		var k := local.abs().max_axis_index()
		hit.id = int(b.id)
		hit.face = k*2+int(local[k]>0)
		at = ((p-dir*0.01)/step).floor()*step
		at[k] = (high[k] if local[k]>0 else low[k]-brush[k])+roundi(shift[k])
	if hit.id < 0 or (plane_only and building and not ignore_plane):
		hit.face = -1
		hit.id = -1
		if absf(dir.z)<0.00001:
			return {}
		var t := (plane-origin.z)/dir.z
		if t<=0:
			return {}
		at = ((origin+t*dir)/step).floor()*step
		at.z = plane
	hit.at = Vector3i(at)
	return hit

func cancel_drag() -> void:
	drag.clear()
	ghost.hide()

func _point(pixel: Vector2, axis: int, value: float) -> Variant:
	var ray := camera.project_ray_normal(pixel)
	var dir := Vector3(ray.x,-ray.z,ray.y)
	var o := camera.position
	var start := Vector3(o.x,-o.z,o.y)*100.0
	if absf(dir[axis])<0.0001:
		return null
	var t := (value-start[axis])/dir[axis]
	return start+dir*t if t>0 else null

func _drag_hit(pixel: Vector2) -> Dictionary:
	var hit := drag.duplicate()
	if drag_start.distance_to(pixel)<4.0:
		return hit
	var k := 2 if hit.face<0 else int(hit.face)>>1
	var at: Vector3i = hit.at
	var dims := brush
	if stretch_axis>=0:
		# Плоскость через начало балки, содержащая её продольную ось.
		var ray := camera.project_ray_normal(drag_start)
		var d := Vector3(ray.x,-ray.z,ray.y).abs()
		d[stretch_axis] = 0
		if d.length()<0.03:
			return {}
		k = d.max_axis_index()
	if stretch_axis>=0 and int(hit.face)>=0 and (int(hit.face)>>1)==stretch_axis:
		var backwards := int(hit.face)%2==0
		if backwards:
			at[stretch_axis]+=brush[stretch_axis]-step
	var level := float(at[k])
	if stretch_axis<0 and hit.face>=0 and int(hit.face)%2==0:
		level += brush[k]
	var start = _point(drag_start,k,level)
	var end = _point(pixel,k,level)
	if start==null or end==null:
		return {}
	var delta: Vector3 = end-start
	for axis in 3:
		if axis==k or (stretch_axis>=0 and axis!=stretch_axis):
			continue
		var units := roundi(delta[axis]/step)
		if axis==stretch_axis and hit.face>=0 and (int(hit.face)>>1)==axis:
			units = absi(units)*(-1 if int(hit.face)%2==0 else 1)
		var base := step if stretch_axis>=0 else brush[axis]
		dims[axis] = base+absi(units)*step
		at[axis] += mini(0,units*step)
	if square and stretch_axis<0:
		var a := (k+1)%3
		var b := (k+2)%3
		var side := maxi(dims[a],dims[b])
		for axis in [a,b]:
			at[axis]=drag.at[axis]+(brush[axis]-side if delta[axis]<0 else 0)
			dims[axis]=side
	hit.at = at
	hit.dims = dims
	return hit

func _preview(pixel: Vector2) -> void:
	if manual and manual.active():
		manual.preview(pixel)
		return
	if handles and handles.plating.button_pressed:
		return
	if handles and handles.toggle.button_pressed:
		return
	var hit := pick(pixel) if drag.is_empty() else _drag_hit(pixel)
	ghost.visible = building and not hit.is_empty()
	if not hit.is_empty():
		var dims: Vector3i = hit.get("dims",brush)
		ghost.position = Grid.pos(Vector3(hit.at)+Vector3(dims)*0.5)
		ghost.scale = Grid.pos(Vector3(dims)).abs()
		if drag.is_empty():
			hovered.emit(hit.at)
		else:
			measured.emit(dims)

func _input(event: InputEvent) -> void:
	if manual and manual.active() and event is InputEventKey and event.pressed and event.keycode==KEY_ESCAPE:
		manual.reset()
		get_viewport().set_input_as_handled()
		return
	if handles and (handles.index >= 0 or handles.pending_station>=0 or handles.paint_start.x>=0) and event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		handles.cancel()
		get_viewport().set_input_as_handled()
	if not drag.is_empty() and event is InputEventKey and event.pressed and event.keycode==KEY_ESCAPE:
		cancel_drag()
		get_viewport().set_input_as_handled()

func _gui_input(event: InputEvent) -> void:
	if manual and manual.active() and event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_LEFT:
		if event.pressed:
			grab_focus()
			manual.click(event.position)
		return
	if placement.is_valid() and event is InputEventMouseButton and event.pressed and event.button_index==MOUSE_BUTTON_LEFT:
		placement.call(event.position)
		return
	if handles and handles.handle(event):
		return
	if event is InputEventMouseMotion:
		if not drag.is_empty():
			square = event.shift_pressed
			_preview(event.position)
			return
		if event.button_mask & MOUSE_BUTTON_MASK_RIGHT:
			yaw -= event.relative.x*0.006
			pitch = clampf(pitch+event.relative.y*0.006,-1.54,1.54)
			if orbit:
				camera.position = target + _direction()*distance_m
			else:
				target = camera.position - _direction()*distance_m
			camera.look_at(target)
			ghost.hide()
			return
		if event.button_mask & MOUSE_BUTTON_MASK_MIDDLE:
			_move((camera.basis.y*event.relative.y-camera.basis.x*event.relative.x)*distance_m/maxf(1,size.y))
			return
		_preview(event.position)
	if not event is InputEventMouseButton:
		return
	if event.button_index==MOUSE_BUTTON_RIGHT and event.pressed:
		cancel_drag()
		grab_focus()
	elif event.button_index==MOUSE_BUTTON_LEFT and not event.pressed and not drag.is_empty():
		square = event.shift_pressed
		var hit := _drag_hit(event.position)
		cancel_drag()
		if not hit.is_empty() and Rect2(Vector2.ZERO,size).has_point(event.position):
			action.emit(MOUSE_BUTTON_LEFT,hit,event.shift_pressed)
	elif event.pressed and drag.is_empty():
		if event.button_index in [MOUSE_BUTTON_WHEEL_UP,MOUSE_BUTTON_WHEEL_DOWN]:
			var sign_zoom := 1.0 if event.button_index==MOUSE_BUTTON_WHEEL_UP else -1.0
			if orbit:
				distance_m = clampf(distance_m*pow(0.85,sign_zoom),0.05,4500)
				camera.position = target + _direction()*distance_m
			else:
				var ray := camera.project_ray_normal(event.position)
				var amount := 0.12 if event.ctrl_pressed else (4.0 if event.shift_pressed else 0.65)
				_move(ray*amount*sign_zoom)
			_preview(event.position)
		elif event.button_index == MOUSE_BUTTON_LEFT:
			var hit := pick(event.position)
			if not hit.is_empty():
				if building and stretch_axis!=-2:
					square = event.shift_pressed
					drag = hit
					drag_start = event.position
					_preview(event.position)
				else:
					action.emit(event.button_index,hit,event.shift_pressed)
