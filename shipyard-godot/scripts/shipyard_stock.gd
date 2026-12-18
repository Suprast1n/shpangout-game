extends Node3D
## Листы, балки и тележки — декорации рабочих зон, не части судна.
const STEEL := Color("#48555a")
const SHEET := Color("#526167")
const DARK := Color("#333b3d")
const RUST := Color("#775740")
const WOOD := Color("#765b40")
const CHOCK := Color("#b09a77")
const PAVING := Color("#777870")
var pads: Array[Rect2] = []
var service_lanes: Array[Rect2] = []
var prop_footprints: Array[Rect2] = []
var plate_stacks := 0
var beam_bundles := 0
var trolley_count := 0
var _grade_x := 0.0
var _grade_slope := 0.0
var _groups: Dictionary = {}
var _wheels: Array[Transform3D] = []


static func reserve(length: float, beam: float) -> Vector2:
	# Фиксированный габарит на весь показ спуска. Следующий показ получает
	# новый запас крупным шагом, если судно вышло из предыдущего диапазона.
	return Vector2(maxf(28.0,ceilf((length+8.0)/12.0)*12.0),
		maxf(10.0,ceilf((beam+4.0)/3.0)*3.0))


func layout(coast: float,slope: float,xmax: float,origin: float,length: float,
		span: float,yard_half: float,reserve_size: Vector2) -> void:
	_grade_x=coast
	_grade_slope=slope
	var u := clampf(length/60.0,0.78,1.08)
	var size := Vector2(clampf(reserve_size.x*0.28,24.0,45.0),9.2*u)
	var x := clampf(origin+length*0.79,coast+size.x/2.0+2.0,xmax-size.x/2.0-1.0)
	var first_z := -maxf(yard_half+size.y*0.5+3.1,span*0.5+size.y*0.5+5.0)
	var second_z := maxf(yard_half+size.y*0.5+3.1,span*1.5+size.y*0.5+5.0)
	var lane_start := coast-14.0
	for z in [0.0,span]:
		service_lanes.append(Rect2(lane_start,z-span*0.5,xmax-lane_start,span))
	for side_index in 2:
		var z := first_z if side_index==0 else second_z
		var pad := Rect2(Vector2(x-size.x*0.5,z-size.y*0.5),size)
		pads.append(pad)
		var angle := atan(slope)
		# Тонкий слой утрамбованной рабочей площадки, поверхность по уклону.
		_box_world(Vector3(x,_surface(x)-0.055,z),Vector3(size.x/cos(angle),0.14,size.y),PAVING,angle)
		_plate_pile(Vector2(x-size.x*0.28,z-u*1.75),u*5.6,u*1.92,8 if side_index==0 else 6)
		_plate_pile(Vector2(x-size.x*0.06,z+u*1.68),u*4.4,u*1.55,5)
		_plate_pile(Vector2(x-size.x*0.33,z+u*1.45),u*3.1,u*1.71,4)
		_beams(Vector2(x+size.x*0.27,z-u*1.70),u*7.7,u)
		_trolley(Vector2(x+size.x*0.22,z+u*1.67),u)
	_flush()


func _surface(x: float) -> float:
	# Совпадает с уровнем внешней насыпи, немного выше рабочей площадки.
	return (x-_grade_x)*_grade_slope+0.35


func _local_position(o: Vector2,p: Vector3) -> Vector3:
	return Vector3(o.x,_surface(o.x),o.y)+Basis(Vector3.BACK,atan(_grade_slope))*p


func _part(o: Vector2,p: Vector3,d: Vector3,c: Color) -> void:
	_box_world(_local_position(o,p),d,c,atan(_grade_slope))


func _box_world(center: Vector3,dims: Vector3,color: Color,angle: float) -> void:
	if not _groups.has(color):
		_groups[color]=[]
	_groups[color].append(Transform3D(Basis(Vector3.BACK,angle)*Basis.from_scale(dims),center))


func _track(o: Vector2,l: float,w: float) -> void:
	prop_footprints.append(Rect2(o-Vector2(l,w)*0.5,Vector2(l,w)))


func _plate_pile(o: Vector2,length: float,width: float,n: int) -> void:
	plate_stacks+=1
	_track(o,length*1.07,width*1.17)
	for side in [-1,1]:
		_part(o,Vector3(length*0.27*side,0.065,0),Vector3(0.18,0.13,width*1.12),WOOD)
	for i in n:
		var u := float(i)
		var thickness := 0.038
		var dx := 0.12*sin(2.4*u)
		var dz := 0.075*cos(3*u)
		var h := 0.151+u*(thickness+0.016)
		_part(o,Vector3(dx,h,dz),Vector3(length-0.037*u,thickness,width-0.025*u),
			RUST if i==2 else (SHEET if i%2==0 else STEEL))
		if i==n-1:
			_part(o,Vector3(dx+length*0.385,h+0.021,dz-0.21),Vector3(0.31,0.006,0.05),CHOCK)


func _beams(o: Vector2,length: float,u: float) -> void:
	beam_bundles+=1
	_track(o,length*1.04,2.50*u)
	for side in [-1,1]:
		_part(o,Vector3(length*0.31*side,0.071,0),Vector3(0.19,0.14,2.45*u),WOOD)
	for row in 2:
		for i in (5 if row==0 else 4):
			var z := (float(i)-2.0+float(row)*0.5)*0.43*u
			var x := sin(float(i)*2.3+row)*0.22
			var b := 0.155+row*0.32*u
			var w := 0.34*u
			var c := STEEL if i%3==0 else DARK
			_part(o,Vector3(x,b+0.015,z),Vector3(length,0.047,w),c)
			_part(o,Vector3(x,b+0.15*u,z),Vector3(length,0.30*u,0.10*u),c)
			_part(o,Vector3(x,b+0.31*u,z),Vector3(length,0.048,w),STEEL)
	for side in [-1,1]:
		_part(o,Vector3(side*length*0.25,0.15+0.64*u,0),Vector3(0.09,0.035,1.61*u),RUST)


func _trolley(o: Vector2,u: float) -> void:
	trolley_count+=1
	_track(o,3.8*u,1.7*u)
	_part(o,Vector3(0,0.36,0)*u,Vector3(3.35,0.22,1.45)*u,DARK)
	for i in 7:
		_part(o,Vector3((i-3)*0.45,0.50,0)*u,Vector3(0.43,0.085,1.47)*u,WOOD)
	for x in [-1.12,1.12]:
		for z in [-0.66,0.66]:
			var p := _local_position(o,Vector3(x,0.246,z)*u)
			var base := Basis(Vector3.BACK,atan(_grade_slope))*Basis(Vector3.RIGHT,PI*0.5)
			_wheels.append(Transform3D(base.scaled_local(Vector3(0.49,0.15,0.49)*u),p))
		_part(o,Vector3(x,0.65,0)*u,Vector3(0.18,0.13,1.38)*u,CHOCK)
	for j in 3:
		_part(o,Vector3(-0.15,0.74+j*0.055,0.08)*u,Vector3(2.45,0.042,0.91)*u,SHEET)


func _mesh_batch(transforms: Array,shape: Mesh,color: Color) -> void:
	var batch := MultiMesh.new()
	batch.transform_format=MultiMesh.TRANSFORM_3D
	batch.mesh=shape
	batch.instance_count=transforms.size()
	for i in transforms.size():
		batch.set_instance_transform(i,transforms[i])
	var surface := StandardMaterial3D.new()
	surface.albedo_color=color
	surface.roughness=0.78
	surface.metallic=0.28 if color in [STEEL,SHEET,DARK,RUST] else 0.0
	var instance := MultiMeshInstance3D.new()
	instance.multimesh=batch
	instance.material_override=surface
	add_child(instance)


func _flush() -> void:
	for color in _groups:
		_mesh_batch(_groups[color],BoxMesh.new(),color)
	var wheel := CylinderMesh.new()
	wheel.height=1.0
	wheel.top_radius=0.5
	wheel.bottom_radius=0.5
	wheel.radial_segments=12
	_mesh_batch(_wheels,wheel,DARK)
	_groups.clear()
	_wheels.clear()
