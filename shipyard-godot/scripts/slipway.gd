extends Node3D
## Визуальный спуск до передачи управления миру испытания. Не меняет корпус
## и не подменяет гидростатику: последняя поза равна начальной позе ShipSim.
signal afloat
signal back_requested
signal river_view_requested(enabled: bool)
signal walk_requested

const Gantry := preload("res://scripts/arrol_gantry.gd")
const Stock := preload("res://scripts/shipyard_stock.gd")
const YardWalk := preload("res://scripts/yard_walk.gd")
const GantryCrane := preload("res://scripts/gantry_crane.gd")
const Ground := preload("res://scripts/yard_ground.gd")
const YardDetail := preload("res://scripts/yard_detail.gd")
const Riverbank := preload("res://scripts/shipyard_riverbank.gd")
const LaunchEffects := preload("res://scripts/slipway_effects.gd")
const LaunchSpectators := preload("res://scripts/launch_spectators.gd")
const YardConcrete := preload("res://shaders/yard_concrete.gdshader")
const SLOPE := 0.075
const INCLINE := atan(SLOPE)
enum Phase { READY, SLIDING, AFLOAT }
var phase := Phase.READY
var skipped_launch := false
var hull: Node3D
var rest_local: Transform3D
var rest_world: Transform3D
var bounds: AABB
var coast_x := 0.0
var way_top := 0.0
var way_width := 0.0
var way_offset := 0.0
var travel_m := 0.0
var duration := 0.0
var elapsed := 0.0
var cradle := Node3D.new()
var standing_ways := Node3D.new()
var effects := LaunchEffects.new()
var spectators := LaunchSpectators.new()
var heavy_crane: Node3D
var portal := Gantry.new()
var stock := Stock.new()
var riverbank := Riverbank.new()
var walk := YardWalk.new()
var yard_detail := YardDetail.new()
var earth_banks: Array[Node3D] = []
var foundations := Node3D.new()
var foundation_y := 0.0
var river_view := CheckButton.new()
var yard_reserve := Vector2.ZERO
var keel_blocks := Node3D.new()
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


func rig(model: Node3D, box: AABB, frames: Array, saved_launch: Variant = null) -> void:
	hull=model
	bounds=box
	rest_world=hull.global_transform if saved_launch==null else saved_launch
	rest_local=hull.transform if saved_launch==null else hull.get_parent_node_3d().global_transform.affine_inverse()*rest_world
	var length := maxf(bounds.size.x,4.0)
	var beam := maxf(bounds.size.z,1.5)
	yard_reserve=Stock.reserve(length,beam)
	var rotated := rest_world*bounds
	way_top=clampf(beam*0.045,0.25,1.3)
	way_width=clampf(beam*0.081,0.42,3.8)
	way_offset=maxf(way_width*0.75,beam*0.195)
	# Даже дальний верх неподвижной дорожки ниже киля в конечной позе.
	coast_x=rotated.end.x+maxf(length*0.16,(way_top+0.65-rotated.position.y)/SLOPE)
	travel_m=coast_x-rotated.position.x+maxf(3.0,length*0.16)
	duration=clampf(6.5+length*0.025,7.0,13.5)
	walk.name="YardWalk"
	add_child(walk)
	_build_shore(length,beam,rotated)
	_build_cradle(length,beam)
	_build_controls()
	add_child(effects)
	effects.setup(bounds,frames,coast_x)
	if saved_launch==null:
		_pose(0.0)
		_build_keel_blocks(length,beam)
	else:
		phase=Phase.AFLOAT
		add_child(keel_blocks)
		keel_blocks.hide()
		cradle.hide()
		controls.hide()
		walk.set_crane_station(Rect2(),0.0)
		spectators.pose(1.0)
	set_process(false)


func _mat(c: String) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color=Color(c)
	m.roughness=0.88
	m.metallic_specular=0.22
	return m


func _box(parent: Node3D, center: Vector3, dimensions: Vector3, material: Material,
		slope := 0.0, brace_roll := 0.0) -> void:
	var model := MeshInstance3D.new()
	var shape := BoxMesh.new()
	shape.size=dimensions
	model.mesh=shape
	model.material_override=material
	model.rotation=Vector3(brace_roll,0,slope)
	model.position=center
	parent.add_child(model)


func _grade(x: float) -> float:
	return SLOPE*(x-coast_x)


func _strip(x0: float, x1: float, z: float, width: float, depth: float, level: float, material: Material, parent: Node3D = null) -> void:
	var x := (x0+x1)*0.5
	var cross := Vector3(-sin(INCLINE),cos(INCLINE),0)
	var location := Vector3(x,_grade(x)+level,z)-cross*(depth*0.5)
	_box(parent if parent else self,location,Vector3((x1-x0)/cos(INCLINE),depth,width),material,INCLINE)


func _foundation_surface(dry: Color, grime: Color, joints: float, slab_size: Vector2) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader=YardConcrete
	material.set_shader_parameter("dry",dry)
	material.set_shader_parameter("grime",grime)
	material.set_shader_parameter("joints",joints)
	material.set_shader_parameter("slab_size",slab_size)
	material.set_shader_parameter("aggregate",1.65)
	return material


func _build_shore(length: float, beam: float, rotated: AABB) -> void:
	var stone := _foundation_surface(Color("#68716f"),Color("#3b4441"),0.38,Vector2(4.5,1.8))
	var earth := Ground.surface(coast_x,0.0)
	var concrete := ShaderMaterial.new()
	concrete.shader=YardConcrete
	var iron := _mat("#4a4b50")
	var oak := _mat("#60432e")
	var dark_oak := _mat("#523625")
	var along := far_edge_guide()
	standing_ways.name="StandingWays"
	add_child(standing_ways)
	var cap := _foundation_surface(Color("#88867a"),Color("#4c5148"),0.52,Vector2(3.2,2.4))
	var yard_half := maxf(beam*0.8+1.4,yard_reserve.y*0.72+3.0)
	var xmin := coast_x-(way_top+maxf(1.0,-rotated.position.y)+1.4)/SLOPE
	var xmax := rotated.end.x+travel_m+maxf(12.0,yard_reserve.x*0.19)
	var span := Gantry.plan_span(length,beam)
	var portal_start := rotated.position.x+travel_m+length*0.022
	var portal_len := maxf(8.0,length*0.947)
	var foundation_width := minf(span*0.26,clampf(length*0.018,1.30,5.50))
	foundation_y=_grade(portal_start)+clampf(length*0.015,0.32,4.25)
	var floor_width := span-foundation_width*0.94
	var subgrade_depth := maxf(8.0,_grade(xmax)+5.0)
	_strip(xmin,xmax,0,floor_width,subgrade_depth,0.0,concrete)
	_strip(coast_x-0.8,xmax,span,floor_width,subgrade_depth,0.28,concrete)
	# Рабочая полоса с корпусом закрыта, соседний пустой спуск доступен с тыла.
	var dry_start := coast_x+1.5
	walk.add_floor(Rect2(Vector2(dry_start,span-floor_width*0.5),
		Vector2(xmax-dry_start,floor_width)),coast_x,0.28,SLOPE)
	foundations.name="LevelTowerFoundations"
	add_child(foundations)
	for row in 3:
		var row_z := (float(row)-0.5)*span
		var foundation_len := portal_len+maxf(1.4,foundation_width)
		var mid_x := portal_start+portal_len*0.5
		var depth := foundation_y+maxf(2.4,length*0.026)
		_box(foundations,Vector3(mid_x,foundation_y-depth*0.5,row_z),
			Vector3(foundation_len,depth,foundation_width),stone)
		_box(foundations,Vector3(mid_x,foundation_y-0.08,row_z),
			Vector3(foundation_len+0.22,0.16,foundation_width+0.22),cap)
	# За наклонным бетоном — плоская площадка материка, а не обрыв в море.
	var inland := maxf(35.0,length*1.55)
	var top := _grade(xmax)-0.02
	var bank_span := (yard_half+maxf(24,beam*2.35))*2.0
	_box(self,Vector3(xmax+inland*0.49,top*0.5-2.08,0),
		Vector3(inland*1.02,top+4.0,bank_span*1.2),earth)
	_box(self,Vector3(xmax+inland*0.23,top-0.08,0),
		Vector3(inland*0.46,0.36,yard_half*2.0),concrete)
	walk.add_floor(Rect2(Vector2(xmax-inland*0.02,-bank_span*0.60),
		Vector2(inland*1.02,bank_span*1.20)),0.0,top-0.08)
	walk.add_floor(Rect2(Vector2(xmax,-yard_half),
		Vector2(inland*0.46,yard_half*2.0)),0.0,top+0.10)
	var shoulders := PackedVector3Array()
	var soils: Array[ShaderMaterial] = []
	for side in [-1,1]:
		var bank_width := maxf(maxf(27,beam*2.35),span*1.5-yard_half+18.0) if side==1 else maxf(27,beam*2.35)
		var inner_wall: float = (span*(0.5 if side<0 else 1.5)+foundation_width*0.48)*side
		var bank_z: float = inner_wall+bank_width*0.5*side
		var soil := Ground.surface(coast_x,inner_wall+6.6*side)
		shoulders.append(Vector3(inner_wall,bank_width,side))
		soils.append(soil)
		_strip(coast_x-2,xmax,bank_z,bank_width,maxf(12.0,subgrade_depth),0.3,soil)
		walk.add_floor(Rect2(Vector2(dry_start,bank_z-bank_width*0.5),
			Vector2(xmax-dry_start,bank_width)),coast_x,0.30,SLOPE)
		var way_z: float=way_offset*side
		# Сплошная широкая плоскость скольжения. Стыки идут вдоль каждой
		# дорожки, опоры не соединяют её с соседней поперечными шпалами.
		_strip(xmin,xmax,way_z,way_width*1.08,way_top*0.38,way_top*0.62,dark_oak,standing_ways)
		_strip(xmin,xmax,way_z,way_width,way_top*0.38,way_top,oak,standing_ways)
		_strip(xmin+0.15,xmax-0.15,way_z+side*way_width*0.445,way_width*0.09,along,way_top+along,oak,standing_ways)
		for j in 3:
			var z: float=way_z+way_width*lerpf(-0.31,0.31,float(j)/2.0)
			_strip(xmin+0.05,xmax-0.05,z,way_width*0.2,0.012,way_top+0.014,dark_oak if j==1 else oak,standing_ways)
		var pitch := clampf(length*0.027,1.25,9.0)
		var support_x := xmin+pitch*0.5
		while support_x<xmax:
			_box(standing_ways,Vector3(support_x,_grade(support_x)+way_top*0.16,way_z),
				Vector3(pitch*0.31,way_top*0.43,way_width*1.18),dark_oak,INCLINE)
			support_x+=pitch
		for j in 5:
			var x := coast_x+1.2+float(j)*maxf(1.6,length*0.028)
			var marker_z: float = (yard_half+1.3)*side
			_box(self,Vector3(x,_grade(x)+0.58,marker_z),Vector3(0.31,0.78,0.31),iron)
			_box(self,Vector3(x,_grade(x)+0.97,marker_z),Vector3(0.44,0.16,0.44),cap)

	# Соседний пролёт читается как самостоятельное, пока пустое место
	# постройки. Пользовательский корпус по-прежнему один.
	# Пол соседнего стапеля — отдельная наклонная плита между основаниями.
	var block_len := maxf(0.50,length*0.013)
	var block_h := maxf(0.20,length*0.0024)
	for j in 17:
		var x := portal_start+length*lerpf(0.07,0.87,float(j)/16.0)
		_box(self,Vector3(x,_grade(x)+0.28+block_h*0.5,span),
			Vector3(block_len,block_h,block_len*0.53),oak,INCLINE)
		var footprint := Vector2(block_len,block_len*0.53)
		walk.blockers.append(Rect2(Vector2(x,span)-footprint*0.5,footprint))
	portal.name="ArrolGantry"
	add_child(portal)
	var hull_top := _grade(rotated.end.x+travel_m)+way_top+bounds.size.y
	portal.build(portal_start,length,beam,coast_x,SLOPE,hull_top,foundation_y,foundation_width)
	stock.name="MaterialYard"
	add_child(stock)
	stock.layout(coast_x,SLOPE,xmax,portal_start,length,span,yard_half,yard_reserve)
	var outer_left := -(span*0.5+foundation_width*0.48+maxf(27,beam*2.35))
	var outer_right := span*1.5+foundation_width*0.48+maxf(maxf(27,beam*2.35),span*1.5-yard_half+18.0)
	riverbank.name="Riverbank"
	add_child(riverbank)
	riverbank.build(coast_x,outer_left,outer_right,length)
	yard_detail.name="YardDetails"
	add_child(yard_detail)
	yard_detail.build(portal.stair_feet,coast_x,SLOPE,xmax,stock.service_lanes,stock.pads)
	_grow_berms(xmax,shoulders,soils)
	for arm in riverbank.walk_shore:
		walk.add_quay(arm.edges,arm.end)
	walk.blockers.append_array(riverbank.buildings)
	walk.blockers.append_array(riverbank.gate_stock)
	walk.blockers.append_array(stock.prop_footprints)
	for sign_position in yard_detail.sign_centers:
		walk.blockers.append(Rect2(Vector2(sign_position.x-0.85,sign_position.z-1.42),Vector2(1.7,2.84)))
	for route in portal.stair_routes:
		walk.add_stair(route)
	if not portal.crane_access.is_empty():
		heavy_crane=GantryCrane.new()
		heavy_crane.name="HeavyGantryCrane"
		add_child(heavy_crane)
		heavy_crane.build(portal.crane_access,walk)
		walk.set_crane_station(heavy_crane.cabin_floor,heavy_crane.cabin_center.y)
	_place_spectators(length,xmax,shoulders)
	var sign_left := yard_detail.sign_centers[0]
	walk.setup(Vector2(sign_left.x+2.35,sign_left.z-3.20),maxf(1300.0,length*7.0))


func _place_spectators(length: float, xmax: float, shoulders: PackedVector3Array) -> void:
	var keep_clear: Array[Rect2] = []
	for areas in [stock.pads,stock.service_lanes,yard_detail.landing_drives,
			riverbank.gate_lanes,riverbank.workshop_drives,walk.blockers]:
		keep_clear.append_array(areas)
	for i in shoulders.size():
		var bank := shoulders[i]
		var path_z := bank.x+bank.z*6.6
		keep_clear.append(Rect2(Vector2(coast_x,path_z-3.45),Vector2(xmax-coast_x,6.9)))
		var foot := portal.stair_feet[i]
		keep_clear.append(Rect2(Vector2(foot.x-5.0,foot.z-3.0),Vector2(12.0,6.0)))
	spectators.name="LaunchSpectators"
	add_child(spectators)
	spectators.populate(coast_x,SLOPE,xmax,length,shoulders,keep_clear,walk.ground)
	walk.blockers.append_array(spectators.pens)


func _grow_berms(xmax: float, shoulders: PackedVector3Array, soils: Array[ShaderMaterial]) -> void:
	var no_grass: Array[Rect2] = []
	no_grass.append_array(stock.pads)
	no_grass.append_array(stock.service_lanes)
	no_grass.append_array(yard_detail.landing_drives)
	for i in shoulders.size():
		var bank := shoulders[i]
		var side := bank.z
		var inner := bank.x
		var apron := portal.stair_feet[i]
		var keep_clear := no_grass.duplicate()
		# Вытоптанная обочина вдоль ферм, основание лестницы и подход к табличке.
		var path_z := inner+side*6.6
		keep_clear.append(Rect2(Vector2(coast_x,path_z-3.30),Vector2(xmax-coast_x,6.60)))
		keep_clear.append(Rect2(Vector2(apron.x-5.0,apron.z-2.0),Vector2(12.0,4.0)))
		var growth := Ground.new()
		growth.name="BankGrass%d" % (i+1)
		add_child(growth)
		earth_banks.append(growth)
		for j in 17:
			var x := lerpf(coast_x+6.0,xmax-4.0,float(j%8)/7.0)
			if j==0:
				x=clampf(apron.x-9.0,coast_x+5.0,xmax-4.0)
			var outward := minf(13.6+float((j+2*i)%4)*1.8,bank.y-4.3) if j<9 else bank.y-4.0
			var z := inner+side*outward
			var size := Vector2(clampf((xmax-coast_x)*0.049,2.1,7.8)*(0.72+0.12*float(j%3)),1.10+0.30*float(j%4))
			var center := Vector2(x,z)
			# Не дублируем уже высаженный островок около лестницы.
			if growth.patch_bounds.any(func(patch: Rect2): return patch.grow(0.10).has_point(center)):
				continue
			growth.seed_patch(center,size,_grade(x)+0.30,SLOPE,keep_clear,1031+i*29+j*17)
		growth.paint(soils[i])


func far_edge_guide() -> float:
	# Только низкий деревянный бортик, не металлический рельс.
	return clampf(way_width*0.05,0.023,0.075)


func _build_cradle(length: float, beam: float) -> void:
	hull.add_child(cradle)
	cradle.name="SlidingCradle"
	var pine := _mat("#946944")
	var brace := _mat("#735139")
	var foot_y := bounds.position.y-way_top*0.63
	for side in [-1,1]:
		var z: float=way_offset*side
		_box(cradle,Vector3(bounds.get_center().x,foot_y+way_top*0.20,z),
			Vector3(length*0.77,way_top*0.4,way_width*0.82),pine)
		# В оконечностях спусковые подушки выше; в середине — короткие клинья.
		for fraction in [0.20,0.25,0.44,0.56,0.75,0.80]:
			var x: float=bounds.position.x+length*fraction
			var h := way_top*(1.38 if fraction<0.3 or fraction>0.7 else 0.46)
			_box(cradle,Vector3(x,foot_y+way_top*0.38+h*0.5,z),
				Vector3(maxf(0.3,length*0.01),h,way_width*0.70),brace,0.0,-side*0.16)
	for fraction in [0.21,0.79]:
		var x: float=bounds.position.x+length*fraction
		_box(cradle,Vector3(x,bounds.position.y-way_top*0.20,0),
			Vector3(maxf(0.32,length*0.01),way_top*0.25,beam*0.46),pine)


func _build_keel_blocks(length: float, beam: float) -> void:
	keel_blocks.name="TemporaryKeelBlocks"
	add_child(keel_blocks)
	var wood := _mat("#856548")
	var stone := _mat("#85827d")
	var n := clampi(roundi(length/8.0),5,27)
	for i in n:
		var x := bounds.position.x+length*lerpf(0.14,0.86,float(i)/float(n-1))
		var keel := hull.to_global(Vector3(x,bounds.position.y,0))
		var h := maxf(0.2,keel.y-_grade(keel.x))
		var block_width := clampf(beam*0.07,0.46,2.7)
		_box(keel_blocks,keel-Vector3.UP*(h*0.73),Vector3(block_width*1.5,h*0.54,block_width*1.8),stone,INCLINE)
		_box(keel_blocks,keel-Vector3.UP*(h*0.26),Vector3(block_width,h*0.51,block_width),wood,INCLINE)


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
	river_view.name="RiverView"
	river_view.text="Вид с воды"
	river_view.tooltip_text="Низкая камера сбоку от кормы. Нажмите ещё раз для свободного осмотра."
	river_view.toggled.connect(func(on: bool): river_view_requested.emit(on))
	row.add_child(river_view)
	var stroll := Button.new()
	stroll.name="WalkYard"
	stroll.text="Прогулка по верфи · G"
	stroll.focus_mode=Control.FOCUS_NONE
	stroll.pressed.connect(func():walk_requested.emit())
	row.add_child(stroll)
	back.text="В редактор"
	back.pressed.connect(func(): back_requested.emit())
	row.add_child(back)


func release_from_crane() -> void:
	if phase==Phase.READY and walk.at_crane_station():
		release()


func release() -> void:
	if phase!=Phase.READY:
		return
	phase=Phase.SLIDING
	walk.set_crane_station(Rect2(),0.0)
	effects.start()
	# Дорожки остаются на берегу, салазки движутся с корпусом.
	keel_blocks.hide()
	start.hide()
	skip.show()
	status.text="Корпус сходит кормой в воду…"
	set_process(true)


func _process(delta: float) -> void:
	if phase!=Phase.SLIDING:
		return
	var previous := hull.global_transform
	elapsed=minf(duration,elapsed+delta)
	spectators.pose(elapsed/duration)
	if elapsed>=duration:
		hull.transform=rest_local
		effects.observe(previous,hull.global_transform,1.0)
		finish(false)
	else:
		_pose(smoothstep(0.0,1.0,elapsed/duration))
		effects.observe(previous,hull.global_transform,elapsed/duration)


func _pose(progress: float) -> void:
	var x := rest_world.origin.x+travel_m*(1.0-progress)
	var transition := smoothstep(0.54,0.99,progress)
	var pitched := Basis(Vector3.BACK,INCLINE)
	var basis := pitched.slerp(rest_world.basis,transition)
	var min_above_ramp := INF
	for i in 8:
		var corner := basis*bounds.get_endpoint(i)
		min_above_ramp=minf(min_above_ramp,corner.y-SLOPE*corner.x)
	var on_ramp := _grade(x)+way_top-min_above_ramp
	var skid := way_top*0.64*(1.0-transition)
	var y := maxf(on_ramp+skid,lerpf(on_ramp+skid,rest_world.origin.y,transition))
	hull.global_transform=Transform3D(basis,Vector3(x,y,rest_world.origin.z))
	cradle.visible=(hull.to_global(Vector3(bounds.end.x,bounds.position.y,0)).y>0.03 or progress<0.49)
	cradle.position.y=-way_top*transition


func finish(skipped := true) -> void:
	if phase!=Phase.SLIDING:
		return
	phase=Phase.AFLOAT
	skipped_launch=skipped
	effects.stop(skipped)
	spectators.pose(1.0)
	hull.transform=rest_local
	cradle.hide()
	controls.hide()
	set_process(false)
	afloat.emit()
