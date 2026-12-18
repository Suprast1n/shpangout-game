extends Node3D
## Листы, балки и тележки — декорации рабочих зон, не части судна.
const STEEL := Color("#48555a")
const SHEET := Color("#526167")
const DARK := Color("#333b3d")
const RUST := Color("#775740")
const WOOD := Color("#765b40")
const CHOCK := Color("#b09a77")
const TIMBER := Color("#af8758")
const TIMBER_EDGE := Color("#866842")
const Ground := preload("res://scripts/yard_ground.gd")
const PAVING := Color("#777870")
var pads: Array[Rect2] = []
var service_lanes: Array[Rect2] = []
var prop_footprints: Array[Rect2] = []
var plate_stacks := 0
var beam_bundles := 0
var timber_stacks := 0
var plate_types: Dictionary = {}
var profile_types: Dictionary = {}
var trolley_count := 0
var _grade_x := 0.0
var _grade_slope := 0.0
var _groups: Dictionary = {}
var _wheels: Array[Transform3D] = []
var _shell_sheets: Array[Transform3D] = []


static func reserve(length: float, beam: float) -> Vector2:
	# Фиксированный габарит на весь показ спуска. Следующий показ получает
	# новый запас крупным шагом, если судно вышло из предыдущего диапазона.
	return Vector2(maxf(28.0,ceilf((length+8.0)/12.0)*12.0),
		maxf(10.0,ceilf((beam+4.0)/3.0)*3.0))


func layout(coast: float,slope: float,xmax: float,origin: float,length: float,
		span: float,yard_half: float,reserve_size: Vector2) -> void:
	_grade_x=coast
	_grade_slope=slope
	var big := length>=92.0
	var u := clampf(length/60.0,0.84,1.08)
	var size := Vector2(clampf(reserve_size.x*0.43,66.0,119.0),18.6) if big else Vector2(clampf(reserve_size.x*0.5,26.0,43.0),10.0*u)
	var x := clampf(origin+length*0.75,coast+size.x/2.0+2.0,xmax-size.x/2.0-1.0)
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
		if big:
			_stock_liner(x,z,size.x,side_index)
		else:
			_plate_pile(Vector2(x-size.x*0.29,z-u*1.88),u*6.6,u*2.08,9)
			_plate_pile(Vector2(x-size.x*0.07,z+u*1.96),u*5.2,u*1.70,7,"thick")
			_plate_pile(Vector2(x-size.x*0.33,z+u*1.69),u*3.6,u*1.88,5,"tapered")
			_beams(Vector2(x+size.x*0.27,z-u*1.93),u*8.15,u,"channel" if side_index==1 else "i")
			_trolley(Vector2(x+size.x*0.26,z+u*1.71),u)
			_lumber(Vector2(x+u*2.7,z+u*1.72),u*2.94,u*1.45,3)
	_flush()


func _stock_liner(x: float,z: float,length: float,side_index: int) -> void:
	# Два ряда листового металла, отдельно длинномер и поперечные проезды.
	# Повторяются зоны, а не идентичные стопки.
	for j in 4:
		var cx := x+length*(float(j)-1.5)*0.21
		_plate_pile(Vector2(cx,z-5.62),8.9-0.64*(j%3),2.18+0.14*(j%2),14-(j+side_index)%4,"tapered" if j%2==0 else "flat")
		_plate_pile(Vector2(cx+0.9,z-2.22),6.95+0.37*(j%3),2.08,10+(j+side_index)%3,"thick" if j==1 else "flat")
		if j!=2:
			_beams(Vector2(cx+1.0,z+4.90),11.4+float(j%2)*2.1,1.12,["i","channel","angle","angle"][j])
		if j%2==0:
			_trolley(Vector2(cx,z+1.26),1.08)
		if j==1:
			_lumber(Vector2(cx-0.9,z+1.45),7.4,1.96,5+side_index)
		if j==3:
			_plate_pile(Vector2(cx-0.9,z+1.45),7.4,1.96,9+side_index)
	var cx := x+length*0.34
	_plate_pile(Vector2(cx,z+7.82),7.25,1.40,6)
	_lumber(Vector2(x-length*0.31,z+7.74),6.2,1.68,6)
	_lumber(Vector2(x+length*0.10,z+7.78),5.0,1.46,4)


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


func _plate_pile(o: Vector2,length: float,width: float,n: int,kind := "flat") -> void:
	plate_stacks+=1
	plate_types[kind]=true
	_track(o,length*1.07,width*1.17)
	for side in [-1,1]:
		_part(o,Vector3(length*0.27*side,0.065,0),Vector3(0.18,0.13,width*1.12),WOOD)
	for i in n:
		var u := float(i)
		var thickness := 0.088 if kind=="thick" else 0.038
		var dx := 0.12*sin(2.4*u)
		var dz := 0.075*cos(3*u)
		var h := 0.151+u*(thickness+0.016)
		var dims := Vector3(length-0.037*u,thickness,width-0.025*u)
		if kind=="tapered":
			var basis := Basis(Vector3.BACK,atan(_grade_slope)).scaled_local(dims)
			_shell_sheets.append(Transform3D(basis,_local_position(o,Vector3(dx,h,dz))))
		else:
			_part(o,Vector3(dx,h,dz),dims,RUST if kind=="thick" or i==2 else (SHEET if i%2==0 else STEEL))
		if i==n-1:
			_part(o,Vector3(dx+length*0.31,h+thickness*0.5+0.003,dz-0.21),Vector3(0.31,0.006,0.05),CHOCK)


func _beams(o: Vector2,length: float,u: float,profile: String) -> void:
	beam_bundles+=1
	profile_types[profile]=true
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
			var web_z := z if profile=="i" else z-w*0.37
			_part(o,Vector3(x,b+0.15*u,web_z),Vector3(length,0.30*u,0.087*u),c)
			if profile!="angle":
				_part(o,Vector3(x,b+0.31*u,z),Vector3(length,0.048,w),STEEL)
	for side in [-1,1]:
		_part(o,Vector3(side*length*0.25,0.15+0.64*u,0),Vector3(0.09,0.035,1.61*u),RUST)


func _lumber(o: Vector2,length: float,width: float,rows: int) -> void:
	timber_stacks+=1
	_track(o,length*1.04,width*1.12)
	for side in [-1,1]:
		_part(o,Vector3(side*length*0.31,0.076,0),Vector3(0.18,0.15,width*1.10),CHOCK)
	for j in rows:
		var y := 0.194+float(j)*0.103
		for i in 6:
			var z := width*(float(i-2.5)/6.0)
			var dx := 0.10*sin(float(i*5+j*3))
			_part(o,Vector3(dx,y,z),Vector3(length-0.032*float(i),0.077,width*0.157),
				TIMBER_EDGE if (i+j*2)%7==0 else TIMBER)
		for side in [-1,1]:
			_part(o,Vector3(side*length*0.25,y+0.05,0),Vector3(0.10,0.023,width*1.05),WOOD)


func _taper_mesh() -> ArrayMesh:
	# Одно пятно под обшивку: оба конца скошены, один заметно уже.
	var outline := [Vector2(-0.5,-0.5),Vector2(0.5,-0.28),Vector2(0.44,0.35),Vector2(-0.47,0.50)]
	var surface := SurfaceTool.new()
	surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	for face in 2:
		var y := 0.5 if face==0 else -0.5
		var indices := [0,1,2,0,2,3] if face==0 else [0,2,1,0,3,2]
		for j in indices:
			var point: Vector2=outline[j]
			surface.set_normal(Vector3(0,y*2.0,0))
			surface.add_vertex(Vector3(point.x,y,point.y))
	for j in outline.size():
		var a: Vector2=outline[j]
		var b: Vector2=outline[(j+1)%outline.size()]
		var n := Vector3(b.y-a.y,0,a.x-b.x).normalized()
		for p in [Vector3(a.x,0.5,a.y),Vector3(b.x,-0.5,b.y),Vector3(b.x,0.5,b.y),
			Vector3(a.x,0.5,a.y),Vector3(a.x,-0.5,a.y),Vector3(b.x,-0.5,b.y)]:
			surface.set_normal(n)
			surface.add_vertex(p)
	return surface.commit()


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
	instance.material_override=Ground.surface(_grade_x,0.0,true) if color==PAVING else surface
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
	_mesh_batch(_shell_sheets,_taper_mesh(),SHEET)
	_groups.clear()
	_wheels.clear()
	_shell_sheets.clear()
