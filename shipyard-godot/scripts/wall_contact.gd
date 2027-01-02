extends RefCounted
## Контакт в локальной системе листа. Треугольники и веса выборки строим
## один раз при первой прогулке. Форму обновляем из того же RG, что у шейдера.
const Builder := preload("res://scripts/skin_mesh.gd")
const TOLERANCE := 0.001
var shape := ConcavePolygonShape3D.new()
var collider := CollisionShape3D.new()
var points := PackedVector3Array()
var corners := PackedInt32Array()
var cells := PackedInt32Array()
var weights := PackedVector4Array()
var rise := PackedFloat32Array()
var previous := PackedFloat32Array()
var last_gap := -1.
var stride := 0
var orientation := 1.
var plating := false
var leaf: MeshInstance3D

# Тот же вырез и граница у скулы. Капсуле достаточно наружного
# габарита двутавра и полотна без заклёпок, ручек и петель.
func geometry(w: Dictionary, frame: Array) -> Array:
	var b := Builder.new()
	b.spacing = 0.20
	b.max_edge_squared = 0.09
	if plating:
		var faces: PackedVector3Array = w.faces
		if faces.is_empty():
			b.flat_wall(w,w.holes)
		else:
			for i in range(0,faces.size(),3):
				b.split(faces[i],faces[i+1],faces[i+2])
	elif leaf:
		b.box(Vector3(frame[0],frame[2],-.014),Vector3(frame[1],frame[3],.014),b.STEEL)
	else:
		for box: AABB in w.profiles:
			b.box(box.position,box.end,b.STEEL)
		for door in w.doors:
			var f: Array = door.frame
			for x in [f[0]-.045,f[1]]:
				b.box(Vector3(x,f[2],-.032),Vector3(x+.045,f[3],.032),b.FRAME)
			b.box(Vector3(f[0]-.045,f[3],-.032),Vector3(f[1]+.045,f[3]+.045,.032),b.FRAME)
			b.box(Vector3(f[0]-.045,f[2]-.026,-.021),Vector3(f[1]+.045,f[2],.021),b.FRAME)
	return b.bake().surface_get_arrays(0)

func setup(parent: StaticBody3D, piece: MeshInstance3D, layout: Dictionary, frame: Array) -> void:
	var mat := piece.material_override as ShaderMaterial
	plating = mat.get_shader_parameter("plating")==true
	if not frame.is_empty():
		leaf = piece
	var arrays := geometry(layout,frame)
	points = arrays[Mesh.ARRAY_VERTEX]
	corners = arrays[Mesh.ARRAY_INDEX]
	var u := Vector2(layout.width[0],layout.width[1])
	var z := Vector2(layout.height[0],layout.height[1])
	var cols := int(layout.size[0])
	var rows := int(layout.size[1])
	stride = 2*cols
	orientation = 1. if layout.axis==0 else -1.
	for p in points:
		var x := clampf(inverse_lerp(u.x,u.y,p.x),0.,1.)*(cols-1)
		var y := clampf(inverse_lerp(z.x,z.y,p.y),0.,1.)*(rows-1)
		var i := mini(floori(x),cols-2)
		var j := mini(floori(y),rows-2)
		cells.append(j*stride+i*2)
		x -= i
		y -= j
		weights.append(Vector4((1.-x)*(1.-y),x*(1.-y),(1.-x)*y,x*y))
		if plating:
			rise.append(1. if layout.has("heads") else 1.-smoothstep(0.,0.15,p.y-z.x))
		elif leaf:
			rise.append(1.-clampf(inverse_lerp(frame[2],frame[3],p.y),0.,1.))
	collider.transform = piece.get_parent().transform
	shape.backface_collision = true
	collider.shape = shape
	parent.add_child(collider)

func update(data: PackedFloat32Array) -> void:
	var gap := 0.
	if leaf:
		collider.disabled = not leaf.visible
		if collider.disabled:
			return
		var params: Vector3 = leaf.material_override.get_shader_parameter("leaf")
		gap = params.z
	if previous.size()==data.size() and absf(gap-last_gap)<TOLERANCE:
		var changed := false
		for i in range(0,data.size(),1 if plating else 2):
			if absf(previous[i]-data[i])>=TOLERANCE:
				changed = true
				break
		if not changed:
			return
	last_gap = gap
	previous = data
	var warped := points.duplicate()
	for k in points.size():
		var i := cells[k]
		var w := weights[k]
		var d := w.dot(Vector4(data[i],data[i+2],data[i+stride],data[i+stride+2]))
		var p := points[k]
		p.z += orientation*d
		if plating and rise[k]>0.:
			p.y += rise[k]*w.dot(Vector4(data[i+1],data[i+3],data[i+stride+1],data[i+stride+3]))
		elif leaf:
			p.y += rise[k]*gap
		warped[k] = p
	var faces := PackedVector3Array()
	faces.resize(corners.size())
	for i in corners.size():
		faces[i] = warped[corners[i]]
	shape.set_faces(faces)
