extends RefCounted

## Для обычных пресетов кольца уже пересэмплированы в меше ядра.
## Берём их оттуда, чтобы прямоугольные ячейки затопления не вырезали море
## снаружи узких носа и кормы. У листового корпуса кольца берём из чертежа:
## вырезы и снятые листы не меняют расчётных границ корпуса.
static func rings_for(hull: Dictionary, mesh: Mesh, samples: int) -> Array[PackedVector3Array]:
	var rings: Array[PackedVector3Array] = []
	if hull.get("block_hull",false):
		return rings
	var frames: Array = hull.get("frames",[])
	if frames.size()<2:
		return rings
	if hull.has("lofted_shell"):
		for frame in frames:
			var ring := PackedVector3Array()
			for p in frame.section:
				ring.append(Vector3(frame.station,p.y,-p.x))
			rings.append(ring)
	elif mesh and mesh.get_surface_count()>0:
		var vertices: PackedVector3Array = mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
		if vertices.size()==frames.size()*samples:
			for i in frames.size():
				var ring := vertices.slice(i*samples,(i+1)*samples)
				if not is_equal_approx(ring[0].x,float(frames[i].station)):
					return []
				rings.append(ring)
	return rings


static func bind(rings: Array[PackedVector3Array], materials: Array[ShaderMaterial]) -> void:
	if rings.size()<2:
		return
	var points := rings[0].size()
	var width := points+1
	var pixels := PackedFloat32Array()
	pixels.resize(width*rings.size()*4)
	var bounds := AABB(rings[0][0],Vector3.ZERO)
	for i in rings.size():
		var ring := rings[i]
		var offset := i*width*4
		pixels[offset]=ring[0].x
		for j in points:
			var p := ring[j]
			pixels[offset+(j+1)*4]=p.y
			pixels[offset+(j+1)*4+1]=p.z
			bounds=bounds.expand(p)
	var tex := ImageTexture.create_from_image(
		Image.create_from_data(width,rings.size(),false,Image.FORMAT_RGBAF,pixels.to_byte_array()))
	for m in materials:
		m.set_shader_parameter("loft_sections",tex)
		m.set_shader_parameter("loft_frames",rings.size())
		m.set_shader_parameter("loft_points",points)
		m.set_shader_parameter("loft_min",bounds.position)
		m.set_shader_parameter("loft_max",bounds.end)
