extends RefCounted

const SURFACE := preload("res://shaders/ocean_optical.gdshader")
const BED := preload("res://shaders/seabed.gdshader")

static func use_surface(material: ShaderMaterial) -> void:
	var local_values := {}
	for parameter in material.shader.get_shader_uniform_list():
		var name_: StringName = parameter.name
		var value: Variant = material.get_shader_parameter(name_)
		if value != null:
			local_values[name_] = value
	material.shader = SURFACE
	# Keep spray and promenade glass in front of the composited sea.
	material.render_priority = -5
	for name_ in local_values:
		material.set_shader_parameter(name_,local_values[name_])

static func sync_sky(material: ShaderMaterial, environment: Environment, light_amount: float) -> void:
	if material.shader != SURFACE:
		return
	var sky := environment.sky.sky_material as ProceduralSkyMaterial if environment.sky else null
	if sky:
		material.set_shader_parameter("sea_sky_top",sky.sky_top_color)
		material.set_shader_parameter("sea_sky_horizon",sky.sky_horizon_color)
	material.set_shader_parameter("sea_light_level",light_amount)

static func _add_bed(parent: Node3D, mesh: Mesh) -> MeshInstance3D:
	var bed := MeshInstance3D.new()
	bed.name = "OpticalSeabed"
	var material := ShaderMaterial.new()
	material.shader = BED
	bed.mesh = mesh
	bed.material_override = material
	bed.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(bed)
	return bed

static func flat_lab_bed(parent: Node3D, size: Vector2) -> MeshInstance3D:
	var floor_mesh := PlaneMesh.new()
	floor_mesh.size = size
	return _add_bed(parent,floor_mesh)

# Render-only mesh from the same world soundings used by the chart.
# No collision, new ground, or change to the physics depth map.
static func draw_charted_bed(parent: Node3D, ship, chart: Dictionary, surface_y: float) -> void:
	var c := Vector2(chart.center[0],-chart.center[1])
	var extent := Vector2(chart.half[0]+chart.apron[0],chart.half[1]+chart.apron[1])
	var nx := ceili(extent.x*2.0/5.0)
	var nz := ceili(extent.y*2.0/5.0)
	var points := PackedVector3Array()
	for j in nz+1:
		for i in nx+1:
			var p := c - extent + 2.0 * extent * Vector2(float(i)/nx,float(j)/nz)
			var depth: float = ship.coastal_sounding(p.x,p.y)
			points.append(Vector3(p.x,surface_y-(depth if depth>0.0 else 45.0),p.y))
	var indices := PackedInt32Array()
	for j in nz:
		for i in nx:
			var a := j*(nx+1)+i
			indices.append_array(PackedInt32Array([a,a+1,a+nx+2,a,a+nx+2,a+nx+1]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = points
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,arrays)
	_add_bed(parent,mesh)
