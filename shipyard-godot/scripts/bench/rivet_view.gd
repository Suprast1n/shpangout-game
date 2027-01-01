extends Node3D
## Два пакета на весь корпус. Позиции головок и границы полос получены из Rust.
const Members := preload("res://scripts/bench/loft_members.gd")
const Steel := preload("res://shaders/strap_steel.gdshader")
var by_key := {}
var count := 0
var mass := 0.
var failed := {}
var missing := {}
var _cuts := PackedInt32Array()
var heads := MultiMeshInstance3D.new()
var straps := MeshInstance3D.new()
var detail := ShaderMaterial.new()
var plate := ShaderMaterial.new()
var sphere := SphereMesh.new()

func _init() -> void:
	detail.shader = Steel
	detail.set_shader_parameter("head", true)
	plate.shader = Steel
	heads.material_override = detail
	straps.material_override = plate
	sphere.radial_segments = 10
	sphere.rings = 4
	add_child(heads)
	add_child(straps)

func clip(high: Vector3) -> void:
	for mat in [detail, plate]:
		mat.set_shader_parameter("cut", high)

func rebuild(design: Dictionary, bridge, json: String) -> void:
	by_key.clear()
	failed.clear()
	missing.clear()
	_cuts.clear()
	count = 0
	mass = 0.
	var items: Array = []
	if bridge and not design.get("rivets", {}).is_empty():
		items = JSON.parse_string(bridge.rivet_layout(json if not json.is_empty() else JSON.stringify(design)))
	for item in items:
		by_key[int(item.key)] = item
		count += item.pins.size()
		mass += item.mass
	for mat in [detail, plate]:
		mat.set_shader_parameter("age", design.get("steel_wear", 0) * .01)
	render()

func update_damage(report: PackedFloat64Array, cuts: PackedInt32Array) -> bool:
	var lost := {}
	for i in range(0, report.size(), 4):
		if report[i+3] >= 0.:
			lost[int(report[i])] = true
	if failed != lost or _cuts != cuts:
		failed = lost
		_cuts = cuts
		missing.clear()
		for i in range(0,cuts.size(),2):
			missing[Vector2i(cuts[i],cuts[i+1])] = true
		render()
		return true
	return false

# След от сорванной головки на обеих поверхностях. Вырванное отверстие
# вырезается общей маской повреждений. Срез сам по себе не пробивает лист.
func _seat(belt: SurfaceTool, center: Vector3, n: Vector3, a: Vector3, radius: float) -> void:
	var b := a.cross(n)
	belt.set_normal(n)
	for k in 12:
		for v in [Vector2.ZERO, Vector2.RIGHT.rotated(TAU*k/12.), Vector2.RIGHT.rotated(TAU*(k+1)/12.)]:
			belt.set_uv(v + Vector2(2., 0.))
			belt.add_vertex(center + (a*v.x + b*v.y)*radius)

func render() -> void:
	var transforms: Array[Transform3D] = []
	var belt := SurfaceTool.new()
	belt.begin(Mesh.PRIMITIVE_TRIANGLES)
	var has_faces := false
	for key in by_key:
		var detached := failed.has(key)
		var joint: Dictionary = by_key[key]
		var d: float = joint.diameter
		for i in joint.pins.size():
			var pin: Array = joint.pins[i]
			var p := Members.world(pin[0])
			var n := Members.world(pin[1]).normalized()
			var a := n.cross(Vector3.UP if absf(n.y) < .9 else Vector3.RIGHT).normalized()
			var basis := Basis(a * (1.7*d), n * (.83*d), a.cross(n) * (1.7*d))
			var height: float = joint.thickness if i < joint.regular or i in joint.get("through_strap", []) else 0.
			if detached:
				height = 0.
			if missing.has(Vector2i(key, i)):
				_seat(belt, p + n*(height+.001), n, a, d)
				_seat(belt, p - n*.001, -n, a, d)
				has_faces = true
				continue
			transforms.append(Transform3D(basis, p + n * (height + .0007)))
			transforms.append(Transform3D(basis, p - n * .0007))
		if detached:
			continue
		for tri in joint.faces:
			has_faces = true
			var x := Members.world(tri[0])
			var y := Members.world(tri[1])
			var z := Members.world(tri[2])
			var normal := (y-x).cross(z-x).normalized()
			var off: Vector3 = normal * joint.thickness
			for corner in [x, z, y]:
				belt.set_uv(Vector2.ZERO)
				belt.set_normal(normal)
				belt.add_vertex(corner + off)
			for edge in [[x, y], [y, z], [z, x]]:
				var side: Vector3 = (edge[1]-edge[0]).cross(normal).normalized()
				for corner in [edge[0], edge[0]+off, edge[1], edge[1], edge[0]+off, edge[1]+off]:
					belt.set_normal(side)
					belt.add_vertex(corner)
	straps.mesh = belt.commit() if has_faces else null
	if transforms.is_empty():
		heads.multimesh = null
		return
	var mesh := MultiMesh.new()
	mesh.transform_format = MultiMesh.TRANSFORM_3D
	mesh.mesh = sphere
	mesh.instance_count = transforms.size()
	for i in transforms.size():
		mesh.set_instance_transform(i, transforms[i])
	heads.multimesh = mesh
