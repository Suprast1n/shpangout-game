extends Node3D
## Чертёж в сантиметрах (X в нос, Y вправо, Z вверх).
## Блоки хранятся разреженно. Участки по 4 м обновляются независимо.
const CHUNK := 400
var meshes := {}
var joints := {}
var cache := {}
var material := ShaderMaterial.new()
var rebuilt := 0

static func xyz(v: Array) -> Vector3i:
	return Vector3i(int(v[0]), int(v[1]), int(v[2]))

static func pos(v: Vector3) -> Vector3:
	return Vector3(v.x,v.z,-v.y)*0.01

static func array(v: Vector3i) -> Array:
	return [v.x,v.y,v.z]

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

func sync(blocks: Array, cut: Vector3i) -> void:
	var buckets := {}
	var moving := {}
	for b in blocks:
		var low := xyz(b.at)
		var high := (low + xyz(b.size)).min(cut)
		if low.x >= high.x or low.y >= high.y or low.z >= high.z:
			continue
		if b.kind in ["door","hatch"]:
			moving[int(b.id)] = [b,low,high]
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
			instance.material_override = material
			add_child(instance)
			meshes[key] = instance
		meshes[key].mesh = _assemble(buckets[key])
		rebuilt += 1
	cache = buckets
	for id in joints.keys():
		if not moving.has(id) or joints[id].data!=moving[id]:
			joints[id].node.queue_free()
			joints.erase(id)
	for id in moving:
		if not joints.has(id):
			_hinge(id,moving[id])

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
