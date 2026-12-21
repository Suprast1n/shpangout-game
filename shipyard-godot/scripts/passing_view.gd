extends Node3D
## Визуал контрольного судна. Его курс, скорость и положение приходят из ядра.
var ship: Node
var menu := MenuButton.new()
var readout := Label.new()
var vessel: Node3D

func setup(source: Node, controls: Control) -> void:
	ship=source
	name="PassingView"
	menu.name="PassingMenu"
	menu.text="Расхождение с судном"
	menu.tooltip_text="Учебный проход: сравни близкую и дальнюю дистанции, глубокую воду и мелководье"
	menu.focus_mode=Control.FOCUS_NONE
	menu.disabled=source.resistance_report().is_empty()
	controls.add_child(menu)
	var popup := menu.get_popup()
	popup.add_item("Близко · глубокая вода",1)
	popup.add_item("Дальше · глубокая вода",2)
	popup.add_item("Близко · мелководье",3)
	popup.add_separator()
	popup.add_item("Убрать контрольное судно",0)
	popup.id_pressed.connect(start)
	readout.horizontal_alignment=HORIZONTAL_ALIGNMENT_CENTER
	readout.add_theme_font_size_override("font_size",13)
	readout.hide()
	controls.add_child(readout)


func start(mode: int) -> void:
	if not ship.set_passing_trial(mode):
		readout.text="Начни новую ходовую пробу на плаву."
		readout.show()
	else:
		update()


func update() -> void:
	var p: PackedFloat64Array=ship.passing_report()
	if p.is_empty():
		if vessel:
			vessel.hide()
		readout.hide()
		return
	if p[7]!=0:
		if vessel:
			vessel.hide()
		readout.show()
		readout.text="Опасное сближение: проба прервана.\nКонтакт не моделируется." if p[7]==2 else "Проход завершён."
		return
	if not vessel:
		_build()
	var size: float=p[5]/270.0
	vessel.position=Vector3(p[0],p[1],p[2])
	vessel.rotation.y=atan2(-p[4],p[3])
	vessel.scale=Vector3.ONE*size
	vessel.show()
	readout.show()
	readout.text="Зазор %.1f м · глубина %.1f м\nБоковая сила %+.1f кН · момент %+.1f кН·м" % [
		maxf(p[8],0),p[6],p[9]*0.001,p[10]*0.001]


func _build() -> void:
	vessel=Node3D.new()
	add_child(vessel)
	var hull := MeshInstance3D.new()
	hull.mesh=ship.passing_mesh()
	var paint := StandardMaterial3D.new()
	paint.albedo_color=Color("#354454")
	paint.roughness=0.82
	hull.material_override=paint
	vessel.add_child(hull)
	_block(Vector3(89,3.8,19.5),Vector3(-1.,19.5,0.),Color("#c6d1cd"))
	_block(Vector3(52,3.0,16.0),Vector3(10.,22.8,0.),Color("#b7c8c3"))
	for x in [-17.0,8.0,31.0]:
		var cylinder := CylinderMesh.new()
		cylinder.radial_segments=12
		cylinder.top_radius=2.3
		cylinder.bottom_radius=2.7
		cylinder.height=8.0
		var stack := MeshInstance3D.new()
		var enamel := StandardMaterial3D.new()
		enamel.albedo_color=Color("#ad8052")
		stack.mesh=cylinder
		stack.material_override=enamel
		stack.position=Vector3(x,27.5,0)
		vessel.add_child(stack)


func _block(size: Vector3, at: Vector3, color: Color) -> void:
	var box := BoxMesh.new()
	box.size=size
	var node := MeshInstance3D.new()
	node.mesh=box
	node.position=at
	var paint := StandardMaterial3D.new()
	paint.albedo_color=color
	node.material_override=paint
	vessel.add_child(node)
