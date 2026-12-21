extends Node3D
## Доступный мостик, надстройка крана и застеклённая кабина.
## Кран смотрит к воде (−X), но не управляется и не касается судна.
const STEEL := Color("#48555d")
const BRACE := Color("#687376")
const DECK := Color("#746954")
const CABIN := Color("#48534b")
const DARK := Color("#302f2b")
const FLOOR_WIDTH := 2.45
const CABIN_LENGTH := 3.45
const CABIN_WIDTH := 2.82
const CABIN_HEAD := 2.55
const DOOR_WIDTH := 1.36
var access_points: PackedVector3Array = []
var seaward := Vector3.LEFT
var cabin_center := Vector3.ZERO
var cabin_floor := Rect2()
var cabin_eye := Vector3.ZERO
var front_windows: Array[MeshInstance3D] = []
var hook_y := 0.0
var _batches := {}
var _walk
var _glass: StandardMaterial3D

func build(plan: Dictionary, walker) -> void:
	_walk=walker
	var x: float=plan.x
	var foot_x: float=plan.foot_x
	var z: float=plan.near_z
	var stair_z := z-4.1
	var pivot_z: float=plan.pivot_z
	# Кабина вынесена над активным пролётом: продольная ферма не загораживает вид.
	var cabin_z := pivot_z-clampf((pivot_z-z)*0.17,3.8,7.8)
	var lower: float=plan.lower
	var upper: float=plan.upper
	var stair_run := foot_x-x
	var slope := (lower-upper)/stair_run
	_build_stairs(x,foot_x,stair_z,upper,lower,slope)
	# Стыкуем только с боковым проёмом в поручнях нижней галереи и дверью наверху.
	_cross_bridge(foot_x,stair_z-1.10,z+0.12,lower,true,maxf(0.65,1.58*float(plan.unit))*0.5+0.43)
	_cross_bridge(x,stair_z-1.10,cabin_z-CABIN_WIDTH*0.5+0.06,upper,false,0.13)
	_sign(Vector3(foot_x+1.18,lower+1.37,z-1.04))
	cabin_center=Vector3(x,upper,cabin_z)
	cabin_eye=cabin_center+Vector3(-1.04,1.65,0)
	_access_cabin()
	_superstructure(cabin_center,pivot_z,float(plan.unit))
	_flush()
	access_points=PackedVector3Array([
		Vector3(foot_x,lower,z),
		Vector3(foot_x,lower,stair_z),
		Vector3(x,upper,stair_z),
		Vector3(x,upper,cabin_z-2.0),
		cabin_center,
		cabin_center+Vector3(-1.02,0,0)
	])

func _build_stairs(top_x: float, foot_x: float, z: float, upper: float, lower: float, slope: float) -> void:
	const WIDTH := 2.10
	var run := foot_x-top_x
	var count := ceili((upper-lower)/0.19)
	_walk.add_elevated_floor(Rect2(Vector2(top_x-0.04,z-WIDTH*0.5),Vector2(run+0.08,WIDTH)),
		top_x,upper,slope)
	for i in count:
		var x := top_x+run*(i+0.5)/count
		var y := upper+slope*(x-top_x)
		_box(Vector3(x,y-0.055,z),Vector3(run/count+0.019,0.11,WIDTH),DECK)
	for side: int in [-1,1]:
		var edge := z+WIDTH*0.5*side
		_bar(Vector3(top_x,upper-0.30,edge),Vector3(foot_x,lower-0.30,edge),0.18,STEEL)
		var inset := 1.20 if side>0 else 0.0
		_rail(Vector3(top_x+inset,upper+slope*inset,edge),
			Vector3(foot_x-inset,lower-slope*inset,edge))

func _cross_bridge(x: float,z0: float,z1: float,y: float,lower: bool,end_gap: float) -> void:
	var w := FLOOR_WIDTH
	var first_z1 := z1 if lower else z0+2.13
	var exit_x := x+w*0.5 if lower else x+0.36
	_bridge_deck(x-w*0.5,exit_x,z0,first_z1,y)
	if not lower:
		# У марша настил вырезан над первыми ступенями, иначе при спуске
		# с верхнего мостика приходилось бы сразу шагнуть на полметра вниз.
		_bridge_deck(x-w*0.5,x+w*0.5,first_z1,z1,y)
	for side: int in [-1,1]:
		var edge_x := x+side*w*0.5
		var stringer_start := first_z1 if not lower and side>0 else z0
		_bar(Vector3(edge_x,y-0.21,stringer_start),Vector3(edge_x,y-0.21,z1),0.19,STEEL)
		# Со стороны лестницы не пересекаем траекторию подъёма или спуска.
		var stair_opening := 2.37 if (lower and side<0) or (not lower and side>0) else 0.0
		if z1-end_gap>z0+stair_opening:
			_rail(Vector3(edge_x,y,z0+stair_opening),Vector3(edge_x,y,z1-end_gap))
	_rail(Vector3(x-w*0.5,y,z0),Vector3(exit_x,y,z0))
	if not lower:
		for side: int in [-1,1]:
			var inner := x+side*(DOOR_WIDTH*0.5+0.045)
			var outer := x+side*w*0.5
			_rail(Vector3(inner,y,z1-0.14),Vector3(outer,y,z1-0.14))


func _bridge_deck(x0: float,x1: float,z0: float,z1: float,y: float) -> void:
	var w := x1-x0
	var x := (x0+x1)*0.5
	var area := Rect2(Vector2(x0,z0),Vector2(w,z1-z0))
	_walk.add_elevated_floor(area,x,y)
	_box(Vector3(x,y-0.088,(z0+z1)*0.5),Vector3(w,0.176,z1-z0),DECK)
	var planks := ceili((z1-z0)/0.48)
	for j in planks:
		var z := lerpf(z0,z1,(float(j)+0.5)/planks)
		_box(Vector3(x,y+0.003,z),Vector3(w-0.13,0.008,0.021),DARK)

func _access_cabin() -> void:
	var p := cabin_center
	var half_x := CABIN_LENGTH*0.5
	var half_z := CABIN_WIDTH*0.5
	var sill := 0.56
	var lintel := 2.21
	cabin_floor=Rect2(Vector2(p.x-half_x,p.z-half_z),Vector2(CABIN_LENGTH,CABIN_WIDTH))
	_walk.add_elevated_floor(cabin_floor,p.x,p.y)
	_box(p+Vector3(0,-0.13,0),Vector3(CABIN_LENGTH+0.19,0.26,CABIN_WIDTH+0.22),STEEL)
	_box(p+Vector3(0,-0.025,0),Vector3(CABIN_LENGTH,0.05,CABIN_WIDTH),DECK)
	_box(p+Vector3(0,CABIN_HEAD+0.10,0),Vector3(CABIN_LENGTH+0.24,0.20,CABIN_WIDTH+0.25),CABIN)
	# Морской фасад: металлические пояса и реальные отверстия с тонким стеклом.
	var front := p.x-half_x
	_box(Vector3(front,p.y+sill*0.5,p.z),Vector3(0.13,sill,CABIN_WIDTH),CABIN)
	_box(Vector3(front,p.y+(CABIN_HEAD+lintel)*0.5,p.z),Vector3(0.13,CABIN_HEAD-lintel,CABIN_WIDTH),CABIN)
	var span := (CABIN_WIDTH-0.18)/3.0
	for i in 4:
		var z := p.z-half_z+0.09+span*i
		_box(Vector3(front,p.y+(sill+lintel)*0.5,z),Vector3(0.13,lintel-sill,0.080),CABIN)
		if i<3:
			var pane := _pane(Vector3(front+0.025,p.y+(sill+lintel)*0.5,z+span*0.5),
				Vector3(0.012,lintel-sill-0.016,span-0.075))
			front_windows.append(pane)
	_wall_guard(Vector2(front,p.z-half_z),Vector2(front,p.z+half_z),p.y)
	# Правая стенка даёт боковой обзор. Задняя глухая, вход слева.
	var far_z := p.z+half_z
	_box(Vector3(p.x,p.y+sill*0.5,far_z),Vector3(CABIN_LENGTH,sill,0.11),CABIN)
	_box(Vector3(p.x,p.y+(CABIN_HEAD+lintel)*0.5,far_z),Vector3(CABIN_LENGTH,CABIN_HEAD-lintel,0.11),CABIN)
	for offset in [-1.66,0.0,1.66]:
		_box(Vector3(p.x+offset,p.y+(sill+lintel)*0.5,far_z),Vector3(0.13,lintel-sill,0.11),CABIN)
	for offset in [-0.83,0.83]:
		_pane(Vector3(p.x+offset,p.y+(sill+lintel)*0.5,far_z-0.02),Vector3(1.54,lintel-sill-0.018,0.012))
	_wall_guard(Vector2(p.x-half_x,far_z),Vector2(p.x+half_x,far_z),p.y)
	var back := p.x+half_x
	_box(Vector3(back,p.y+CABIN_HEAD*0.5,p.z),Vector3(0.13,CABIN_HEAD,CABIN_WIDTH),CABIN)
	_wall_guard(Vector2(back,p.z-half_z),Vector2(back,p.z+half_z),p.y)
	var door_z := p.z-half_z
	for side: int in [-1,1]:
		var inner := p.x+side*DOOR_WIDTH*0.5
		var outer := p.x+side*half_x
		_box(Vector3((inner+outer)*0.5,p.y+CABIN_HEAD*0.5,door_z),
			Vector3(absf(outer-inner),CABIN_HEAD,0.13),CABIN)
		_wall_guard(Vector2(inner,door_z),Vector2(outer,door_z),p.y)
	_box(Vector3(p.x,p.y+2.335,door_z),Vector3(DOOR_WIDTH,0.43,0.13),CABIN)
	# Пульт сбоку, центральный проход к стеклу свободен.
	var desk := p+Vector3(-0.74,0.44,0.91)
	_box(desk,Vector3(0.92,0.88,0.55),DARK)
	_box(desk+Vector3.UP*0.46,Vector3(0.95,0.085,0.61),STEEL)
	var panel := Rect2(Vector2(desk.x-0.46,desk.z-0.275),Vector2(0.92,0.55))
	_walk.add_elevated_guard(panel,p.x,p.y,0.94)
	for i in 3:
		var root := desk+Vector3(-0.28+i*0.25,0.50,0)
		var knob := root+Vector3(-0.12,0.23,0)
		_bar(root,knob,0.039,BRACE)
		_box(knob,Vector3(0.077,0.075,0.094),DARK)

func _superstructure(p: Vector3,pivot_z: float,u: float) -> void:
	var size := clampf(u,0.58,1.8)
	var pivot := Vector3(p.x+3.0,p.y,pivot_z)
	var front_len := 27.5*size
	var rear_len := 10.2*size
	var beam_width := 3.10*size
	var low := pivot.y+5.0*size
	var high := low+5.1*size
	# Седло связывает базу с верхним поясом средней линии башен.
	_box(Vector3(pivot.x,pivot.y-0.55,pivot.z),Vector3(7.7*size,0.56,4.0*size),STEEL)
	for dx in [-1.22,1.22]:
		var inner := Vector3(p.x+dx,p.y-0.35,pivot.z)
		var outer := Vector3(p.x+dx,p.y-0.35,p.z)
		_bar(inner,outer,0.27*size,STEEL)
		_bar(inner-Vector3.UP*2.35*size,outer,0.21*size,BRACE)
	for sign_side: int in [-1,1]:
		var z := pivot.z+sign_side*beam_width*0.5
		_bar(Vector3(pivot.x-2.4*size,pivot.y-0.60,z),Vector3(pivot.x+2.4*size,pivot.y-0.60,z),0.26*size,STEEL)
		_bar(Vector3(pivot.x+1.8*size,pivot.y-0.35,z),Vector3(pivot.x,high,z),0.42*size,STEEL)
		_bar(Vector3(pivot.x-1.8*size,pivot.y-0.35,z),Vector3(pivot.x,high,z),0.42*size,STEEL)
		var tip := Vector3(pivot.x-front_len,low,z)
		var rear := Vector3(pivot.x+rear_len,low,z)
		var center_low := Vector3(pivot.x,low,z)
		var center_high := Vector3(pivot.x,high,z)
		var tip_high := tip+Vector3.UP*1.35*size
		var rear_high := rear+Vector3.UP*1.95*size
		_truss(tip,center_low,tip_high,center_high,6,size)
		_truss(center_low,rear,center_high,rear_high,3,size)
	for fraction in [-1.0,-0.67,-0.33,0.0,0.5,1.0]:
		var dx: float = front_len*fraction if fraction<0 else rear_len*fraction
		var x := pivot.x+dx
		_bar(Vector3(x,low,pivot.z-beam_width*0.5),Vector3(x,low,pivot.z+beam_width*0.5),0.24*size,STEEL)
	_box(Vector3(pivot.x+rear_len*0.80,low+0.58*size,pivot.z),Vector3(3.8,1.42,3.8)*size,DARK)
	_box(Vector3(pivot.x+2.9*size,low+0.60*size,pivot.z),Vector3(3.80,1.55,3.30)*size,CABIN)
	var hoist := Vector3(pivot.x-front_len*0.83,low-0.20*size,pivot.z)
	_box(hoist,Vector3(1.35,0.48,1.75)*size,STEEL)
	hook_y=p.y-1.12*size
	for side: int in [-1,1]:
		var q := hoist+Vector3(0,0,side*0.17*size)
		_bar(q,Vector3(q.x,hook_y+0.61*size,q.z),0.047*size,BRACE)
	_box(Vector3(hoist.x,hook_y+0.54*size,hoist.z),Vector3(0.58,0.44,0.65)*size,DARK)
	_bar(Vector3(hoist.x,hook_y+0.36*size,hoist.z),Vector3(hoist.x,hook_y+0.07*size,hoist.z+0.21*size),0.115*size,STEEL)
	_bar(Vector3(hoist.x,hook_y+0.07*size,hoist.z+0.21*size),Vector3(hoist.x,hook_y+0.17*size,hoist.z+0.48*size),0.115*size,STEEL)

func _truss(a: Vector3,b: Vector3,c: Vector3,d: Vector3,cells: int,u: float) -> void:
	_bar(a,b,0.29*u,STEEL)
	_bar(c,d,0.25*u,STEEL)
	for j in cells:
		var f := float(j)/cells
		var g := float(j+1)/cells
		_bar(a.lerp(b,f),c.lerp(d,f),0.17*u,BRACE)
		_bar(a.lerp(b,f),c.lerp(d,g),0.16*u,BRACE)
	_bar(b,d,0.17*u,BRACE)

func _rail(a: Vector3,b: Vector3) -> void:
	if a.distance_to(b)<0.07:
		return
	for height in [0.13,0.57,1.09]:
		_bar(a+Vector3.UP*height,b+Vector3.UP*height,0.064,BRACE)
	var count := maxi(1,ceili(a.distance_to(b)/2.20))
	for i in count+1:
		var p := a.lerp(b,float(i)/count)
		_bar(p,p+Vector3.UP*1.09,0.085,STEEL)
	var pa := Vector2(a.x,a.z)
	var pb := Vector2(b.x,b.z)
	var x_span := b.x-a.x
	var slope := (b.y-a.y)/x_span if absf(x_span)>0.01 else 0.0
	_guard_between(pa,pb,a.y,1.09,a.x,slope)

func _wall_guard(a: Vector2,b: Vector2,y: float) -> void:
	_guard_between(a,b,y,CABIN_HEAD,0.0,0.0)

func _guard_between(a: Vector2,b: Vector2,y: float,height: float,x_origin: float,slope: float) -> void:
	var area := Rect2(a.min(b), (a-b).abs()).grow(0.049)
	_walk.add_elevated_guard(area,x_origin,y,height,slope)

func _pane(center: Vector3,dims: Vector3) -> MeshInstance3D:
	if _glass==null:
		_glass=StandardMaterial3D.new()
		_glass.resource_name="Прозрачное стекло кабины"
		_glass.transparency=BaseMaterial3D.TRANSPARENCY_ALPHA
		_glass.cull_mode=BaseMaterial3D.CULL_DISABLED
		_glass.albedo_color=Color(0.72,0.86,0.87,0.12)
		_glass.roughness=0.25
		_glass.metallic_specular=0.52
	var panel := MeshInstance3D.new()
	var glass_mesh := BoxMesh.new()
	glass_mesh.size=dims
	panel.mesh=glass_mesh
	panel.position=center
	panel.material_override=_glass
	panel.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(panel)
	return panel

func _sign(at: Vector3) -> void:
	var tag := Label3D.new()
	tag.text="КРАН"
	tag.font_size=42
	tag.pixel_size=0.0075
	tag.modulate=Color("#e6cca2")
	tag.billboard=BaseMaterial3D.BILLBOARD_ENABLED
	tag.position=at
	add_child(tag)

func _box(center: Vector3,dims: Vector3,color: Color) -> void:
	_add(Transform3D(Basis.from_scale(dims),center),color)

func _bar(a: Vector3,b: Vector3,thickness: float,color: Color) -> void:
	var delta := b-a
	if delta.length_squared()<1e-8:
		return
	var unit := delta.normalized()
	var across := unit.cross(Vector3.UP if absf(unit.y)<0.9 else Vector3.RIGHT).normalized()
	var back := across.cross(unit)
	_add(Transform3D(Basis(across*thickness,delta,back*thickness),(a+b)*0.5),color)

func _add(transform: Transform3D,color: Color) -> void:
	if not _batches.has(color):
		_batches[color]=[]
	_batches[color].append(transform)

func _flush() -> void:
	for color in _batches:
		var material := StandardMaterial3D.new()
		material.albedo_color=color
		material.roughness=0.82
		var box := BoxMesh.new()
		box.material=material
		var batch := MultiMesh.new()
		batch.transform_format=MultiMesh.TRANSFORM_3D
		batch.mesh=box
		var entries: Array=_batches[color]
		batch.instance_count=entries.size()
		for i in entries.size():
			batch.set_instance_transform(i,entries[i])
		var draw := MultiMeshInstance3D.new()
		draw.multimesh=batch
		add_child(draw)
	_batches.clear()
