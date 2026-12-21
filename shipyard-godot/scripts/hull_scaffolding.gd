extends Node3D
## Строительные леса опираются на пол стапеля и не входят в массу корпуса.
## Контур настила берётся с шпангоутов, а строительные ярусы горизонтальны.
const POLE := Color("#6a4d36")
const BRACE := Color("#826348")
const PLANK := Color("#9b7952")
const METAL := Color("#63534a")
var groups: Dictionary={}
var tier_count := 0
var finished_sections := 0


func build(model: Node3D, box: AABB, frames: Array, coast_x: float, grade: float, clearance: float) -> void:
	var length := maxf(box.size.x,4.0)
	var unit := clampf(length/44.0,0.68,1.08)
	var bays := clampi(roundi(length/8.4),3,29)
	var bay_length := length*0.85/float(bays)
	for side in [-1,1]:
		for i in bays:
			# Разрывы: проходы к верстаку и доступ под днище.
			if bays>6 and i in [floori(float(bays)/3.0),floori(float(bays)*2.0/3.0)]:
				continue
			var x0 := box.position.x+length*0.065+float(i)*bay_length
			var x1 := x0+bay_length-0.09
			var inner0 := _half_width(box,frames,x0,side)+0.40*unit
			var inner1 := _half_width(box,frames,x1,side)+0.40*unit
			var z0 := minf(clearance-0.39*unit,inner0+1.24*unit)
			var z1 := minf(clearance-0.39*unit,inner1+1.24*unit)
			if z0-inner0<0.44*unit or z1-inner1<0.44*unit:
				continue
			var a := model.to_global(Vector3(x0,box.position.y,0))
			var b := model.to_global(Vector3(x1,box.position.y,0))
			var roof_a := model.to_global(Vector3(x0,_top(box,frames,x0),0)).y
			var roof_b := model.to_global(Vector3(x1,_top(box,frames,x1),0)).y
			var low0 := grade*(a.x-coast_x)+0.05
			var low1 := grade*(b.x-coast_x)+0.05
			var min_y := maxf(low0,low1)
			var max_y := maxf(roof_a,roof_b)
			_bay(a.x,b.x,inner0*side,inner1*side,z0*side,z1*side,low0,low1,min_y,max_y,unit,i%6==0)
	_flush()


func _nearest(frames: Array,x: float) -> Dictionary:
	if frames.is_empty():
		return {}
	var at := 0
	var last := frames.size()-1
	while at<last:
		var mid := (at+last)>>1
		if frames[mid].station<x:
			at=mid+1
		else:
			last=mid
	if at>0 and absf(frames[at-1].station-x)<absf(frames[at].station-x):
		at-=1
	return frames[at]


func _half_width(b: AABB,frames: Array,x: float,side: int) -> float:
	var f := _nearest(frames,x)
	var width := 0.0
	for p in f.get("section",[]):
		width=maxf(width,-side*p.x)
	return maxf(0.4,width) if not f.is_empty() else (b.end.z if side>0 else -b.position.z)


func _top(b: AABB,frames: Array,x: float) -> float:
	var f := _nearest(frames,x)
	var y := 0.0
	for p in f.get("section",[]):
		y=maxf(y,p.y)
	return maxf(1.0,y) if not f.is_empty() else b.end.y


func _bay(ax: float,bx: float,iz0: float,iz1: float,oz0: float,oz1: float,ground0: float,ground1: float,
		floor_y: float,roof_y: float,u: float,ladder: bool) -> void:
	var levels := maxi(1,ceili((roof_y-floor_y)/(2.14*u)))
	var h := maxf(1.10,(roof_y-floor_y)/float(levels))
	var top := floor_y+levels*h
	var thick := 0.13*u
	for p in [Vector3(ax,ground0,iz0),Vector3(ax,ground0,oz0),Vector3(bx,ground1,iz1),Vector3(bx,ground1,oz1)]:
		_bar(p,Vector3(p.x,top+0.68*u,p.z),thick,POLE)
		_box(p+Vector3.UP*0.045,Vector3.ONE*0.27*u,METAL)
	for i in levels:
		var y := floor_y+float(i+1)*h
		var under := y-h+0.12*u
		_bar(Vector3(ax,y,iz0),Vector3(bx,y,iz1),thick*0.82,POLE)
		_bar(Vector3(ax,y,oz0),Vector3(bx,y,oz1),thick*0.88,POLE)
		_bar(Vector3(ax,y,iz0),Vector3(ax,y,oz0),thick,POLE)
		_bar(Vector3(bx,y,iz1),Vector3(bx,y,oz1),thick,POLE)
		_bar(Vector3(ax,under,oz0),Vector3(bx,y,oz1),thick*0.62,BRACE)
		_bar(Vector3(ax,y,oz0),Vector3(bx,under,oz1),thick*0.62,BRACE)
		for j in 4:
			var f := (float(j)+0.5)/4.0
			var z0 := lerpf(iz0,oz0,f)
			var z1 := lerpf(iz1,oz1,f)
			_bar(Vector3(ax,y+0.04*u,z0),Vector3(bx,y+0.04*u,z1),absf(oz0-iz0)*0.245,PLANK,0.09*u)
		_bar(Vector3(ax,y+0.78*u,oz0),Vector3(bx,y+0.78*u,oz1),0.065*u,BRACE)
		tier_count+=1
	if ladder:
		var ax2 := lerpf(ax,bx,0.18)
		var bx2 := ax2+0.54*u
		var f := signf(oz0)
		for x in [ax2,bx2]:
			_bar(Vector3(x,floor_y,oz0+f*0.35*u),Vector3(x,top+0.68*u,oz0-f*0.14*u),0.070*u,BRACE)
		var y := floor_y+0.27*u
		while y<top+0.27*u:
			var z := lerpf(oz0+f*0.35*u,oz0-f*0.14*u,(y-floor_y)/(top+0.68*u-floor_y))
			_bar(Vector3(ax2,y,z),Vector3(bx2,y,z),0.071*u,PLANK)
			y+=0.31*u
	finished_sections+=1


func _box(center: Vector3,dims: Vector3,c: Color) -> void:
	_add(c,Transform3D(Basis.from_scale(dims),center))


func _bar(a: Vector3,b: Vector3,t: float,c: Color,flat_height := 0.0) -> void:
	var axis := b-a
	if axis.length_squared()<0.00001:
		return
	var unit := axis.normalized()
	var across := unit.cross(Vector3.UP if absf(unit.y)<0.92 else Vector3.RIGHT).normalized()
	var back := across.cross(unit)
	_add(c,Transform3D(Basis(across*t,axis,back*(flat_height if flat_height>0 else t)),(a+b)*0.5))


func _add(c: Color, t: Transform3D) -> void:
	if not groups.has(c):
		groups[c]=[]
	groups[c].append(t)


func _flush() -> void:
	for c in groups:
		var transforms: Array=groups[c]
		var batch := MultiMesh.new()
		batch.transform_format=MultiMesh.TRANSFORM_3D
		batch.mesh=BoxMesh.new()
		batch.instance_count=transforms.size()
		for i in transforms.size():
			batch.set_instance_transform(i,transforms[i])
		var material := StandardMaterial3D.new()
		material.albedo_color=c
		material.roughness=0.87
		var node := MultiMeshInstance3D.new()
		node.multimesh=batch
		node.material_override=material
		add_child(node)
	groups.clear()
