extends RefCounted
## Местный свет и затухающие следы удара. Время берём только из симуляции.
const LAYER := 1 << 17
const LIFE := 1.65
const CAP := 8
var floor_mat: ShaderMaterial
var floor_y := 0.0
var echoes := PackedVector4Array()
var _last := -1.0

func setup(deck_model: Node3D, pool: MeshInstance3D, height: float) -> void:
	for node in deck_model.get_children():
		if not node is MeshInstance3D or not node.material_override is ShaderMaterial:
			continue
		var bounds: AABB = node.get_aabb()
		if node.material_override.shader != deck_model.INNER_DECK or not is_equal_approx(bounds.end.y,height):
			continue
		floor_mat = node.material_override
		floor_y = height
		floor_mat.set_shader_parameter("hold_floor",true)
		node.layers |= LAYER
		pool.layers |= LAYER
		# Источники под подволоком освещают только настил и воду.
		for index in 4:
			for side in [-1,1]:
				var lamp := OmniLight3D.new()
				lamp.light_cull_mask = LAYER
				lamp.light_color = Color("ffe0b6")
				lamp.light_energy = 3.4
				lamp.omni_range = 14.0
				lamp.omni_attenuation = 1.4
				lamp.position = Vector3(bounds.position.x+bounds.size.x*(index+0.5)/4.,
					height+3.1,bounds.get_center().z+side*bounds.size.z*0.39)
				node.add_child(lamp)
		break

func update(now: float, hits: PackedVector4Array, water: ShaderMaterial) -> void:
	if not floor_mat:
		return
	if now<_last:
		echoes.clear()
	_last = now
	# Храним точки падения и моменты ударов. Уже выпущенные кольца
	# остаются на настиле при изменении дальности струи.
	while not echoes.is_empty() and now-echoes[-1].w>LIFE:
		echoes.resize(echoes.size()-1)
	if echoes.is_empty() or now-echoes[0].w>=0.15:
		for hit in hits:
			if hit.w<=0.0:
				break
			if absf(hit.y-floor_y)<0.6:
				echoes.insert(0,Vector4(hit.x,hit.z,minf(1.0,sqrt(hit.w*24.)),now))
	if echoes.size()>CAP:
		echoes.resize(CAP)
	var data := echoes.duplicate()
	data.resize(CAP)
	floor_mat.set_shader_parameter("sim_time",now)
	floor_mat.set_shader_parameter("hold_pulses",data)
	water.set_shader_parameter("hold_pulses",data)
	water.set_shader_parameter("hold_base",floor_y)
