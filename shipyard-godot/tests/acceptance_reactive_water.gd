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

func exercise() -> void:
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
