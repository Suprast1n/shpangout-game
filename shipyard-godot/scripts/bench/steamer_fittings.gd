extends Node3D
## Округлый декор для обычных перемещаемых деталей. Коллизии оставлены в габарите детали.
var current: Array = []
var mats: Dictionary = {}
var counts: Dictionary = {}


func _material(color: Color, satin: bool) -> StandardMaterial3D:
	var key := str(color)+str(satin)
	if not mats.has(key):
		var m := StandardMaterial3D.new()
		m.albedo_color=color
		m.metallic=0.25 if satin else 0.02
		m.roughness=0.49 if satin else 0.84
		mats[key]=m
	return mats[key]


func _mesh(mesh: Mesh, position_: Vector3, basis_: Basis, color: Color, satin := false) -> void:
	var node := MeshInstance3D.new()
	node.mesh=mesh
	node.material_override=_material(color,satin)
	add_child(node)
	node.transform=Transform3D(basis_,position_)


func _tube(a: Vector3,b: Vector3,base: float,tip: float,color: Color,satin := false,segments := 12) -> void:
	var length := a.distance_to(b)
	if length<0.005:
		return
	var mesh := CylinderMesh.new()
	mesh.height=length
	mesh.bottom_radius=base
	mesh.top_radius=tip
	mesh.radial_segments=segments
	mesh.rings=1
	var orientation := Basis(Quaternion(Vector3.UP,(b-a)/length))
	_mesh(mesh,(a+b)*0.5,orientation,color,satin)


func _box(p: Vector3,dim: Vector3,color: Color) -> void:
	var m := BoxMesh.new()
	m.size=dim
	_mesh(m,p,Basis.IDENTITY,color,true)


func _sphere(p: Vector3,dim: Vector3,color: Color) -> void:
	var m := SphereMesh.new()
	m.radial_segments=16
	m.rings=6
	m.radius=0.5
	m.height=1.0
	_mesh(m,p,Basis.from_scale(dim),color)


func rebuild(blocks: Array) -> void:
	if blocks==current:
		return
	current=blocks.duplicate(true)
	for child in get_children():
		remove_child(child)
		child.queue_free()
	counts.clear()
	var mast_tops: Array[Vector3] = []
	for b in blocks:
		var appearance: String=b.decor_profile
		counts[appearance]=counts.get(appearance,0)+1
		var size := Vector3(b.size[0],b.size[2],b.size[1])*0.01
		var base := Vector3(b.at[0],b.at[2],-b.at[1])*0.01+Vector3(size.x,0,-size.z)*0.5
		var radius := minf(size.x,size.z)*0.5
		var top := base+Vector3.UP*size.y
		var color := Color(b.colors[0])
		var iron := Color("#343c41")
		var rope := Color("#4c463d")
		match appearance:
			"mast":
				var head := top-Vector3.RIGHT*size.y*0.063
				_tube(base,head,radius,radius*0.25,color)
				mast_tops.append(head)
				var band := base.lerp(head,0.42)
				_tube(band-Vector3.UP*0.12,band+Vector3.UP*0.12,radius*0.85,radius*0.82,iron,true)
				for side in [-1.0,1.0]:
					var foot := base+Vector3(-4.3,0.0,side*5.25)
					_tube(head-Vector3.UP*0.7,foot,0.026,0.023,rope,false,5)
					var aft := base+Vector3(-8.1,1.05,side*3.1)
					var fore := base+Vector3(6.7,2.1,side*3.35)
					var heel := base.lerp(head,0.12)
					_tube(heel,aft,0.108,0.064,color)
					_tube(heel,fore,0.102,0.059,color)
					_tube(aft,base.lerp(head,0.66),0.019,0.018,rope,false,5)
					_tube(fore,base.lerp(head,0.62),0.019,0.017,rope,false,5)
			"funnel","funnel_top":
				var rake := Vector3(-size.y*0.07,0,0)
				_tube(base,top+rake,radius,radius*0.96,color,true,24)
				if appearance=="funnel_top":
					_tube(top+rake,top+rake+Vector3.UP*0.09,radius*0.90,radius*0.90,Color("#141617"),true,24)
			"vent":
				_tube(base,base.lerp(top,0.75),radius*0.45,radius*0.40,color,true)
				var head := base.lerp(top,0.74)+Vector3.RIGHT*radius*0.31
				_tube(head-Vector3.RIGHT*radius*0.40,head+Vector3.RIGHT*radius*0.58,radius*0.48,radius*0.73,color,true,16)
				_tube(head+Vector3.RIGHT*radius*0.58,head+Vector3.RIGHT*radius*0.61,radius*0.62,radius*0.62,iron,true,16)
			"winch":
				_box(base+Vector3.UP*size.y*0.13,Vector3(size.x,size.y*0.26,size.z),iron)
				var axis:=base.lerp(top,0.64)
				_tube(axis-Vector3.BACK*size.z*0.45,axis+Vector3.BACK*size.z*0.45,size.y*0.28,size.y*0.28,color,true)
				for side in [-1.0,1.0]:
					var wheel: Vector3 = axis+Vector3.BACK*side*size.z*0.43
					_tube(wheel-Vector3.BACK*0.05,wheel+Vector3.BACK*0.05,size.y*0.36,size.y*0.36,iron,true)
			"boat":
				_sphere(base+Vector3.UP*size.y*0.39,Vector3(size.x,size.y*0.77,size.z),color)
				_sphere(base+Vector3.UP*size.y*0.71,Vector3(size.x*0.89,size.y*0.48,size.z*0.91),Color("#c6baa0"))
	mast_tops.sort_custom(func(a: Vector3,b: Vector3): return a.x<b.x)
	for i in range(1,mast_tops.size()):
		var from := mast_tops[i-1]-Vector3.UP*1.6
		var to := mast_tops[i]-Vector3.UP*1.6
		if absf(to.x-from.x)>50.:
			continue
		var mid := (from+to)*0.5-Vector3.UP*0.85
		_tube(from,mid,0.022,0.022,Color("#3b3935"),false,5)
		_tube(mid,to,0.022,0.022,Color("#3b3935"),false,5)
