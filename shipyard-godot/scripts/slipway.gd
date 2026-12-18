extends Node3D
## Визуальный спуск до передачи управления миру испытания. Не меняет корпус
## и не подменяет гидростатику: последняя поза равна начальной позе ShipSim.
signal afloat
signal back_requested

const SLOPE := 0.075
const INCLINE := atan(SLOPE)
enum Phase { READY, SLIDING, AFLOAT }
var phase := Phase.READY
var hull: Node3D
var rest_local: Transform3D
var rest_world: Transform3D
var bounds: AABB
var coast_x := 0.0
var rail_top := 0.0
var travel_m := 0.0
var duration := 0.0
var elapsed := 0.0
var cradle := Node3D.new()
var controls := CanvasLayer.new()
var start := Button.new()
var skip := Button.new()
var back := Button.new()
var status := Label.new()


static func design_bounds(design: Dictionary, mesh: Mesh) -> AABB:
	var box := AABB()
	var valid := false
	if mesh:
		box=mesh.get_aabb()
		valid=true
	for frame in design.get("frames",[]):
		for p in frame.section:
			var point := Vector3(frame.station,p.y,-p.x)
			box=box.expand(point) if valid else AABB(point,Vector3.ZERO)
			valid=true
	for b in design.get("workbench",{}).get("blocks",[]):
		var p := Vector3(b.at[0],b.at[2],-b.at[1])*0.01
		var q := p+Vector3(b.size[0],b.size[2],-b.size[1])*0.01
		box=box.expand(p) if valid else AABB(p,Vector3.ZERO)
		box=box.expand(q)
		valid=true
	return box


func rig(model: Node3D, box: AABB) -> void:
	hull=model
	bounds=box
	rest_local=hull.transform
	rest_world=hull.global_transform
	var length := maxf(bounds.size.x,4.0)
	var beam := maxf(bounds.size.z,1.5)
	var rotated := rest_world*bounds
	rail_top=clampf(beam*0.045,0.25,1.3)
	# Даже дальний верх рельса ниже киля в конечной позе.
	coast_x=rotated.end.x+maxf(length*0.16,(rail_top+0.65-rotated.position.y)/SLOPE)
	travel_m=coast_x-rotated.position.x+maxf(3.0,length*0.16)
	duration=clampf(6.5+length*0.025,7.0,13.5)
	_build_shore(length,beam,rotated)
	_build_cradle(length,beam)
	_build_controls()
	_pose(0.0)
	set_process(false)


func _mat(c: String) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color=Color(c)
	m.roughness=0.88
	m.metallic_specular=0.22
	return m


func _box(parent: Node3D, center: Vector3, dimensions: Vector3, material: Material,
		slope := 0.0) -> void:
	var model := MeshInstance3D.new()
	var shape := BoxMesh.new()
	shape.size=dimensions
	model.mesh=shape
	model.material_override=material
	model.rotation.z=slope
	model.position=center
	parent.add_child(model)


func _grade(x: float) -> float:
	return SLOPE*(x-coast_x)


func _strip(x0: float, x1: float, z: float, width: float, depth: float, level: float, material: Material) -> void:
	var x := (x0+x1)*0.5
	var cross := Vector3(-sin(INCLINE),cos(INCLINE),0)
	var location := Vector3(x,_grade(x)+level,z)-cross*(depth*0.5)
	_box(self,location,Vector3((x1-x0)/cos(INCLINE),depth,width),material,INCLINE)


func _build_shore(length: float, beam: float, rotated: AABB) -> void:
	var stone := _mat("#6a7474")
	var earth := _mat("#716d51")
	var concrete := _mat("#82837e")
	var rail := _mat("#4a4b50")
	var timber := _mat("#59412e")
	var cap := _mat("#bcad90")
	var yard_half := beam*0.8+1.4
	var xmin := coast_x-(rail_top+maxf(1.0,-rotated.position.y)+1.4)/SLOPE
	var xmax := rotated.end.x+travel_m+maxf(8.0,length*0.18)
	_strip(xmin,xmax,0,yard_half*2,8.0,0.0,concrete)
	# За наклонным бетоном — плоская площадка материка, а не обрыв в море.
	var inland := maxf(35.0,length*1.55)
	var top := _grade(xmax)-0.02
	var bank_span := (yard_half+maxf(24,beam*2.35))*2.0
	_box(self,Vector3(xmax+inland*0.49,top*0.5-2.08,0),
		Vector3(inland*1.02,top+4.0,bank_span*1.2),earth)
	_box(self,Vector3(xmax+inland*0.23,top-0.08,0),
		Vector3(inland*0.46,0.36,yard_half*2.0),concrete)
	for side in [-1,1]:
		var bank_width := maxf(24,beam*2.35)
		var bank_z: float = (yard_half+bank_width*0.5)*side
		_strip(coast_x-2,xmax,bank_z,bank_width,12.0,0.3,earth)
		_strip(coast_x-1,xmax,(yard_half+0.32)*side,0.6,1.6,0.28,stone)
		_strip(coast_x-1,xmax,(yard_half+0.32)*side,0.68,0.11,0.38,cap)
		var rail_z: float = beam*0.195*side
		_strip(xmin,xmax,rail_z,maxf(0.23,beam*0.034),rail_top*0.86,rail_top*0.86,timber)
		_strip(xmin,xmax,rail_z,maxf(0.14,beam*0.02),rail_top*0.14,rail_top,rail)
		for j in 5:
			var x := coast_x+1.2+float(j)*maxf(1.6,length*0.028)
			var marker_z: float = (yard_half+1.3)*side
			_box(self,Vector3(x,_grade(x)+0.58,marker_z),Vector3(0.31,0.78,0.31),rail)
			_box(self,Vector3(x,_grade(x)+0.97,marker_z),Vector3(0.44,0.16,0.44),cap)
	var step := maxf(1.15,length/42.0)
	var x := xmin+step
	while x<xmax:
		_box(self,Vector3(x,_grade(x)+rail_top*0.20,0),
			Vector3(step*0.28,rail_top*0.28,beam*0.54),timber,INCLINE)
		x+=step


func _build_cradle(length: float, beam: float) -> void:
	hull.add_child(cradle)
	cradle.name="LaunchCradle"
	var wood := _mat("#755033")
	var brace := _mat("#423124")
	for side in [-1,1]:
		_box(cradle,Vector3(bounds.get_center().x,bounds.position.y-rail_top*0.4,beam*0.195*side),
			Vector3(length*0.71,rail_top*0.48,maxf(0.25,beam*0.04)),brace)
	for i in 7:
		var x := bounds.position.x+length*lerpf(0.18,0.82,float(i)/6.0)
		_box(cradle,Vector3(x,bounds.position.y-rail_top*0.20,0),
			Vector3(maxf(0.34,length*0.011),rail_top*0.42,beam*0.56),wood)
		_box(cradle,Vector3(x,bounds.position.y+rail_top*0.10,0),
			Vector3(maxf(0.30,length*0.009),rail_top*0.37,maxf(0.28,beam*0.11)),wood)


func _build_controls() -> void:
	add_child(controls)
	var panel := PanelContainer.new()
	panel.position=Vector2(16,16)
	controls.add_child(panel)
	var inset := MarginContainer.new()
	for edge in ["left","right","top","bottom"]:
		inset.add_theme_constant_override("margin_"+edge,12)
	panel.add_child(inset)
	var column := VBoxContainer.new()
	inset.add_child(column)
	var heading := Label.new()
	heading.text="СТАПЕЛЬ  ·  ПЕРВЫЙ СПУСК"
	heading.add_theme_color_override("font_color",Color("#efc28b"))
	column.add_child(heading)
	status.text="Корпус на спусковых опорах.\nМышь — осмотр · F11 / Esc — обратно в редактор"
	column.add_child(status)
	var row := HBoxContainer.new()
	column.add_child(row)
	start.name="ReleaseHull"
	start.text="Спустить кормой"
	start.pressed.connect(release)
	row.add_child(start)
	skip.name="SkipSlipwaySlide"
	skip.text="Пропустить спуск"
	skip.pressed.connect(finish)
	row.add_child(skip)
	skip.hide()
	back.text="В редактор"
	back.pressed.connect(func(): back_requested.emit())
	row.add_child(back)


func release() -> void:
	if phase!=Phase.READY:
		return
	phase=Phase.SLIDING
	start.hide()
	skip.show()
	status.text="Корпус сходит кормой в воду…"
	set_process(true)


func _process(delta: float) -> void:
	elapsed=minf(duration,elapsed+delta)
	if elapsed>=duration:
		finish()
	else:
		_pose(smoothstep(0.0,1.0,elapsed/duration))


func _pose(progress: float) -> void:
	var x := rest_world.origin.x+travel_m*(1.0-progress)
	var transition := smoothstep(0.54,0.99,progress)
	var pitched := Basis(Vector3.BACK,INCLINE)
	var basis := pitched.slerp(rest_world.basis,transition)
	var min_above_ramp := INF
	for i in 8:
		var corner := basis*bounds.get_endpoint(i)
		min_above_ramp=minf(min_above_ramp,corner.y-SLOPE*corner.x)
	var on_ramp := _grade(x)+rail_top-min_above_ramp
	var skid := rail_top*0.64*(1.0-transition)
	var y := maxf(on_ramp+skid,lerpf(on_ramp+skid,rest_world.origin.y,transition))
	hull.global_transform=Transform3D(basis,Vector3(x,y,rest_world.origin.z))
	cradle.visible=progress<0.82
	cradle.position.y=-rail_top*transition


func finish() -> void:
	if phase!=Phase.SLIDING:
		return
	phase=Phase.AFLOAT
	hull.transform=rest_local
	cradle.hide()
	controls.hide()
	set_process(false)
	afloat.emit()
