extends RefCounted

func bind(hull: Dictionary, materials: Array[ShaderMaterial]) -> void:
	if not hull.get("lofted_shell",false):
		return
	var frames: Array = hull.frames
	var points: int = frames[0].section.size()
	var width: int = points+1
	var pixels := PackedFloat32Array()
	pixels.resize(width*frames.size()*4)
	var bounds := AABB(Vector3(frames[0].station,frames[0].section[0].y,-frames[0].section[0].x),Vector3.ZERO)
	for i in frames.size():
		var frame: Dictionary = frames[i]
		var offset: int = i*width*4
		pixels[offset]=frame.station
		for j in points:
			var p: Dictionary = frame.section[j]
			pixels[offset+(j+1)*4]=p.y
			pixels[offset+(j+1)*4+1]=-p.x
			bounds=bounds.expand(Vector3(frame.station,p.y,-p.x))
	var tex := ImageTexture.create_from_image(
		Image.create_from_data(width,frames.size(),false,Image.FORMAT_RGBAF,pixels.to_byte_array()))
	for m in materials:
		m.set_shader_parameter("loft_sections",tex)
		m.set_shader_parameter("loft_frames",frames.size())
		m.set_shader_parameter("loft_points",points)
		m.set_shader_parameter("loft_min",bounds.position)
		m.set_shader_parameter("loft_max",bounds.end)
