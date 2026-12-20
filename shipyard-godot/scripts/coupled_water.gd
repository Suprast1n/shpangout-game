extends RefCounted

## Центр первого текселя задан в мировых координатах XZ. Карта не зависит
## от камеры и обновляется после тиков обоих корпусов, в то же время, что спектр.
var texture: ImageTexture
var image: Image
var detail_image: Image
var detail_texture: ImageTexture
var last_time := -1.0

func clear(mat: ShaderMaterial) -> void:
	mat.set_shader_parameter("coupled_water",false)
	mat.set_shader_parameter("reactive_side",64.0)
	mat.set_shader_parameter("reactive_cell",0.0)
	texture = null
	detail_texture = null
	mat.set_shader_parameter("detail_cell",0.0)
	last_time = -1.0

func publish(ship, mat: ShaderMaterial) -> void:
	var now: float = ship.simulation_time()
	if now == last_time:
		return
	last_time = now
	var patch: Vector4 = ship.local_patch()
	var n := int(patch.w)
	image = Image.create_from_data(n,n,false,Image.FORMAT_RF,ship.local_heights().to_byte_array())
	if texture == null:
		texture = ImageTexture.create_from_image(image)
		mat.set_shader_parameter("reactive_heightmap",texture)
	else:
		texture.update(image)
	mat.set_shader_parameter("coupled_water",true)
	mat.set_shader_parameter("reactive_cell",patch.z)
	mat.set_shader_parameter("reactive_side",patch.w)
	mat.set_shader_parameter("reactive_origin",Vector2(patch.x,patch.y))
	mat.set_shader_parameter("sim_time",now)

	var near_patch: Vector4 = ship.detail_patch()
	mat.set_shader_parameter("detail_cell",near_patch.z)
	if near_patch.z > 0.0:
		var side := int(near_patch.w)
		detail_image = Image.create_from_data(side,side,false,Image.FORMAT_RF,ship.detail_heights().to_byte_array())
		if detail_texture == null:
			detail_texture = ImageTexture.create_from_image(detail_image)
			mat.set_shader_parameter("detail_heightmap",detail_texture)
		else:
			detail_texture.update(detail_image)
		mat.set_shader_parameter("detail_origin",Vector2(near_patch.x,near_patch.y))
		mat.set_shader_parameter("detail_side",near_patch.w)
