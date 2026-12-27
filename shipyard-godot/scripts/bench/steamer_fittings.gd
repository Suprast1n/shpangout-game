extends Node3D
## Округлый декор для обычных перемещаемых деталей. Коллизии оставлены в габарите детали.
var current: Array = []
var mats: Dictionary = {}
var counts: Dictionary = {}
var grates:Dictionary={}
var engines:Dictionary={}
var couplings:Dictionary={}

func connect_shafts(links:Array):
	couplings.clear()
	for link in links:
		if link.channel!="torque": continue
		var engine:=int(link.a)
		var axle:=int(link.b)
		if engines.has(axle):
			engine=int(link.b)
			axle=int(link.a)
		if not engines.has(engine): continue
		if not couplings.has(axle): couplings[axle]=[]
		couplings[axle].append(engine)


func set_fire(id:int,lit:bool):
	for door in grates.get(id,[]):
		var mat:StandardMaterial3D=door.material_override
		mat.emission_enabled=lit
		mat.emission=Color("f97022")
		mat.emission_energy_multiplier=1.65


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
	grates.clear()
	engines.clear()
	couplings.clear()
	var mast_tops: Array[Vector3] = []
	for b in blocks:
		var appearance: String=b.get("decor_profile",b.kind)
		counts[appearance]=counts.get(appearance,0)+1
		var size := Vector3(b.size[0],b.size[2],b.size[1])*0.01
		var base := Vector3(b.at[0],b.at[2],-b.at[1])*0.01+Vector3(size.x,0,-size.z)*0.5
		var radius := minf(size.x,size.z)*0.5
		var top := base+Vector3.UP*size.y
		var color := Color(b.colors[0])
		var iron := Color("#343c41")
		var rope := Color("#4c463d")
		match appearance:
			"bunker":
				_bunker(base,size,color,b.get("coal_pct",0)*0.01,b.get("gauge_mm",6)*0.001)
			"stack","uptake":
				_flue(base,size,color,appearance=="stack")
			"steamengine":
				var machine:=preload("res://scripts/bench/steam_engine.gd").new()
				add_child(machine)
				machine.position=base
				machine.build(size)
				engines[int(b.id)]=machine
				machine.enabled=b.get("active",true)
			"boiler","condenser":
				_plant(appearance,base,size,int(b.id))
			"roof":
				_box(base+Vector3.UP*size.y*0.5,size,color)
				for side in [-1,1]:
					_box(base+Vector3(0,size.y*0.6,side*size.z*0.5),Vector3(size.x,0.13,0.06),Color("8a5631"))
			"pump":
				_box(base+Vector3.UP*size.y*0.09,Vector3(size.x,size.y*0.18,size.z),iron)
				var wheel:=base+Vector3.UP*size.y*0.45
				_tube(wheel-Vector3.BACK*size.z*0.4,wheel+Vector3.BACK*size.z*0.4,size.y*0.3,size.y*0.3,Color("487773"),true,20)
				_tube(wheel,base+Vector3.UP*size.y,size.z*0.17,size.z*0.17,Color("c4905d"),true)
			"mast":
				var head := top-Vector3.RIGHT*size.y*0.063
				_tube(base,head,radius,radius*0.25,color)
				mast_tops.append(head)
				var band := base.lerp(head,0.42)
				var scale_mast:=minf(size.y/17.,1.)
				_tube(band-Vector3.UP*0.12,band+Vector3.UP*0.12,radius*0.85,radius*0.82,iron,true)
				for side in [-1.0,1.0]:
					var foot := base+Vector3(-2.2*scale_mast,0.0,side*3.1*scale_mast)
					_tube(head-Vector3.UP*0.7,foot,0.026,0.023,rope,false,5)
					var aft := base+Vector3(-6.0*scale_mast,1.05,side*2.*scale_mast)
					var fore := base+Vector3(5.5*scale_mast,1.5,side*1.9*scale_mast)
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

# Местные оси машинного отделения. Основание совпадает с отметкой установки.
func _plant(kind: String, p: Vector3, s: Vector3, id:int) -> void:
	var brass := Color("bd884f")
	var cast := Color("324548")
	var steel := Color("839399")
	var dark := Color("192730")
	var h := s.y
	var length := s.x
	var w := s.z
	_box(p+Vector3.UP*h*0.045,Vector3(length,h*0.09,w),dark)
	var radius:=minf(h*0.405,w*0.47)
	var axis:=p+Vector3.UP*(radius+h*0.10)
	var end:=Vector3.RIGHT*length*0.46
	_tube(axis-end,axis+end,radius,radius,cast if kind=="boiler" else steel,true,32)
	for f in [-1.,-0.65,0.65,1.]:
		var ring:Vector3=axis+end*f
		_tube(ring-0.03*end,ring+0.03*end,radius*1.025,radius*1.025,brass,true,32)
	if kind=="boiler":
		# Передний щит с ревизионной крышкой и болтами.
		_tube(axis-end*1.028,axis-end*1.036,radius*0.945,radius*0.945,cast,true,40)
		var cover:=axis-end*1.038+Vector3.UP*radius*0.35
		_tube(cover,cover-end*0.017,radius*0.31,radius*0.31,dark,true,28)
		_tube(cover-end*0.017,cover-end*0.022,radius*0.265,radius*0.265,steel,true,28)
		_box(cover-end*0.029,Vector3(length*0.009,radius*0.08,radius*0.49),brass)
		# Продольная паровая магистраль и арматура на барабане.
		var header:=axis+Vector3.UP*radius*1.11
		_tube(header-end*0.87,header+end*0.87,radius*0.048,radius*0.048,brass,true)
		for f in [-0.86,0.86]:
			var valve:Vector3=header+end*f
			_tube(valve-Vector3.UP*radius*0.18,valve,radius*0.06,radius*0.06,brass,true)
		grates[id]=[]
		for i in [-1,0,1]:
			var door:=axis-end+Vector3(0,-radius*0.36,i*radius*0.52)
			_tube(door,door-end*0.047,radius*0.23,radius*0.23,brass,true,24)
			if end.length()*0.012>=0.005:
				_tube(door-end*0.048,door-end*0.06,radius*0.18,radius*0.18,dark)
				var grate:=get_child(-1) as MeshInstance3D
				grate.material_override=grate.material_override.duplicate()
				grates[id].append(grate)
			for j in range(-1,2):
				var handle:Vector3=door-end*0.063+Vector3.UP*j*radius*0.065
				_tube(handle-Vector3.BACK*radius*0.13,handle+Vector3.BACK*radius*0.13,0.012,0.012,steel)
		for j in 18:
			var stud:=axis-end*1.04+Vector3(0,sin(j*TAU/18),cos(j*TAU/18))*radius*0.89
			_sphere(stud,Vector3.ONE*0.055,dark)
		_tube(axis,p+Vector3.UP*h,radius*0.79,radius*0.51,dark,true,32)
	else:
		for i in range(-2,3):
			var side:=Vector3.BACK*radius*i*0.32
			for j in range(-2,3):
				var t:=axis+side+Vector3.UP*radius*j*0.32
				_tube(t-end*1.05,t+end*1.05,radius*0.096,radius*0.096,brass,true,8)

# Открытая кромка трубы и тёмная внутренняя стенка, без сплошной заглушки.
func _jacket(base:Vector3,h:float,r:float,color:Color,inward:=false):
	var shell:=CylinderMesh.new()
	shell.radial_segments=40
	shell.rings=1
	shell.top_radius=r
	shell.bottom_radius=r
	shell.height=h
	shell.cap_top=false
	shell.cap_bottom=false
	shell.flip_faces=inward
	_mesh(shell,base+Vector3.UP*h*0.5,Basis.IDENTITY,color,true)

func _flue(base:Vector3,size:Vector3,color:Color,exposed:bool):
	var r:=size.x*0.5
	var h:=size.y
	var dark:=Color("1c252b")
	var seam:=Color("303a40")
	var band:=minf(r*0.09,h*0.06)
	var split:=h*0.78 if exposed else h
	_jacket(base,split,r,color)
	_jacket(base,h,r*0.994,Color("141a1e"),true)
	if exposed: _jacket(base+Vector3.UP*split,h-split,r,dark)
	var n:=clampi(ceili(split/1.25),1,24)
	for i in range(n):
		_jacket(base+Vector3.UP*(split*i/n),band,r*1.025,seam)
	var lip:=base+Vector3.UP*h
	_jacket(lip-Vector3.UP*band,band,r*1.04,dark)
	var rim:=TorusMesh.new()
	rim.inner_radius=r*0.96
	rim.outer_radius=r*1.045
	_mesh(rim,lip,Basis.IDENTITY,dark,true)
	if exposed:
		# Отдельный выпуск предохранительного клапана. Размеры согласованы с exhaust.rs.
		var pipe:=base+Vector3.RIGHT*size.x*0.61
		var outlet:=pipe+Vector3.UP*(h+size.x*0.22)
		_tube(pipe,outlet,r*0.086,r*0.086,dark,true)
		_tube(outlet-Vector3.UP*band,outlet,r*0.108,r*0.108,seam,true)
		for height in [0.09,0.5,0.91]:
			var brace:Vector3=pipe+Vector3.UP*h*height
			_tube(brace-Vector3.RIGHT*r*0.25,brace,r*0.046,r*0.046,seam,true)
		_jacket(base+Vector3.UP*(split-band),band,r*1.03,Color("a03e2d"))
	else:
		_tube(base,base+Vector3.UP*band,r,r,Color("222c32"),true,32)

func _bunker(p:Vector3,s:Vector3,color:Color,fill:float,t:float):
	var mid:=p+Vector3.UP*s.y*0.5
	var edge:=minf(0.055,minf(s.x,s.z)*0.08)
	var iron:=Color("62767d")
	_box(p+Vector3.UP*t*0.5,Vector3(s.x,t,s.z),color)
	for side in [-1,1]:
		var long:Vector3=mid+Vector3.BACK*side*(s.z-t)*0.5
		var end:Vector3=mid+Vector3.RIGHT*side*(s.x-t)*0.5
		_box(long,Vector3(s.x,s.y,t),color)
		_box(end,Vector3(t,s.y,s.z-2.*t),color)
		for height in [-1,1]:
			var offset:Vector3=Vector3.UP*height*(s.y-edge)*0.5
			_box(long+offset,Vector3(s.x,edge,edge),iron)
			_box(end+offset,Vector3(edge,edge,s.z),iron)
		for i in 5:
			_box(long+Vector3.RIGHT*(s.x-edge)*(i-2)*0.25,Vector3(edge,s.y,edge),iron)
	var door:=mid+Vector3(-s.x*0.5,-s.y*0.21,0.)
	_box(door,Vector3(edge,s.y*0.42,s.z*0.56),Color("202e34"))
	_box(door-Vector3.RIGHT*edge*0.5,Vector3(edge*0.5,s.y*0.34,s.z*0.46),iron)
	_box(door-Vector3.RIGHT*edge,Vector3(edge,edge,s.z*0.28),Color("c39960"))
	if fill<=0.:return
	# Рельеф ограничен отметками дна и борта. Форма кусков повторяема.
	var surface:=SurfaceTool.new()
	surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	surface.set_smooth_group(-1)
	var nx:=clampi(ceili(s.x*9.),3,64)
	var nz:=clampi(ceili(s.z*9.),3,48)
	var level:=t+fill*(s.y-t)
	var amp:=minf(0.054,minf(level-t,s.y-level))
	var vertices:=PackedVector3Array()
	for i in nx+1:
		for j in nz+1:
			var rough:=sin(i*21.51+j*3.97)*cos(j*18.6-i*5.7)
			vertices.append(Vector3((s.x-2.*t)*(float(i)/nx-0.5),level+amp*rough,(s.z-2.*t)*(float(j)/nz-0.5)))
	for i in nx:
		for j in nz:
			var a:=i*(nz+1)+j
			var b:=a+nz+1
			for k in [a,b,a+1,b,b+1,a+1]: surface.add_vertex(vertices[k])
	surface.generate_normals()
	_mesh(surface.commit(),p,Basis.IDENTITY,Color("202328"),true)
