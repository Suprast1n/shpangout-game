extends Node3D
## Зрители существуют только в сцене спуска. Геометрия собрана пакетами,
## а движение рук привязано к прогрессу показа и не участвует в физике.
const COATS := ["#3c434b","#625145","#565a46","#314951","#75515b","#8a7863","#584c61","#494843"]
const SKIN := ["#d0a282","#b37e60","#dea987","#946447","#c39173"]
const TROUSERS := Color("#34343c")
const SHOES := Color("#292628")
const RAIL := Color("#805849")
var pens: Array[Rect2] = []
var feet: PackedVector3Array = []
var _boxes: Array = []
var _round: Array = []
var _waves: Array[Dictionary] = []
var _arms: MultiMesh
var launch_progress := 0.0
var _coast := 0.0
var _slope := 0.0

func populate(coast: float, slope: float, inland: float, length: float,
		banks: PackedVector3Array, keep_clear: Array[Rect2], ground: Callable) -> void:
	_coast=coast
	_slope=slope
	var large := length>=92.0
	var rng := RandomNumberGenerator.new()
	rng.seed = 19110531
	for bank in banks:
		var count := 3 if large else 2
		for i in count:
			var start := coast+4.0+float(i)*(9.8 if large else 7.6)
			var pen := _find_pen(bank,start,inland,keep_clear,ground,large)
			if not pen.has_area():
				continue
			pens.append(pen)
			_fill(pen,bank.z,rng,ground,large)
	var fabric := StandardMaterial3D.new()
	fabric.vertex_color_use_as_albedo = true
	fabric.vertex_color_is_srgb = true
	fabric.roughness=0.89
	_batch("CoatsAndRails",BoxMesh.new(),_boxes,fabric)
	var faceted := CylinderMesh.new()
	faceted.height=1.0
	faceted.radial_segments=9
	faceted.rings=0
	_batch("FacesHatsAndSkirts",faceted,_round,fabric)
	var limbs: Array = []
	for waving in _waves:
		limbs.append([Transform3D.IDENTITY,waving.coat])
		limbs.append([Transform3D.IDENTITY,waving.skin])
	_arms=_batch("WaveSleevesAndHands",BoxMesh.new(),limbs,fabric)
	pose(0.0)
	_boxes.clear()
	_round.clear()

func _find_pen(bank: Vector3, start: float, inland: float, keep_clear: Array[Rect2],
		ground: Callable, large: bool) -> Rect2:
	var size := Vector2(3.35,5.9 if large else 4.7)
	for advance in 32:
		var x := start+float(advance)*1.95
		if x+size.x>inland-2.0:
			break
		for padding in [11.4,13.8,16.9,19.5,23.1,26.8,31.0,36.0]:
			if padding+size.y>=bank.y-1.6:
				continue
			var edge: float = bank.x+bank.z*padding
			var pen := Rect2(Vector2(x,edge if bank.z>0 else edge-size.y),size)
			var reserve := pen.grow(0.65)
			if keep_clear.any(func(area: Rect2): return area.intersects(reserve)):
				continue
			if pens.any(func(area: Rect2): return area.grow(1.05).intersects(pen)):
				continue
			if not is_finite(ground.call(pen.get_center())):
				continue
			return pen
	return Rect2()

func _fill(pen: Rect2, bank_side: float, rng: RandomNumberGenerator, ground: Callable, large: bool) -> void:
	var rails := Color(RAIL)
	var x := pen.position.x+0.12
	var z0 := pen.position.y+0.12
	var z1 := pen.end.y-0.12
	_barrier(Vector2(x,z0),Vector2(x,z1),rails)
	# Возврат ограды со стороны судна, тыльная сторона открыта.
	var near_side := z0 if bank_side>0.0 else z1
	_barrier(Vector2(x,near_side),Vector2(x+2.85,near_side),rails)
	var columns := 7 if large else 5
	for row in 2:
		for col in columns-row:
			# Разный рост, неровная линия и свободные места, а не марш строем.
			if row==1 and col==(pens.size()+1)%(columns-1):
				continue
			var along := lerpf(0.82,pen.size.y-0.65,(float(col)+0.45*row)/(columns-1))
			var at := Vector2(x+0.76+row*1.14+rng.randf_range(-0.15,0.19),
				pen.position.y+along+rng.randf_range(-0.11,0.11))
			var level: float=ground.call(at)
			if not is_finite(level):
				continue
			var look := Vector2(-1.0,-bank_side*rng.randf_range(0.46,0.94)).normalized()
			if col%3==0:
				look=look.rotated(rng.randf_range(-0.25,0.25))
			var base := Vector3(at.x,level+0.015,at.y)
			feet.append(base)
			var frame := Transform3D(Basis(Vector3.UP,atan2(-look.x,-look.y)),base)
			_person(frame,rng,feet.size(),row==0 and col%3==1)

func _barrier(a: Vector2, b: Vector2, paint: Color) -> void:
	var delta := b-a
	var segments := ceili(delta.length()/1.75)
	var middle := (a+b)*0.5
	var mid_y := _grade(middle.x)
	var axis := Vector3(delta.x,_slope*delta.x,delta.y).normalized()
	var cross := axis.cross(Vector3.UP).normalized()
	var up := cross.cross(axis).normalized()
	var beam := Basis(axis,up,cross)
	for level in [0.53,0.96]:
		var origin := Vector3(middle.x,mid_y+level,middle.y)
		_boxes.append([Transform3D(beam.scaled_local(Vector3(delta.length()+0.055,0.090,0.075)),origin),paint])
	for i in segments+1:
		var p := a.lerp(b,float(i)/segments)
		_boxes.append([Transform3D(Basis.from_scale(Vector3(0.105,1.10,0.105)),
			Vector3(p.x,_grade(p.x)+0.52,p.y)),paint.darkened(0.14)])

func _grade(x: float) -> float:
	return (x-_coast)*_slope+0.30

func _person(frame: Transform3D, rng: RandomNumberGenerator, index: int, waves: bool) -> void:
	var size := rng.randf_range(0.89,1.09)
	var coat := Color(COATS[index%COATS.size()]).lerp(Color("#9c8060"),rng.randf_range(0.0,0.20))
	var skin := Color(SKIN[(index*3)%SKIN.size()])
	var hat := coat.darkened(0.33)
	var long_coat := index%4 in [1,3]
	var collar := Color("#c3b39d") if index%3==0 else coat.lightened(0.20)
	for side in [-1,1]:
		_piece(_boxes,frame,Vector3(side*0.101,0.09,-0.045),Vector3(0.157,0.125,0.267),size,SHOES)
		_piece(_boxes,frame,Vector3(side*0.098,0.39,0.0),Vector3(0.157,0.62,0.196),size,TROUSERS)
		if side==1 and waves:
			var shoulder := frame*(Vector3(0.239,1.365,0.0)*size)
			_waves.append({"shoulder":shoulder,"basis":frame.basis,"size":size,"phase":rng.randf()*TAU,"coat":coat,"skin":skin})
		else:
			var arm_roll: float = side*0.13
			_piece(_round,frame,Vector3(side*0.263,1.127,-0.042),Vector3(0.138,0.44,0.157),size,coat,arm_roll)
			_piece(_round,frame,Vector3(side*0.285,0.892,-0.048),Vector3(0.111,0.128,0.117),size,skin)
	_piece(_round,frame,Vector3(0,0.79 if long_coat else 0.91,0),Vector3(0.444,0.61 if long_coat else 0.34,0.307),size,coat)
	_piece(_round,frame,Vector3(0,1.135,0),Vector3(0.475,0.505,0.296),size,coat.lightened(0.04))
	_piece(_boxes,frame,Vector3(0,1.303,-0.142),Vector3(0.089,0.124,0.026),size,collar)
	_piece(_round,frame,Vector3(0,1.442,0),Vector3(0.142,0.106,0.142),size,skin)
	_piece(_round,frame,Vector3(0,1.562,0),Vector3(0.225,0.247,0.232),size,skin)
	_piece(_boxes,frame,Vector3(0,1.558,-0.119),Vector3(0.059,0.055,0.045),size,skin)
	if index%5==1 or index%5==4:
		_piece(_round,frame,Vector3(0,1.659,0.0),Vector3(0.321,0.034,0.354),size,hat)
		_piece(_round,frame,Vector3(0,1.726,0),Vector3(0.259,0.137,0.270),size,hat.lightened(0.09))
		if index%5==4:
			_piece(_round,frame,Vector3(0,1.693,0),Vector3(0.266,0.030,0.277),size,coat.lightened(0.27))
	else:
		_piece(_round,frame,Vector3(0,1.689,0),Vector3(0.275,0.093,0.296),size,hat)
		_piece(_round,frame,Vector3(0,1.658,-0.094),Vector3(0.241,0.025,0.214),size,hat.darkened(0.16))

func _piece(entries: Array, frame: Transform3D, at: Vector3, dims: Vector3, size: float, color: Color, roll := 0.0) -> void:
	entries.append([frame*Transform3D(Basis(Vector3.BACK,roll).scaled_local(dims*size),at*size),color])

func _batch(label: String, mesh: PrimitiveMesh, entries: Array, material: Material) -> MultiMesh:
	var multimesh := MultiMesh.new()
	multimesh.transform_format=MultiMesh.TRANSFORM_3D
	multimesh.use_colors=true
	mesh.material=material
	multimesh.mesh=mesh
	multimesh.instance_count=entries.size()
	for i in entries.size():
		multimesh.set_instance_transform(i,entries[i][0])
		multimesh.set_instance_color(i,entries[i][1])
	var instance := MultiMeshInstance3D.new()
	instance.name=label
	instance.multimesh=multimesh
	add_child(instance)
	return multimesh

func pose(progress: float) -> void:
	launch_progress=progress
	if not _arms:
		return
	for i in _waves.size():
		var pair := wave_transforms(i,progress)
		_arms.set_instance_transform(2*i,pair[0])
		_arms.set_instance_transform(2*i+1,pair[1])

func wave_transforms(index: int, progress: float) -> Array[Transform3D]:
	var enthusiasm := smoothstep(0.06,0.38,progress)*(1.0-smoothstep(0.84,1.0,progress))
	var w := _waves[index]
	var size: float=w.size
	var amount := enthusiasm*(2.30+sin(TAU*progress*8.0+float(w.phase))*0.36)
	var orientation: Basis=w.basis*Basis(Vector3.RIGHT,amount)*Basis(Vector3.BACK,0.19+enthusiasm*0.35)
	var sleeve_at: Vector3=w.shoulder+orientation*Vector3(0,-0.212*size,0)
	var palm_at: Vector3=w.shoulder+orientation*Vector3(0,-0.465*size,0)
	return [
		Transform3D(orientation.scaled_local(Vector3(0.139,0.452,0.154)*size),sleeve_at),
		Transform3D(orientation.scaled_local(Vector3(0.108,0.121,0.116)*size),palm_at)
	]
