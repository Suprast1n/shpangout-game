extends MultiMeshInstance3D
## Клёпка подогнанной переборки. Граница берётся с треугольников судна,
## состояние стержней и местное раскрытие — из того же шва, что и расход.
var seats:=PackedVector2Array()
var anchors:=PackedVector2Array()
var bottom:=PackedFloat32Array()

static func limits(faces: PackedVector3Array, x: float) -> Vector2:
	var lo:=INF
	var hi:=-INF
	for i in range(0,faces.size(),3):
		for k in 3:
			var a:=faces[i+k]
			var b:=faces[i+(k+1)%3]
			if a.x==b.x or x<minf(a.x,b.x) or x>maxf(a.x,b.x):
				continue
			var z:=lerpf(a.y,b.y,inverse_lerp(a.x,b.x,x))
			lo=minf(lo,z)
			hi=maxf(hi,z)
	return Vector2(lo,hi)

func setup(w: Dictionary, pins: PackedFloat64Array) -> void:
	var cols:=int(w.size[0])
	var rows:=int(w.size[1])
	for x in cols:
		bottom.append(limits(w.faces,lerpf(w.width[0],w.width[1],float(x)/(cols-1))).x)
	for i in int(pins[1]):
		var u: float=(i+.5)/pins[1]
		var x:=lerpf(w.width[0],w.width[1],u)
		var bounds:=limits(w.faces,x)
		for j in int(pins[0]):
			var z:=bounds.x+.034+.036*j
			seats.append(Vector2(x,z))
			anchors.append(Vector2(u*(cols-1),inverse_lerp(w.height[0],w.height[1],z)*(rows-1)) if z<bounds.y-.011 else Vector2.INF)
	var head:=SphereMesh.new()
	head.radius=.0105
	head.height=.021
	head.radial_segments=12
	head.rings=5
	var steel:=StandardMaterial3D.new()
	steel.albedo_color=Color("929794")
	steel.metallic=.55
	steel.roughness=.38
	head.material=steel
	multimesh=MultiMesh.new()
	multimesh.transform_format=MultiMesh.TRANSFORM_3D
	multimesh.mesh=head
	multimesh.instance_count=seats.size()

# Перемещаем только раскрытые полосы кромки, в том числе у наклонной скулы.
func update(w: Dictionary, pins: PackedFloat64Array, data: PackedFloat32Array) -> void:
	if pins.is_empty():
		visible=false
		return
	visible=true
	var cols:=int(w.size[0])
	var rows:=int(w.size[1])
	for x in cols:
		var col:=mini(int(pins[1])-1,floori(x*pins[1]/(cols-1)))
		var lift: float=pins[5]*pins[8+col]
		for y in rows:
			var z:=lerpf(w.height[0],w.height[1],float(y)/(rows-1))
			data[2*(y*cols+x)+1]=lift*(1.-smoothstep(0.,.15,z-bottom[x])) if is_finite(bottom[x]) else 0.
	var count:=0
	var normal:=1. if w.axis==0 else -1.
	for k in seats.size():
		if pins[8+floori(k/pins[0])]>0. or not anchors[k].is_finite():
			continue
		var cell:=Vector2i(anchors[k])
		var uv:=anchors[k]-Vector2(cell)
		var i:=2*(cell.y*cols+cell.x)
		var depth:=lerpf(lerpf(data[i],data[i+2],uv.x),lerpf(data[i+2*cols],data[i+2*cols+2],uv.x),uv.y)
		multimesh.set_instance_transform(count,Transform3D(Basis.IDENTITY,Vector3(seats[k].x,seats[k].y,normal*depth)))
		count+=1
	multimesh.visible_instance_count=count
