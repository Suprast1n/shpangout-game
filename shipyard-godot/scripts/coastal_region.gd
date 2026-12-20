extends Node3D
## Одна схема для морской карты, видимого берега и ядра контакта. Метры Godot X/Z.
const ISLAND = [[-970.,-30.],[-930.,-142.],[-844.,-184.],[-740.,-155.],
	[-680.,-63.],[-715.,53.],[-826.,102.],[-925.,74.]]
const PORT = [[-2460.,200.],[-2140.,200.],[-2070.,306.],[-2090.,522.],
	[-2216.,612.],[-2410.,555.],[-2508.,432.],[-2530.,310.]]
const STRAIT_ISLAND = [[-3960.,-380.],[-3900.,-520.],[-3680.,-570.],[-3500.,-510.],
	[-3390.,-390.],[-3400.,-248.],[-3560.,-165.],[-3780.,-185.],[-3910.,-250.]]
const COAL_SHORE = [[-5260.,200.],[-4940.,200.],[-4810.,410.],[-4830.,720.],
	[-5110.,955.],[-5600.,960.],[-5840.,755.],[-5840.,480.],[-5560.,255.]]
const FIELD := 6400.0
const GRID := 200
var polygons: Array[PackedVector2Array] = []
var chart_land: Array[PackedVector2Array] = []
var landmarks: Array[Dictionary] = []
var near_window := Vector2(512.,512.)
var depth_patch: Dictionary = {}
var strait_bank: Dictionary = {}
var strait_ports: Array[Dictionary] = []
var strait_lines: Array[Dictionary] = []
var strait_shores: Array[PackedVector2Array] = []
var strait_marks: Array[Vector2] = []
var strait_enabled := false
var current_patch: Dictionary = {}
var channel_marks: Array[Vector2] = []
var _materials: Dictionary = {}


func build(coast: float, yard_edges: Array[Dictionary], yard_quay: Vector3) -> void:
	for shape in [ISLAND,PORT]:
		var points := PackedVector2Array()
		for xy in shape:
			points.append(Vector2(coast+xy[0],xy[1]))
		polygons.append(points)
	chart_land.append_array(polygons)
	# Края существующей набережной уже используются для её 3D-геометрии.
	for arm in yard_edges:
		var points := PackedVector2Array()
		for p in arm.edges:
			points.append(Vector2(p.x,p.z))
		points.append(Vector2(arm.end,points[-1].y))
		points.append(Vector2(arm.end,points[0].y))
		chart_land.append(points)
	var z0: float = yard_edges[0].edges[0].z
	var z1: float = yard_edges[1].edges[0].z
	chart_land.append(PackedVector2Array([Vector2(coast,z0),Vector2(coast,z1),
		Vector2(minf(yard_edges[0].end,yard_edges[1].end),z1),
		Vector2(minf(yard_edges[0].end,yard_edges[1].end),z0)]))
	landmarks=[
		{"name":"Верфь","point":Vector2(yard_quay.x,yard_quay.z),"kind":"yard"},
		{"name":"Маяк Седого мыса","point":Vector2(coast-817.,-70.),"kind":"light"},
		{"name":"Мысовой причал","point":Vector2(coast-2300.,200.),"kind":"port"},
	]
	_make_land(polygons[0],10.0,28.0)
	_make_land(polygons[1],3.7,0.0)
	_lighthouse(landmarks[1].point,24.0)
	_make_port(polygons[1],3.7)
	# Фиксированные отметки района одинаковы для порожнего и гружёного судна.
	depth_patch={
		"center":[coast-2040.,40.],
		"half":[95.,146.],
		"apron":[65.,55.],
		"channel":[-54.,29.,22.],
		"depths":[38.,4.91,9.0],
	}
	# У причала поток слабее, чем в струе на открытом подходе.
	current_patch={"center":[coast-2250.,110.],"reach":[540.,130.],"peak":[0.74,-0.18]}


func build_strait(coast: float) -> void:
	for shape in [STRAIT_ISLAND,COAL_SHORE]:
		var points:=PackedVector2Array()
		for xy in shape:
			points.append(Vector2(coast+xy[0],xy[1]))
		strait_shores.append(points)
	var coal:=Vector2(coast-5100.,200.)
	strait_ports=[
		{"name":"Мысовой причал","point":landmarks[2].point,"approach":Vector2(coast-2300.,150.)},
		{"name":"Угольная гавань","point":coal,"approach":coal+Vector2(0.,-50.)},
	]
	strait_bank={"center":[coast-3700.,0.],"half":[430.,132.],"apron":[72.,51.],
		"channel":[32.,30.,35.],"depths":[44.,4.65,8.5]}
	_make_land(strait_shores[0],8.,36.)
	_make_land(strait_shores[1],3.7,24.)
	_make_port(strait_shores[1],3.7,true)
	_lighthouse(Vector2(coast-3865.,-308.),29.)
	_lighthouse(Vector2(coast-5050.,218.),23.)
	landmarks.append({"name":strait_ports[1].name,"point":coal,"kind":"port"})
	strait_lines=[
		_route("За островом",Color("#e7ba75"),coast,
			[[-2770.,-30.],[-3100.,32.],[-4280.,32.],[-4720.,55.]]),
		_route("Открытый ход",Color("#a3d8e6"),coast,
			[[-2700.,-695.],[-3120.,-755.],[-4280.,-755.],[-4650.,-624.]]),
	]


func _route(label: String,tint: Color,coast: float,legs: Array) -> Dictionary:
	var points:=PackedVector2Array([strait_ports[0].approach])
	for p in legs:
		points.append(Vector2(coast+p[0],p[1]))
	points.append(strait_ports[1].approach)
	var length:=0.0
	for i in range(1,points.size()):
		length+=points[i-1].distance_to(points[i])
	return {"name":label,"points":points,"length":length,"color":tint}


func strait_json() -> String:
	var land:= []
	for ring in strait_shores:
		var one:=[]
		for p in ring:
			one.append([p.x,p.y])
		land.append(one)
	var ends:=[]
	for port in strait_ports:
		ends.append([port.point.x,port.point.y])
	return JSON.stringify({"shores":land,"berths":ends,"bank":strait_bank})


func enable_strait() -> void:
	strait_enabled=true
	chart_land.append_array(strait_shores)
	_add_depth_buoys(strait_bank,strait_marks)



func add_depth_buoys() -> void:
	_add_depth_buoys(depth_patch,channel_marks)


func _add_depth_buoys(spec: Dictionary,marks: Array[Vector2]) -> void:
	var center := Vector2(spec.center[0],spec.center[1])
	var zy: float=center.y+spec.channel[0]
	var width: float=spec.channel[1]
	var entry: float=1.0+minf(0.4,0.7*float(spec.apron[0])/float(spec.half[0]))
	for t: float in [-entry,0.0,entry]:
		for side: int in [-1,1]:
			var p := Vector2(center.x+t*spec.half[0],zy+side*width)
			marks.append(p)
			var color := "#e85148" if side<0 else "#35c486"
			_tower(p,-0.18,1.12,1.65,1.72,color)
			_tower(p,0.94,1.46,0.42,0.79,color)
			_tower(p,2.4,0.42,0.45,0.45,"#ddd9c3")
			_tower(p,2.82,0.27,0.31,0.32,color,true)


func physics_json() -> String:
	var shapes := []
	for points in polygons:
		var one := []
		for p in points:
			one.append([p.x,p.y])
		shapes.append(one)
	return JSON.stringify(shapes)


func _material(hex: String, glow := false) -> StandardMaterial3D:
	var key := hex+str(glow)
	if not _materials.has(key):
		var mat := StandardMaterial3D.new()
		mat.albedo_color=Color(hex)
		mat.roughness=0.93
		mat.emission_enabled=glow
		mat.emission=Color(hex)
		mat.emission_energy_multiplier=1.6
		_materials[key]=mat
	return _materials[key]


func _mesh(tool: SurfaceTool, hex: String, name_: String) -> void:
	tool.generate_normals()
	var node := MeshInstance3D.new()
	node.name=name_
	node.mesh=tool.commit()
	node.material_override=_material(hex)
	add_child(node)


func _point(p: Vector2, height: float) -> Vector3:
	return Vector3(p.x,height,p.y)


func _tri(tool: SurfaceTool,a: Vector3,b: Vector3,c: Vector3) -> void:
	tool.add_vertex(a)
	tool.add_vertex(b)
	tool.add_vertex(c)


func _make_land(ring: PackedVector2Array, h: float, peak: float) -> void:
	var center := Vector2.ZERO
	for p in ring:
		center+=p
	center/=ring.size()
	var rock := SurfaceTool.new()
	var top := SurfaceTool.new()
	rock.begin(Mesh.PRIMITIVE_TRIANGLES)
	top.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in ring.size():
		var p := ring[i]
		var q := ring[(i+1)%ring.size()]
		var a := _point(p,h)
		var b := _point(q,h)
		var c := _point(p,-2.5)
		var d := _point(q,-2.5)
		_tri(rock,a,c,b)
		_tri(rock,b,c,d)
		if peak>0.0:
			var u := _point(center.lerp(p,0.43),peak+sin(i*1.41)*3.1)
			var v := _point(center.lerp(q,0.43),peak+sin(((i+1)%ring.size())*1.41)*3.1)
			_tri(top,a,b,u)
			_tri(top,u,b,v)
			_tri(top,u,v,_point(center,peak+1.6))
		else:
			_tri(top,a,b,_point(center,h))
	_mesh(rock,"#615c52","ShoreRock")
	_mesh(top,"#627450" if peak>0.0 else "#807e68","Terrain")


func _box(center: Vector3,size_: Vector3,hex: String, glow := false) -> void:
	var m := BoxMesh.new()
	m.size=size_
	_place(m,center,hex,glow)


func _place(mesh: Mesh,point: Vector3,hex: String,glow := false) -> void:
	var n := MeshInstance3D.new()
	n.mesh=mesh
	n.material_override=_material(hex,glow)
	n.position=point
	add_child(n)


func _tower(p: Vector2, y: float, h: float, bottom: float, top: float, hex: String, glow := false) -> void:
	var c := CylinderMesh.new()
	c.height=h
	c.bottom_radius=bottom
	c.top_radius=top
	c.radial_segments=16
	_place(c,_point(p,y+h*0.5),hex,glow)


func _lighthouse(p: Vector2, ground: float) -> void:
	_tower(p,ground,9.,5.4,4.0,"#ddd7c3")
	_tower(p,ground+9.,5.8,4.0,3.8,"#a34e42")
	_tower(p,ground+14.8,13.2,3.8,3.0,"#ddd7c3")
	_tower(p,ground+28.,0.9,4.1,4.1,"#303a3e")
	_tower(p,ground+28.9,3.5,2.4,2.4,"#ffe7a3",true)
	_tower(p,ground+32.4,2.4,3.3,0.25,"#793d38")
	_box(_point(p+Vector2(-13.,-2.),ground+2.7),Vector3(10.,6.8,8.),"#d6c6ad")
	_box(_point(p+Vector2(-13.,-2.),ground+6.6),Vector3(11.,1.15,9.),"#5a4b41")


func _make_port(ring: PackedVector2Array,h: float,coal := false) -> void:
	var a := ring[0]
	var b := ring[1]
	var m := (a+b)*0.5
	_box(_point(m+Vector2(0.,6.),h+0.07),Vector3(b.x-a.x,0.14,12.),"#a3a29a")
	for i in 12:
		var edge := a.lerp(b,(float(i)+0.5)/12.0)
		_box(_point(edge-Vector2(0.,0.19),1.2),Vector3(2.1,h-0.8,0.43),"#292d31")
		_box(_point(edge+Vector2(0.,1.8),h+0.46),Vector3(1.0,0.92,1.0),"#49473e")
	for i in 4:
		var at := m+Vector2((i-1.5)*61.,36.)
		_box(_point(at,h+6.2),Vector3(44.,12.4,25.),"#945e48")
		_box(_point(at,h+13.2),Vector3(46.,2.2,27.),"#445157")
		for j in 3:
			_box(_point(at+Vector2((j-1)*11.,-12.65),h+4.4),Vector3(6.,8.8,0.33),"#414b53")
	for f in [-1,1]:
		var p := m+Vector2(f*149.,2.)
		_box(_point(p,h+4.1),Vector3(0.65,8.2,0.65),"#474344")
		_box(_point(p,h+8.35),Vector3(1.75,1.1,1.6),"#ffd694",true)

	if coal:
		for i in 3:
			var pad:=m+Vector2((i-1)*78.,76.)
			_box(_point(pad,h+0.24),Vector3(54.,0.48,29.),"#787367")
			for j in 3:
				_box(_point(pad+Vector2((j-1)*15.,0.),h+2.6),Vector3(13.,5.2,19.),"#302a27")
		for x in [-98.,96.]:
			var p:=m+Vector2(x,10.)
			_box(_point(p,h+8.8),Vector3(2.6,17.6,2.6),"#393739")
			_box(_point(p+Vector2(0.,-5.),h+17.4),Vector3(2.1,1.6,16.),"#554740")
			_box(_point(p+Vector2(0.,-12.),h+12.9),Vector3(0.13,8.,0.13),"#363432")


func ocean_mesh(window: Vector2) -> ArrayMesh:
	# Такая же плотная сетка под судном, крупнее ячейки только вдали.
	near_window=window
	var axis := PackedFloat32Array()
	var cell := window.x/float(GRID)
	var extra := [cell*2.,cell*6.,cell*14.,cell*30.,cell*62.,cell*126.,cell*254.]
	for i in range(extra.size()-1,-1,-1):
		axis.append(-window.x*0.5-extra[i])
	axis.insert(0,minf(-FIELD,axis[0]-cell))
	for i in GRID+1:
		axis.append(-window.x*0.5+i*cell)
	for extension in extra:
		axis.append(window.x*0.5+extension)
	axis.append(maxf(FIELD,axis[-1]+cell))
	var n := axis.size()
	var positions := PackedVector3Array()
	var normals := PackedVector3Array()
	positions.resize(n*n)
	normals.resize(n*n)
	for j in n:
		for i in n:
			positions[j*n+i]=Vector3(axis[i],0,axis[j])
			normals[j*n+i]=Vector3.UP
	var indices := PackedInt32Array()
	indices.resize((n-1)*(n-1)*6)
	var k := 0
	for j in n-1:
		for i in n-1:
			var a := j*n+i
			indices[k]=a
			indices[k+1]=a+1
			indices[k+2]=a+n+1
			indices[k+3]=a
			indices[k+4]=a+n+1
			indices[k+5]=a+n
			k+=6
	var data := []
	data.resize(Mesh.ARRAY_MAX)
	data[Mesh.ARRAY_VERTEX]=positions
	data[Mesh.ARRAY_NORMAL]=normals
	data[Mesh.ARRAY_INDEX]=indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,data)
	return mesh
