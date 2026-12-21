extends Node3D
## Трава у заброшенных краёв, не на рабочих проездах. Мелкие пучки одной пачкой.
const Soil := preload("res://shaders/yard_ground.gdshader")
const Grass := preload("res://shaders/yard_grass.gdshader")
var patches := PackedVector4Array()
var patch_bounds: Array[Rect2] = []
var tuft_count := 0
var _transforms: Array[Transform3D] = []


static func surface(coast: float, lane: float, packed := false, quay_depth := 0.0,
		quay_span := Vector2(0,1)) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader=Soil
	material.set_shader_parameter("coast",coast)
	material.set_shader_parameter("lane_center",lane)
	material.set_shader_parameter("packed_pad",packed)
	material.set_shader_parameter("quay_depth",quay_depth)
	material.set_shader_parameter("quay_span",quay_span)
	return material


func seed_patch(center: Vector2, radii: Vector2, height: float, slope: float,
		keep_clear: Array[Rect2], seed_value: int) -> void:
	var shape := Rect2(center-radii*1.14,radii*2.28)
	if patches.size()>=8 or keep_clear.any(func(path: Rect2): return path.intersects(shape)):
		return
	patches.append(Vector4(center.x,center.y,radii.x,radii.y))
	patch_bounds.append(shape)
	var random := RandomNumberGenerator.new()
	random.seed=seed_value
	var amount := clampi(roundi(radii.x*radii.y*5.4),12,145)
	for i in amount:
		var theta := random.randf_range(0,TAU)
		var r := sqrt(random.randf())*random.randf_range(0.58,0.98)
		var gap := Vector2(cos(theta),sin(theta))*radii*r
		var point := center+gap
		var size := random.randf_range(0.11,0.32)
		var transform := Basis(Vector3.UP,random.randf_range(0,TAU)).scaled_local(Vector3(size*1.29,size,size*1.29))
		_transforms.append(Transform3D(transform,Vector3(point.x,height+gap.x*slope-0.013,point.y)))


func paint(material: ShaderMaterial) -> void:
	if patches.is_empty():
		return
	material.set_shader_parameter("patch_count",patches.size())
	var uniforms := patches.duplicate()
	uniforms.resize(8)
	material.set_shader_parameter("patches",uniforms)
	var batch := MultiMesh.new()
	batch.transform_format=MultiMesh.TRANSFORM_3D
	batch.mesh=_tuft()
	batch.instance_count=_transforms.size()
	for i in _transforms.size():
		batch.set_instance_transform(i,_transforms[i])
	var foliage := MeshInstance3D.SHADOW_CASTING_SETTING_OFF
	var instance := MultiMeshInstance3D.new()
	instance.name="SparseGrass"
	instance.cast_shadow=foliage
	instance.multimesh=batch
	var material_grass := ShaderMaterial.new()
	material_grass.shader=Grass
	instance.material_override=material_grass
	add_child(instance)
	tuft_count=_transforms.size()
	_transforms.clear()


func _tuft() -> ArrayMesh:
	var mesh := SurfaceTool.new()
	mesh.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in 7:
		var angle := float(i)*TAU/7.0
		var out := Vector3(cos(angle),0,sin(angle))
		var across := out.cross(Vector3.UP)*0.081
		var height := 0.53+0.43*absf(sin(angle*3.2))
		var bend := out*(0.39+0.20*cos(angle*2.1))
		var tips := [out*0.09-across,out*0.09+across,bend+Vector3.UP*height]
		for k in 3:
			mesh.set_uv(Vector2(float(i%4)/3.0,1.0 if k==2 else 0.0))
			mesh.set_normal(Vector3(0.28*out.x,0.95,0.28*out.z))
			mesh.add_vertex(tips[k])
	return mesh.commit()
