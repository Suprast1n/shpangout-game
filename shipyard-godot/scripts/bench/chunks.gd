extends Node3D
## Чертёж в сантиметрах (X в нос, Y вправо, Z вверх).
## Блоки хранятся разреженно. Участки по 4 м обновляются независимо.
const CHUNK := 400
const DriveMesh := preload("res://scripts/bench/propulsion_mesh.gd")
const DeckBeam=preload("res://scripts/bench/deck_beam.gd")
var beams:Dictionary={}
var drives := {}
var meshes := {}
var joints := {}
var cache := {}
var material := ShaderMaterial.new()
var rebuilt := 0
var glass := ShaderMaterial.new()
var translucent := ShaderMaterial.new()
var bilges:=preload("res://scripts/bench/bilge_mesh.gd").new()
var pipes:=preload("res://scripts/bench/steam_pipes.gd").new()
var rounded := preload("res://scripts/bench/steamer_fittings.gd").new()

static func xyz(v: Array) -> Vector3i:
	return Vector3i(int(v[0]), int(v[1]), int(v[2]))

static func pos(v: Vector3) -> Vector3:
	return Vector3(v.x,v.z,-v.y)*0.01

static func array(v: Vector3i) -> Array:
	return [v.x,v.y,v.z]

# Первая горизонтальная ось детали указывает, в какую сторону вести подъём.
static func stair_direction(b: Dictionary) -> int:
	var code := int(b.axes[0])
	if absi(code) != 3:
		return code
	var size := xyz(b.size)
	return 1 if size.x >= size.y else 2

func _stairs(b: Dictionary, low: Vector3i, high: Vector3i) -> Array:
	var result := []
	var direction := stair_direction(b)
	var axis := absi(direction)-1
	var upper := xyz(b.at)+xyz(b.size)
	var run := upper[axis]-low[axis]
	var rise := upper.z-low.z
	var count := clampi(ceili(rise / 18.),1,mini(48,run))
	for i in count:
		var a := low
		var end := high
		var first := roundi(float(run*i)/count)
		var last := roundi(float(run*(i+1))/count)
		a[axis] += first if direction > 0 else run-last
		end[axis] = mini(high[axis],low[axis]+(last if direction > 0 else run-first))
		end.z = mini(high.z,low.z+roundi(float(rise*(i+1))/count))
		if (end-a).x>0 and (end-a).y>0 and end.z>a.z:
			result.append([a,end,b.colors,b.glow,a,end])
	return result

func _init() -> void:
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode cull_disabled;
void fragment() {
	ALBEDO = pow(COLOR.rgb,vec3(2.2));
	ROUGHNESS = 0.63;
	EMISSION = ALBEDO * COLOR.a * 0.55;
}
"""
	material.shader = shader
	var see_through := Shader.new()
	see_through.code = shader.code.replace("ROUGHNESS = 0.63;", "ROUGHNESS = 0.63; ALPHA = 0.2;")
	translucent.shader = see_through
	var pane := Shader.new()
	pane.code = shader.code.replace("ROUGHNESS = 0.63;", "ROUGHNESS = 0.15; ALPHA = 0.28;")
	glass.shader = pane
	rounded.name="RoundedDeckFittings"
	add_child(rounded)
	add_child(pipes)
	add_child(bilges)

func xray(on: bool) -> void:
	for key in meshes:
		if str(key).begins_with("glass"):
			continue
		meshes[key].material_override = translucent if on and (key is Vector3i or str(key).begins_with("large")) else material

func inspect_shell(layer: Material) -> void:
	for key in meshes:
		if key is String and key.begins_with("shell"):
			meshes[key].material_override = layer if layer else material

func sync(blocks: Array, cut: Vector3i, shell_ids := {}, connections:Array=[]) -> void:
	pipes.rebuild(blocks,connections,cut)
	bilges.rebuild(blocks,connections,cut)
	var buckets := {}
	var shear := {}
	var moving := {}
	var machinery := {}
	var styled: Array = []
	for b in blocks:
		if beams.has(str(int(b.id))):
			buckets["arch%d"%b.id]=[b,beams[str(int(b.id))],cut]
			continue
		var low := xyz(b.at)
		var high := (low + xyz(b.size)).min(cut)
		if low.x >= high.x or low.y >= high.y or low.z >= high.z:
			continue
		if b.kind in ["boiler","condenser","steamengine","pump","bunker","uptake","stack"]:
			if high==low+xyz(b.size):
				styled.append(b)
			continue
		if b.kind=="decor" and b.has("decor_profile") and high==low+xyz(b.size):
			styled.append(b)
			continue
		if b.has("drive") and b.kind in ["propeller","shaft"]:
			machinery[int(b.id)]=b
			continue
		if b.kind in ["door","hatch"]:
			moving[int(b.id)] = [b,low,high]
			continue
		if b.kind=="window":
			buckets["glass%d" % int(b.id)] = [[low,high,b.colors,b.glow,low,high]]
			continue
		if b.kind=="stairs":
			buckets["stairs%d" % int(b.id)] = _stairs(b,low,high)
			continue
		if b.kind in ["keel","girder","beam","webframe","pillar"]:
			if b.has("tip"):
				var tag := ("timber" if b.material=="wood" else "profile")+str(int(b.id))
				var slope := Vector3(b.tip[0],0,-b.tip[1])/float(b.size[2])
				var basis := Basis(Vector3.RIGHT,Vector3.UP+slope,Vector3.BACK)
				shear[tag]=Transform3D(basis if b.material=="wood" else basis.scaled(Vector3.ONE*0.05),-slope*low.z*0.01)
			if b.material=="wood":
				buckets["timber%d"%int(b.id)] = [[low,high,b.colors,b.glow,low,high]]
				continue
			var pieces := _profile(b,low,high)
			if not pieces.is_empty():
				buckets["profile%d" % int(b.id)] = pieces
			continue
		# В испытании наружные панели отделены от переборок и набора.
		if shell_ids.has(int(b.id)):
			var batch := "shell" + str(Vector3i((Vector3(low)/CHUNK).floor()))
			if not buckets.has(batch):
				buckets[batch]=[]
			buckets[batch].append([low,high,b.colors,b.glow,low,high])
			continue
		var first := Vector3i((Vector3(low)/CHUNK).floor())
		var last := Vector3i((Vector3(high-Vector3i.ONE)/CHUNK).floor())
		# Единичную очень крупную панель дешевле отрисовать как шесть
		# граней, не создавая тысячи пустых внутренних участков.
		var span := last-first+Vector3i.ONE
		if float(span.x)*span.y*span.z>4096:
			buckets["large%d" % int(b.id)] = [[low,high,b.colors,b.glow,low,high]]
			continue
		for x in range(first.x,last.x+1):
			for y in range(first.y,last.y+1):
				for z in range(first.z,last.z+1):
					var key := Vector3i(x,y,z)
					if not buckets.has(key):
						buckets[key] = []
					var a := low.max(key*CHUNK)
					var end := high.min((key+Vector3i.ONE)*CHUNK)
					buckets[key].append([a,end,b.colors,b.glow,low,high])
	rounded.rebuild(styled)
	rebuilt = 0
	for key in cache:
		if not buckets.has(key):
			meshes[key].queue_free()
			meshes.erase(key)
	for key in buckets:
		if buckets[key] == cache.get(key, []):
			continue
		if not meshes.has(key):
			var instance := MeshInstance3D.new()
			instance.material_override = glass if str(key).begins_with("glass") else material
			add_child(instance)
			if key is String and key.begins_with("profile"):
				instance.scale = Vector3.ONE*0.05
			meshes[key] = instance
		if key is String and key.begins_with("arch"):
			var params:Array=buckets[key]
			meshes[key].mesh=DeckBeam.new().build(params[0],params[1],params[2])
		else:
			meshes[key].mesh = _assemble(buckets[key])
		rebuilt += 1
	for key in buckets:
		if key is String and (key.begins_with("profile") or key.begins_with("timber")):
			var scale_factor := 0.05 if key.begins_with("profile") else 1.0
			meshes[key].transform=shear.get(key,Transform3D.IDENTITY.scaled(Vector3.ONE*scale_factor))
	cache = buckets
	for id in joints.keys():
		if not moving.has(id) or joints[id].data!=moving[id]:
			joints[id].node.queue_free()
			joints.erase(id)
	for id in moving:
		if not joints.has(id):
			_hinge(id,moving[id])

	for id in drives.keys():
		if not machinery.has(id) or drives[id].data!=machinery[id]:
			drives[id].root.queue_free()
			drives.erase(id)
	for id in machinery:
		if not drives.has(id):
			_add_drive(id,machinery[id])

func _add_drive(id: int, b: Dictionary) -> void:
	var config: Dictionary=b.drive
	var size:=xyz(b.size)
	var axis_code:=int(b.axes[0])
	var axis:=DriveMesh.axis(b.axes,config.get("yaw_deg",0),config.get("tilt_deg",0))
	var x:=pos(axis).normalized()
	var y:=Vector3.UP if absf(x.dot(Vector3.UP))<0.9 else Vector3.FORWARD
	var z:=x.cross(y).normalized()
	y=z.cross(x)
	var root:=Node3D.new()
	root.name="Drive%d" % id
	root.transform=Transform3D(Basis(x,y,z),pos(Vector3(xyz(b.at))+Vector3(size)*0.5))
	add_child(root)
	var part:=MeshInstance3D.new()
	var diameter:=float(config.diameter_cm)*0.01
	var material_drive:=StandardMaterial3D.new()
	material_drive.albedo_color=Color(b.colors[0])
	material_drive.metallic=0.68
	material_drive.roughness=0.42
	part.material_override=material_drive
	part.mesh=DriveMesh.propeller(diameter,float(config.get("pitch_cm",0))*0.01,
		int(config.get("blades",4)),config.get("left_hand",false)) if b.kind=="propeller" else \
		DriveMesh.shaft(float(config.get("length_cm",size[absi(axis_code)-1]))*0.01,diameter)
	root.add_child(part)
	drives[id]={"root":root,"part":part,"data":b.duplicate(true)}

func sync_drives(motion: PackedFloat64Array) -> void:
	var spun := {}
	for offset in range(0,motion.size(),4):
		var id:=int(motion[offset])
		var shaft:=int(motion[offset+1])
		var angle:=motion[offset+2]
		if drives.has(id):
			drives[id].part.rotation.x=angle
		if shaft<0 or spun.has(shaft): continue
		if drives.has(shaft):
			drives[shaft].part.rotation.x=angle
		spun[shaft]=true
		for engine in rounded.couplings.get(shaft,[]):
			var machine=rounded.engines[engine]
			if machine.enabled and not spun.has(engine):
				machine.pose(angle,motion[offset+3])
				spun[engine]=true

# Единица 0,5 мм позволяет центрировать и нечётную толщину стенки.
# Сначала строим профиль целиком, затем отсекаем его видимые части.
func _profile(b: Dictionary, low: Vector3i, high: Vector3i) -> Array:
	var w := absi(int(b.axes[1]))-1
	var h := absi(int(b.axes[2]))-1
	var size_cm := xyz(b.size)
	var width := size_cm[w]*20
	var height := size_cm[h]*20
	var t := int(b.get("gauge_mm",6))*2
	var strips := [[0,width,0,t],[0,width,height-t,height]]
	if b.kind=="pillar":
		strips.append([0,t,t,height-t])
		strips.append([width-t,width,t,height-t])
	else:
		strips.append([(width-t)>>1,(width+t)>>1,t,height-t])
	var pieces := []
	for strip in strips:
		var a := low*20
		var end := a+size_cm*20
		end[w] = a[w]+strip[1]
		end[h] = a[h]+strip[3]
		a[w] += strip[0]
		a[h] += strip[2]
		end = end.min(high*20)
		if end[w]>a[w] and end[h]>a[h]:
			pieces.append([a,end,b.colors,b.glow,a,end])
	return pieces

func _hinge(id: int, piece: Array) -> void:
	var b: Dictionary = piece[0]
	var low: Vector3i = piece[1]
	var high: Vector3i = piece[2]
	var hinge := Node3D.new()
	add_child(hinge)
	hinge.position = pos(Vector3(low))
	var leaf := MeshInstance3D.new()
	hinge.add_child(leaf)
	leaf.position = -hinge.position
	leaf.material_override = material
	leaf.mesh = _assemble([[low,high,b.colors,b.glow,low,high]])
	var code := int(b.axes[2 if b.kind=="door" else 0])
	var axis := Vector3.ZERO
	axis[absi(code)-1] = signi(code)
	joints[id] = {"data":piece,"node":hinge,"axis":pos(axis).normalized(),"limit":deg_to_rad(b.limit)}
	_set_open(id,b.active)

func _set_open(id: int, open: bool) -> void:
	var joint: Dictionary = joints[id]
	joint.node.basis = Basis(joint.axis,joint.limit if open else 0.0)

func update_joints(openings: Array) -> void:
	if joints.is_empty():
		return
	for o in openings:
		if o.kind not in ["door","hatch"]:
			continue
		if o.get("component_id") == null:
			continue
		var id := int(o.component_id)
		if joints.has(id):
			_set_open(id,o.open)

func _assemble(pieces: Array) -> ArrayMesh:
	# Делим только по границам деталей. Соседние равные грани склеиваем
	# жадно, без перебора кубиков сантиметровой сетки.
	var groups := {}
	for part in pieces:
		for face in 6:
			var k := face >> 1
			var u := (k+1)%3
			var v := (k+2)%3
			var plane: int = part[face%2][k]
			if plane != part[4+face%2][k]:
				continue
			var color := Color(part[2][face])
			color.a = 1.0 if part[3][face] else 0.0
			var key := [face, plane, color]
			if not groups.has(key):
				groups[key] = []
			groups[key].append(Rect2i(part[0][u],part[0][v],part[1][u]-part[0][u],part[1][v]-part[0][v]))
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var count := 0
	for key in groups:
		var rects: Array = groups[key]
		while not rects.is_empty():
			var r: Rect2i = rects.pop_back()
			var changed := true
			while changed:
				changed = false
				for i in rects.size():
					var other: Rect2i = rects[i]
					var merged := r.merge(other)
					if float(merged.get_area()) == float(r.get_area()) + other.get_area():
						rects.remove_at(i)
						r = merged
						changed = true
						break
			var k: int = key[0] >> 1
			var normal := Vector3.ZERO
			normal[k] = 1 if key[0]%2 else -1
			for i in ([0,1,3,0,3,2] if key[0]%2==0 else [0,3,1,0,2,3]):
				var p := Vector3.ZERO
				p[k] = key[1]
				p[(k+1)%3] = r.end.x if i&1 else r.position.x
				p[(k+2)%3] = r.end.y if i&2 else r.position.y
				st.set_color(key[2])
				st.set_normal(pos(normal).normalized())
				st.add_vertex(pos(p))
			count += 1
	return st.commit() if count else null
