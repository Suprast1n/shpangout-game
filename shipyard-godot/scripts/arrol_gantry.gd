extends Node3D
## Два пролёта и три ряда решётчатых башен, по фотографии H1247.
## Декорация стапеля: нет коллизий, механики кранов или нагрузки на судно.
var bay_span := 0.0
var tower_count := 0
var paired_spans := 2
var y_top := 0.0
var deck_y := 0.0
var lower_girder_depth := 0.0
var foundation_top := 0.0
var tower_foot_levels: PackedFloat32Array = []
var pedestal_transforms: Array[Transform3D] = []
var base_plate_transforms: Array[Transform3D] = []
var member_count := 0
var stairs_count := 0
var crosswalk_count := 0
var trolley_count := 0
var hoist_lowest_y := INF
var crane_access: Dictionary = {}
var stair_feet := PackedVector3Array()
var stair_routes: Array[Dictionary] = []
var _unit := 1.0
var _beam := 0.42
var _groups: Dictionary = {}
const STEEL := Color("#3d4851")
const BRACE := Color("#545a5d")
const DECK := Color("#82745e")
const STONE := Color("#989588")
const BASE_PLATE := Color("#32363a")
const BRIDGE := Color("#495561")


static func plan_span(length: float, beam: float) -> float:
	# На модели 270 м близко к 37 м между рядами исторического портала.
	return maxf(beam+clampf(length*0.028,3.4,8.0),maxf(7.5,length*(36.8808/270.0)))


func build(x0: float, length: float, beam: float, coast_x: float, slope: float, hull_top: float, base_level: float, foundation_width: float) -> void:
	bay_span=plan_span(length,beam)
	var run := maxf(length*0.947,8.0)
	var intervals := clampi(roundi(run/24.4),4,10)
	tower_count=(intervals+1)*3
	_unit=clampf(length/270.0,0.17,2.1)
	_beam=0.56*_unit
	foundation_top=base_level
	y_top=maxf(foundation_top+maxf(8.0,65.0*_unit),hull_top+maxf(5.5,12.0*_unit))
	var ground_high := _grade(x0+run,coast_x,slope)
	deck_y=lerpf(maxf(foundation_top,ground_high),y_top,0.49)
	lower_girder_depth=maxf(1.4,6.45*_unit)
	var step := run/float(intervals)
	if length>=92.0:
		var crane_x := x0+step*(floorf(intervals*0.43)+0.50)
		var lower := deck_y+maxf(0.08,_beam*0.45)*0.5
		var upper := y_top+0.78
		var need := (crane_x+1.40*(upper-lower)-x0)/step
		var stair_bay := clampi(ceili(need-0.50),1,intervals-1)
		var foot_x := x0+step*(stair_bay+0.50)
		# У очень тесных порталов не ставим лестницу почти вертикально.
		if foot_x-crane_x>=1.13*(upper-lower):
			crane_access={"x":crane_x,"foot_x":foot_x,"lower":lower,"upper":upper,
				"near_z":-bay_span*0.50,"pivot_z":bay_span*0.50,"unit":_unit}
	for row in 3:
		var z := (float(row)-0.5)*bay_span
		var outside := -1 if row==0 else (1 if row==2 else 0)
		var walk_width := maxf(0.65,1.58*_unit)
		var stair_width := maxf(0.78,1.76*_unit)
		var stair_at := x0+step*1.35
		for i in intervals+1:
			var x := x0+step*i
			_tower(Vector3(x,foundation_top,z),foundation_width)
			if i==intervals:
				continue
			_truss(Vector3(x,y_top-2.8*_unit,z),Vector3(x+step,y_top-2.8*_unit,z),3.7*_unit,4)
			_truss(Vector3(x,deck_y-lower_girder_depth,z),Vector3(x+step,deck_y-lower_girder_depth,z),lower_girder_depth,5,true)
			var branch_x: float=crane_access.get("foot_x",INF) if row==0 else INF
			var branch_here := branch_x>x and branch_x<x+step
			_walkway(Vector3(x,deck_y,z),Vector3(x+step,deck_y,z),walk_width,
				branch_x if branch_here else stair_at,outside,2.50 if branch_here else stair_width)
		# Торцы галереи закрыты, лестничные проёмы на боковой стороне остаются открыты.
		var guard := maxf(0.52,1.02*_unit)
		for edge_x in [x0,x0+run]:
			for h in [guard,guard*0.49]:
				_bar(Vector3(edge_x,deck_y+h,z-walk_width*0.5),
					Vector3(edge_x,deck_y+h,z+walk_width*0.5),maxf(0.034,_beam*0.18),BRACE)
		if outside!=0:
			_stairs(stair_at,z,_grade(stair_at,coast_x,slope),slope,stair_width,outside,
				Rect2(x0,z-walk_width*0.5,run,walk_width))
	for i in intervals+1:
		var x := x0+step*i
		# Поперечные фермы соединяют наружный и общий ряд, без крыши.
		for bay in 2:
			var z := (float(bay)-0.5)*bay_span
			_truss(Vector3(x,y_top-2.4*_unit,z),Vector3(x,y_top-2.4*_unit,z+bay_span),2.6*_unit,7)
			if i in [1,intervals>>1,intervals-1]:
				_crosswalk(x,z,z+bay_span)
			if (i==2 and bay==0) or (i==intervals-2 and bay==1):
				var crane_x := x+step*0.32
				_truss(Vector3(crane_x,y_top-3.1*_unit,z),Vector3(crane_x,y_top-3.1*_unit,z+bay_span),2.3*_unit,7)
				_bridge(crane_x,z,z+bay_span,hull_top)
	_flush()


func _grade(x: float, coast_x: float, slope: float) -> float:
	return slope*(x-coast_x)


func _tower(ground: Vector3, foundation_width: float) -> void:
	# Каждая нога стоит на отдельной тумбе, а не утоплена в общей плите.
	var pad_width := clampf(1.02*_unit,0.30,foundation_width*0.27)
	var pad_height := maxf(0.22,0.70*_unit)
	var plate_height := maxf(0.05,0.10*_unit)
	var bottom := minf(maxf(0.53,2.30*_unit),(foundation_width-pad_width)*0.5-0.045)
	var head := bottom*0.58
	var bottom_y := ground.y+pad_height+plate_height
	tower_foot_levels.append(bottom_y)
	var rise := y_top-bottom_y
	var braces := clampi(ceili(rise/maxf(2.4,6.8*_unit)),4,12)
	var corners := [Vector2(-1,-1),Vector2(-1,1),Vector2(1,1),Vector2(1,-1)]
	for i in 4:
		var a: Vector2=corners[i]
		var b: Vector2=corners[(i+1)%4]
		var p := Vector3(ground.x+a.x*bottom,bottom_y,ground.z+a.y*bottom)
		var q := Vector3(ground.x+a.x*head,y_top,ground.z+a.y*head)
		_box(Vector3(p.x,ground.y+pad_height*0.5-0.015,p.z),
			Vector3(pad_width,pad_height+0.03,pad_width),STONE)
		_box(p-Vector3.UP*plate_height*0.5,
			Vector3(pad_width*0.81,plate_height,pad_width*0.81),BASE_PLATE)
		_bar(p,q,_beam,STEEL)
		var join_at := p.lerp(q,clampf((deck_y-bottom_y)/rise,0.0,1.0))
		_box(join_at,Vector3(maxf(0.17,_beam*0.94),maxf(0.26,_beam*1.65),maxf(0.12,_beam*0.80)),BRACE)
		for j in braces:
			var f0 := float(j)/float(braces)
			var f1 := float(j+1)/float(braces)
			var r0 := lerpf(bottom,head,f0)
			var r1 := lerpf(bottom,head,f1)
			var low := p.lerp(q,f0)
			var high := p.lerp(q,f1)
			var other_low := Vector3(ground.x+b.x*r0,low.y,ground.z+b.y*r0)
			var other_high := Vector3(ground.x+b.x*r1,high.y,ground.z+b.y*r1)
			_bar(low,other_low,_beam*0.50,BRACE)
			_bar(low,other_high,_beam*0.37,BRACE)
			_bar(other_low,high,_beam*0.37,BRACE)
			if j==braces-1:
				_bar(high,other_high,_beam*0.55,STEEL)


func _truss(a: Vector3, b: Vector3, depth: float, cells: int, double_lace := false) -> void:
	var lift := Vector3.UP*depth
	_bar(a,b,_beam*1.25,STEEL)
	_bar(a+lift,b+lift,_beam*1.36,STEEL)
	for j in cells:
		var left := a.lerp(b,float(j)/cells)
		var right := a.lerp(b,float(j+1)/cells)
		_bar(left,left+lift,_beam*0.55,BRACE)
		if j%2==0:
			_bar(left,right+lift,_beam*0.58,BRACE)
		else:
			_bar(left+lift,right,_beam*0.58,BRACE)
		if double_lace:
			_bar(left+lift,right,_beam*0.43,BRACE) if j%2==0 else _bar(left,right+lift,_beam*0.43,BRACE)
	_bar(b,b+lift,_beam*0.55,BRACE)


func _walkway(a: Vector3,b: Vector3,width: float,stair_x: float,side: int,stair_width: float) -> void:
	_box((a+b)*0.5,Vector3(b.x-a.x+0.02,maxf(0.08,_beam*0.45),width),DECK)
	var rail := maxf(0.52,1.02*_unit)
	for edge_side in [-1,1]:
		var edge := Vector3(0,0,width*0.5*edge_side)
		var lo := stair_x-stair_width*0.5
		var hi := stair_x+stair_width*0.5
		var bottom := a+edge
		var end := b+edge
		var split: bool=edge_side==side and lo>a.x and hi<b.x
		var top := Vector3.UP*rail
		var gauge := maxf(0.034,_beam*0.18)
		var mid := Vector3.UP*rail*0.49
		if split:
			var rail_end := Vector3(lo,a.y,bottom.z)
			var rail_start := Vector3(hi,a.y,bottom.z)
			_bar(bottom+top,rail_end+top,gauge,BRACE)
			_bar(rail_start+top,end+top,gauge,BRACE)
			_bar(bottom+mid,rail_end+mid,gauge,BRACE)
			_bar(rail_start+mid,end+mid,gauge,BRACE)
			_bar(bottom+Vector3.UP*0.14,rail_end+Vector3.UP*0.14,gauge,STEEL)
			_bar(rail_start+Vector3.UP*0.14,end+Vector3.UP*0.14,gauge,STEEL)
			_bar(rail_end,rail_end+top,gauge,BRACE)
			_bar(rail_start,rail_start+top,gauge,BRACE)
		else:
			_bar(bottom+top,end+top,gauge,BRACE)
			_bar(bottom+mid,end+mid,gauge,BRACE)
			_bar(bottom+Vector3.UP*0.14,end+Vector3.UP*0.14,gauge,STEEL)
		for i in 7:
			var post := bottom.lerp(end,float(i)/6.0)
			if not split or post.x<lo or post.x>hi:
				_bar(post,post+top,gauge,BRACE)


func _crosswalk(x: float, z0: float, z1: float) -> void:
	# Высотный служебный проход на поперечной ферме. Доступный игроку
	# маршрут по нижней галерее и лестницам остаётся прежним.
	crosswalk_count+=1
	var width := maxf(0.52,1.24*_unit)
	var deck_height := maxf(0.06,0.12*_unit)
	var deck_center := y_top+0.20*_unit+deck_height*0.5
	var clear := maxf(0.32,1.48*_unit)
	var a := Vector3(x,deck_center,z0+clear)
	var b := Vector3(x,deck_center,z1-clear)
	_box((a+b)*0.5,Vector3(width,deck_height,b.z-a.z),DECK)
	var rail := maxf(0.54,1.04*_unit)
	var thickness := maxf(0.033,0.064*_unit)
	var posts := clampi(ceili((b.z-a.z)/maxf(0.75,2.50*_unit)),4,22)
	for sign_side: int in [-1,1]:
		var edge := Vector3(sign_side*width*0.5,0,0)
		for height in [rail,rail*0.49]:
			var lift: Vector3 = Vector3.UP*height
			_bar(a+edge+lift,b+edge+lift,thickness,BRACE)
		_box((a+b)*0.5+edge+Vector3.UP*0.065,Vector3(thickness,0.13,b.z-a.z),STEEL)
		for j in posts+1:
			var post := a.lerp(b,float(j)/posts)+edge
			_bar(post,post+Vector3.UP*rail,thickness,BRACE)

func _stairs(x: float, row_z: float, surface_y: float, slope: float, width: float, side: int, catwalk: Rect2) -> void:
	var z := row_z+side*(width+maxf(0.8,_unit*1.8))
	var rise := maxf(1.0,(deck_y-surface_y-0.36)/(1.0+slope*1.23))
	var step_count := clampi(ceili(rise/maxf(0.19,_unit*0.29)),9,92)
	var run := rise*1.23
	var a := Vector3(x+run,surface_y+slope*run+0.36,z)
	var b := Vector3(x,deck_y,z)
	var rail := maxf(0.53,_unit)
	for k in [-1,1]:
		var edge := Vector3(0,0,0.5*width*k)
		_bar(a+edge,b+edge,_beam*0.59,STEEL)
		_bar(a+edge+Vector3.UP*rail,b+edge+Vector3.UP*rail,maxf(0.04,_beam*0.19),BRACE)
		for i in 8:
			var post := a.lerp(b,float(i)/7)+edge
			_bar(post,post+Vector3.UP*rail,maxf(0.042,_beam*0.18),BRACE)
	for i in step_count+1:
		var step := a.lerp(b,float(i)/step_count)
		_box(step,Vector3(run/step_count*1.07,maxf(0.05,_unit*0.08),width),DECK)
	# Мостик подходит к боку верхней ступени. Не накрываем им марш:
	# иначе при спуске у края появляется ступень почти в метр.
	var landing_z0 := minf(row_z,z-side*width*0.39)
	var landing_z1 := maxf(row_z,z-side*width*0.39)
	var platform := Vector3(x,deck_y,(landing_z0+landing_z1)*0.5)
	_box(platform,Vector3(width,maxf(0.08,_beam*0.43),landing_z1-landing_z0+0.12),DECK)
	_box(Vector3(x-width*0.23,deck_y,z),Vector3(width*0.58,maxf(0.08,_beam*0.43),width),DECK)
	for f in [0.24,0.53,0.81]:
		var p := a.lerp(b,f)
		_bar(Vector3(p.x,surface_y+slope*(p.x-x),p.z),p,_beam*0.65,STEEL)
	# Принимаем ноги игрока на верхней грани настила, не под ступенями.
	var deck_face := deck_y+maxf(0.08,_beam*0.43)*0.5
	var tread_lift := maxf(0.05,_unit*0.08)*0.5
	var e := 0.035
	stair_routes.append({
		"foot":a+Vector3.UP*tread_lift,"head":b+Vector3.UP*tread_lift,
		"flight":Rect2(x-e,z-width*0.5,run+e*2.0,width),
		"landing":Rect2(x-width*0.5,landing_z0-0.06,width,landing_z1-landing_z0+0.12),
		"threshold":Rect2(x-width*0.52,z-width*0.5,width*0.58,width),
		"catwalk":catwalk,"deck_y":deck_face
	})
	stair_feet.append(a)
	stairs_count+=1


func _bridge(x: float,z0: float,z1: float,hull_top: float) -> void:
	# Тележка на двух верхних направляющих, с приводом, канатом и обоймой.
	# Груз не подвешен, крюк всегда выше верхней точки корпуса при спуске.
	trolley_count+=1
	var u := _unit
	var y := y_top-2.65*u
	for dx in [-0.95,0.95]:
		_bar(Vector3(x+dx*u,y,z0+0.3*u),Vector3(x+dx*u,y,z1-0.3*u),maxf(0.036,0.145*u),STEEL)
	var z := lerpf(z0,z1,0.36 if trolley_count==1 else 0.62)
	var p := Vector3(x,y+0.4*u,z)
	_box(p,Vector3(2.42,0.49,3.54)*u,BRIDGE)
	for dx in [-0.96,0.96]:
		for dz in [-1.22,1.22]:
			_box(p+Vector3(dx,-0.36,dz)*u,Vector3(0.31,0.37,0.58)*u,STEEL)
	_box(p+Vector3(-0.49,0.54,0.34)*u,Vector3(1.0,0.84,1.30)*u,BRIDGE)
	_box(p+Vector3(0.57,0.40,-0.72)*u,Vector3(0.59,0.55,0.76)*u,BRACE)
	_box(p+Vector3(-1.28,-0.91,0.74)*u,Vector3(0.88,1.56,1.38)*u,BRIDGE)
	_box(p+Vector3(-1.734,-0.67,0.74)*u,Vector3(0.025,0.59,0.91)*u,STEEL)
	var low := maxf(y_top-7.9*u,hull_top+maxf(1.2,2.5*u))
	for dz in [-0.19,0.19]:
		var q := Vector3(x,y-0.55*u,z+dz*u)
		_bar(q,Vector3(q.x,low+0.58*u,q.z),maxf(0.022,0.052*u),BRACE)
	_box(Vector3(x,low+0.56*u,z),Vector3(0.53,0.45,0.66)*u,STEEL)
	_bar(Vector3(x,low+0.36*u,z),Vector3(x,low+0.05*u,z+0.14*u),maxf(0.035,0.12*u),BRACE)
	_bar(Vector3(x,low+0.05*u,z+0.14*u),Vector3(x,low+0.11*u,z+0.38*u),maxf(0.035,0.12*u),BRACE)
	hoist_lowest_y=minf(hoist_lowest_y,low)


func _box(center: Vector3, dims: Vector3,c: Color) -> void:
	_add(c,Transform3D(Basis.from_scale(dims),center))


func _bar(a: Vector3,b: Vector3, thickness: float,c: Color) -> void:
	var along := b-a
	if along.length_squared()<0.000001:
		return
	var unit := along.normalized()
	var across := unit.cross(Vector3.UP if absf(unit.y)<0.92 else Vector3.RIGHT).normalized()
	var back := across.cross(unit)
	_add(c,Transform3D(Basis(across*thickness,along,back*thickness),(a+b)*0.5))


func _add(c: Color, t: Transform3D) -> void:
	if not _groups.has(c):
		_groups[c]=[]
	_groups[c].append(t)
	member_count+=1


func _flush() -> void:
	# Те же трансформации для проверки без рендера (headless MultiMesh их не хранит).
	pedestal_transforms.assign(_groups.get(STONE,[]))
	base_plate_transforms.assign(_groups.get(BASE_PLATE,[]))
	for c in _groups:
		var transforms: Array=_groups[c]
		var multimesh := MultiMesh.new()
		multimesh.transform_format=MultiMesh.TRANSFORM_3D
		multimesh.mesh=BoxMesh.new()
		multimesh.instance_count=transforms.size()
		for i in transforms.size():
			# Размер стандартного BoxMesh — 1 м.
			multimesh.set_instance_transform(i,transforms[i])
		var material := StandardMaterial3D.new()
		material.albedo_color=c
		material.roughness=0.79
		material.metallic=0.24 if c!=DECK and c!=STONE else 0.0
		var mesh := MultiMeshInstance3D.new()
		if c==STONE:
			mesh.name="TowerPedestals"
		elif c==BASE_PLATE:
			mesh.name="TowerBasePlates"
		mesh.multimesh=multimesh
		mesh.material_override=material
		add_child(mesh)
	_groups.clear()
