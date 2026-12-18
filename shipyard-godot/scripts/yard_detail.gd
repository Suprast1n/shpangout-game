extends Node3D
## Таблички у лестниц и подъезды на земле. Не участвуют в коллизиях или спуске.
const Drive := preload("res://shaders/yard_drive.gdshader")
const NUMBER_TEXT: Array[String] = ["СТАПЕЛЬ № 2","СТАПЕЛЬ № 3"]
var signs: Array[Label3D] = []
var landing_drives: Array[Rect2] = []
var sign_centers := PackedVector3Array()


static func make_drive(dimensions: Vector2, variation: float, shoulder := Color("#838278")) -> MeshInstance3D:
	var mesh := MeshInstance3D.new()
	var surface := PlaneMesh.new()
	surface.size=dimensions
	var material := ShaderMaterial.new()
	material.shader=Drive
	material.set_shader_parameter("size_m",dimensions)
	material.set_shader_parameter("variation",variation)
	material.set_shader_parameter("shoulder",shoulder)
	mesh.mesh=surface
	mesh.material_override=material
	mesh.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mesh


func build(stair_feet: PackedVector3Array, coast: float, slope: float, end_x: float,
		lanes: Array[Rect2], stock: Array[Rect2]) -> void:
	for i in mini(stair_feet.size(),NUMBER_TEXT.size()):
		var foot := stair_feet[i]
		var side := -1.0 if i==0 else 1.0
		var hall := Node3D.new()
		hall.name="SlipSign%d" % (i+2)
		var x := foot.x-3.20
		var z := foot.z+side*2.15
		add_child(hall)
		hall.position=Vector3(x,slope*(x-coast)+0.30,z)
		hall.rotation.y=-PI*0.5+side*0.52
		_sign(hall,NUMBER_TEXT[i])
		sign_centers.append(hall.position)

		var drive_size := Vector2(10.0,3.10)
		var center_x := clampf(foot.x+4.0,coast+6.0,end_x-5.2)
		for offset in [3.35,2.50,1.65]:
			var center := Vector2(center_x,foot.z+side*float(offset))
			var footprint := Rect2(center-drive_size*0.5,drive_size)
			if not _clear(footprint,lanes,stock):
				continue
			var surface := make_drive(Vector2(drive_size.x/cos(atan(slope)),drive_size.y),float(i),
				Color("#716d51"))
			surface.name="StairApproach%d" % (i+2)
			add_child(surface)
			surface.position=Vector3(center.x,slope*(center.x-coast)+0.314,center.y)
			surface.rotation.z=atan(slope)
			landing_drives.append(footprint)
			break


func _clear(area: Rect2, lanes: Array[Rect2], stock: Array[Rect2]) -> bool:
	for regions in [lanes,stock]:
		for box in regions:
			if area.intersects(box):
				return false
	return true


func _sign(hall: Node3D, words: String) -> void:
	for post in [-0.95,0.95]:
		_box(hall,Vector3(post,0.81,-0.025),Vector3(0.16,1.73,0.16),Color("#493f32"))
		_box(hall,Vector3(post,0.10,-0.025),Vector3(0.32,0.20,0.32),Color("#918779"))
	_box(hall,Vector3(0,1.73,0),Vector3(2.94,0.69,0.085),Color("#bbaa87"))
	_box(hall,Vector3(0,1.73,0.043),Vector3(2.82,0.57,0.016),Color("#283d3e"))
	for end in [-1,1]:
		_box(hall,Vector3(end*1.29,1.73,0.061),Vector3(0.048,0.048,0.023),Color("#9c957d"))
	var label := Label3D.new()
	label.name="EnamelLettering"
	label.text=words
	label.font_size=54
	label.pixel_size=0.0071
	label.outline_size=0
	label.modulate=Color("#ece2c1")
	label.double_sided=false
	label.position=Vector3(0,1.74,0.064)
	hall.add_child(label)
	signs.append(label)


func _box(parent: Node3D, pos: Vector3, size: Vector3, color: Color) -> void:
	var model := MeshInstance3D.new()
	var shape := BoxMesh.new()
	shape.size=size
	model.mesh=shape
	var material := StandardMaterial3D.new()
	material.albedo_color=color
	material.roughness=0.81
	model.material_override=material
	model.position=pos
	parent.add_child(model)
