extends Node
## Поле должно само переносить волну и не перемещать старый след вместе с судном.
const Field := preload("res://scripts/reactive_water.gd")
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("REACTIVE WATER: ",label,": ",value)
	ok=ok and value

func ring(x: float, beam: float) -> PackedVector3Array:
	return PackedVector3Array([Vector3(x,-1,-beam),Vector3(x,1,-beam),Vector3(x,1,beam),Vector3(x,-1,beam)])


func _shape_check() -> void:
	var pointed: Array[PackedVector3Array]=[ring(-8,0.2),ring(-5,2.4),ring(0,2.4),ring(5,2.4),ring(8,0.2)]
	var blunt: Array[PackedVector3Array]=[ring(-8,2.4),ring(-5,2.4),ring(0,2.4),ring(5,2.4),ring(8,2.4)]
	var field:=Field.new()
	var pose:=Transform3D.IDENTITY
	var prior:=Transform3D(Basis.IDENTITY, Vector3(-3.8*Field.STEP,0,0))
	field.setup(ShaderMaterial.new(),pointed,16.0)
	var fine:=field._contacts(pose,prior,Field.STEP,Vector2.ZERO)
	field.setup(ShaderMaterial.new(),blunt,16.0)
	var square:=field._contacts(pose,prior,Field.STEP,Vector2.ZERO)
	var fore_fine:=_positive_fore(fine)
	var fore_blunt:=_positive_fore(square)
	print("REACTIVE WATER: front source, pointed %.5f, blunt %.5f" % [fore_fine,fore_blunt])
	check(fore_fine>0.0 and fore_blunt>2.0*fore_fine,
		"при одинаковом ходе широкий нос создаёт более сильный гребень перед собой")
	prior.origin.x=-prior.origin.x
	var reverse:=field._contacts(pose,prior,Field.STEP,Vector2.ZERO)
	var stern:=0.0
	for q in reverse:
		if q.x < -8.0 and q.z>0.0:
			stern+=q.z
	check(is_equal_approx(stern,fore_blunt) and _positive_fore(reverse)<0.6*stern,
		"при реверсе ведущий гребень переходит к корме")
	var amidships:=0.0
	for q in square:
		if absf(q.x)<4.0:
			amidships+=absf(q.z)
	check(amidships==0.0,"движение вдоль прямого борта не возбуждает его")
	var beam_sea:=field._contacts(pose,pose,Field.STEP,Vector2(0.0,3.8))
	var side:=0.0
	for q in beam_sea:
		if absf(q.x)<4.0:
			side+=absf(q.z)
	check(side>0.001,"поперечное течение создаёт возмущение вдоль борта")
	prior.origin.x=-3.8*Field.STEP
	check(field._contacts(pose,prior,Field.STEP,Vector2(3.8,0.0)).is_empty(),
		"при одинаковой скорости судна и воды нет источников")


func _positive_fore(sources: PackedVector4Array) -> float:
	var sum:=0.0
	for q in sources:
		if q.x>8.0 and q.x<8.8 and q.z>0.0:
			sum+=q.z
	return sum

func exercise() -> void:
	_shape_check()
	var mat:=ShaderMaterial.new()
	mat.shader=preload("res://shaders/ocean.gdshader")
	var rings: Array[PackedVector3Array]=[ring(-8,0.2),ring(-5,2),ring(0,2.4),ring(5,2),ring(8,0.2)]
	var field:=Field.new()
	field.setup(mat,rings,16.0)
	var pose:=Transform3D.IDENTITY
	field.follow(pose,Field.STEP,true,INF,Vector2.ZERO)
	field.follow(pose,Field.STEP,true,INF,Vector2.ZERO)
	check(field._peak==0.0,"у неподвижного корпуса поверхность не возбуждается")

	# Точечный толчок: за два шага он появляется у соседней ячейки,
	# но не перепрыгивает к точке, удалённой на четыре ячейки.
	var start:=Vector2i(32,32)
	var n:=start.y*Field.SIDE+start.x
	var at:=field.origin+Vector2(start)*field.spacing
	field._deposit(at,0.20)
	field._step()
	field._step()
	check(field._h[n+1]>0.001 and field._h[n+4]==0.0,"возмущение распространяется, а не возникает одновременно")
	var before:=field._h[n]
	field._recenter(field.origin+Vector2(field.spacing*6.,0.0))
	check(is_equal_approx(field._h[n-6],before),"смещение окна не переносит волну в мире")
	field.clear()
	var start_us:=Time.get_ticks_usec()
	for i in 48:
		pose.origin.x+=3.8*Field.STEP
		field.follow(pose,Field.STEP,true,INF,Vector2.ZERO)
	print("REACTIVE WATER: update %.2f ms/tick (headless; no GPU)" % [(Time.get_ticks_usec()-start_us)/48000.])
	print("REACTIVE WATER: peak ",field._peak)
	check(field._peak>0.012 and field._peak<1.6,"на ходу растут ограниченные по высоте волны")
	check(field._texture!=null and mat.get_shader_parameter("reactive_cell")>0.0,"поле высоты привязано к сетке моря")
	if DisplayServer.get_name()!="headless":
		await _render_check(mat)
	var old:=field._h.duplicate()
	field.follow(pose,1.0,false,INF,Vector2.ZERO)
	check(field._h==old,"на паузе нет новых волн")
	for i in 9:
		field.follow(pose,Field.STEP,true,INF,Vector2.ZERO)
	check(field._h!=old and field._peak>0.005,"после остановки старый след живёт и расходится")
	for i in 300:
		field.follow(pose,Field.STEP,true,INF,Vector2.ZERO)
	check(field._peak==0.0 and mat.get_shader_parameter("reactive_cell")==0.0,"после затухания сетка перестаёт нагружать шейдер")

	print("ACCEPTANCE REACTIVE WATER: ","PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)


# Сравниваем кадры без пены, ветра и аналитического носового гребня.
func _render_check(mat: ShaderMaterial) -> void:
	var surface:=MeshInstance3D.new()
	var plane:=PlaneMesh.new()
	plane.size=Vector2(64,64)
	plane.subdivide_width=63
	plane.subdivide_depth=63
	surface.mesh=plane
	surface.material_override=mat
	add_child(surface)
	var light:=DirectionalLight3D.new()
	light.rotation_degrees=Vector3(-36.0,41.0,0.0)
	light.light_energy=1.6
	add_child(light)
	var camera:=Camera3D.new()
	add_child(camera)
	camera.position=Vector3(19.0,8.0,11.0)
	camera.look_at(Vector3(4.0,0.0,0.0))
	camera.make_current()
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var active:=get_viewport().get_texture().get_image()
	var cell: float=mat.get_shader_parameter("reactive_cell")
	mat.set_shader_parameter("reactive_cell",0.0)
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var rest:=get_viewport().get_texture().get_image()
	mat.set_shader_parameter("reactive_cell",cell)
	var changed:=0
	for y in range(0,rest.get_height(),2):
		for x in range(0,rest.get_width(),2):
			var a:=active.get_pixel(x,y)
			var b:=rest.get_pixel(x,y)
			if absf(a.r-b.r)+absf(a.g-b.g)+absf(a.b-b.b)>0.022:
				changed+=1
	print("REACTIVE WATER: changed rendered samples ",changed)
	check(changed>40,"считанное поле видно даже без пены и других эффектов")
