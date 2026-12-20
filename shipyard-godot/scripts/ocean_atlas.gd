extends Node3D
## Вымышленный океан. Координаты авторских контуров в километрах от верфи.
const EAST = [[18.,-30.],[29.,-27.],[31.,-19.],[28.,-14.],[34.,-8.],[32.,1.],
	[35.,9.],[30.,20.],[22.,27.],[10.,26.],[5.,23.],[7.,18.],[2.5,17.],
	[1.2,15.2],[1.2,12.4],[2.4,10.2],[6.8,9.3],[6.0,6.8],[3.3,6.1],
	[1.5,4.2],[0.65,0.8],[0.40,-1.2],[1.8,-3.6],[5.3,-4.7],[5.8,-7.0],
	[3.0,-7.4],[1.4,-9.6],[1.4,-13.6],[4.7,-16.2],[9.1,-16.2],[8.6,-21.0],
	[12.4,-25.5]]
const WEST = [[-95.,-31.],[-86.,-33.],[-78.,-29.],[-76.,-25.],[-71.,-24.],
	[-69.,-20.],[-70.5,-17.3],[-68.5,-14.5],[-68.5,-10.0],[-71.,-7.9],
	[-76.,-7.0],[-76.4,-3.0],[-70.2,-2.1],[-68.1,0.2],[-69.,5.],
	[-73.,7.7],[-74.2,11.0],[-72.0,14.4],[-72.0,18.3],[-75.,22.1],
	[-82.,23.3],[-85.,28.],[-94.,29.],[-100.,24.],[-98.,15.],[-103.,7.],
	[-100.,0.],[-104.,-10.],[-98.,-14.],[-101.,-22.]]
var polygons: Array[PackedVector2Array] = []
var ports: Array[Dictionary] = []
var routes: Array[Dictionary] = []
var names: Array[Dictionary] = []
var bounds := Rect2()
var materials: Dictionary = {}


func build(coast: float) -> void:
	for shape in [EAST,WEST]:
		var points := PackedVector2Array()
		for xy in shape:
			points.append(Vector2(coast+1000.*xy[0],1000.*xy[1]))
		polygons.append(points)
		_terrain(points,"#717854" if polygons.size()==1 else "#687657")
	bounds=Rect2(polygons[0][0],Vector2.ZERO)
	for points in polygons:
		for p in points:
			bounds=bounds.expand(p)
	names=[
		{"label":"ОСТЭРН","point":Vector2(coast+17000.,-1500.)},
		{"label":"ВЕСТМАРК","point":Vector2(coast-89000.,500.)},
	]
	_port("Нортхейвен","Пассажирский терминал","passenger",polygons[0],26)
	_port("Беллпорт","Пассажирский терминал","passenger",polygons[1],7)
	_port("Рудная гавань","Грузовой причал","cargo",polygons[0],13)
	_port("Грейдок","Грузовой причал","cargo",polygons[1],17)
	_route("Северная линия","passenger",0,1,PackedVector2Array([
		Vector2(coast-17500.,-14500.),Vector2(coast-47500.,-15300.)]))
	_route("Южный грузовой ход","cargo",2,3,PackedVector2Array([
		Vector2(coast-16500.,18000.),Vector2(coast-48000.,18400.)]))


func _route(label: String, kind: String, from: int, to: int, middle: PackedVector2Array) -> void:
	var pts := PackedVector2Array([ports[from].point])
	pts.append_array(middle)
	pts.append(ports[to].point)
	var length := 0.
	for i in range(1,pts.size()):
		length+=pts[i].distance_to(pts[i-1])
	routes.append({"name":label,"kind":kind,"points":pts,"length":length})


func physics_json() -> String:
	var shapes := []
	for points in polygons:
		var one := []
		for p in points:
			one.append([p.x,p.y])
		shapes.append(one)
	return JSON.stringify(shapes)


func _material(hex: String,glow := false) -> StandardMaterial3D:
	var key := hex+str(glow)
	if not materials.has(key):
		var m := StandardMaterial3D.new()
		m.albedo_color=Color(hex)
		m.roughness=0.94
		m.emission_enabled=glow
		m.emission=Color(hex)
		materials[key]=m
	return materials[key]


func _surface(tool: SurfaceTool,hex: String,name_: String) -> void:
	tool.generate_normals()
	var node := MeshInstance3D.new()
	node.name=name_
	node.mesh=tool.commit()
	node.material_override=_material(hex)
	add_child(node)


func _at(p: Vector2, height: float) -> Vector3:
	return Vector3(p.x,height,p.y)


func _tri(tool: SurfaceTool,a: Vector3,b: Vector3,c: Vector3) -> void:
	for p in [a,b,c]:
		tool.add_vertex(p)


func _winding(ring: PackedVector2Array) -> float:
	var twice := 0.0
	for i in ring.size():
		twice+=ring[i].cross(ring[(i+1)%ring.size()])
	return signf(twice)


func _terrain(ring: PackedVector2Array,hex: String) -> void:
	var tris := Geometry2D.triangulate_polygon(ring)
	var surface := SurfaceTool.new()
	var wall := SurfaceTool.new()
	surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	wall.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in range(0,tris.size(),3):
		var a := ring[tris[i]]
		var b := ring[tris[i+1]]
		var c := ring[tris[i+2]]
		if (b-a).cross(c-a)<0.0:
			var swap := b
			b=c
			c=swap
		# Плоская кромка совместима с портами, рельеф поднимается только внутри.
		var center := (a+b+c)/3.0
		var inset := minf(160.0,absf((b-a).cross(c-a))/maxf(1.,a.distance_to(b)+b.distance_to(c)+c.distance_to(a))*0.065)
		var peak := _at(center,5.8+inset)
		_tri(surface,_at(a,5.8),_at(b,5.8),peak)
		_tri(surface,_at(b,5.8),_at(c,5.8),peak)
		_tri(surface,_at(c,5.8),_at(a,5.8),peak)
	for i in ring.size():
		var a := ring[i]
		var b := ring[(i+1)%ring.size()]
		if _winding(ring)<0.0:
			var swap := a
			a=b
			b=swap
		_tri(wall,_at(a,5.8),_at(a,-3.),_at(b,5.8))
		_tri(wall,_at(b,5.8),_at(a,-3.),_at(b,-3.))
	_surface(surface,hex,"Mainland")
	_surface(wall,"#625945","CoastalCliff")


func _box(p: Vector2,y: float,dimensions: Vector3,angle: float,hex: String,glow := false) -> void:
	var mesh := BoxMesh.new()
	mesh.size=dimensions
	var n := MeshInstance3D.new()
	n.mesh=mesh
	n.material_override=_material(hex,glow)
	n.position=_at(p,y)
	n.rotation.y=angle
	add_child(n)


func _port(label: String, description: String,kind: String, coast: PackedVector2Array,edge: int) -> void:
	var a := coast[edge]
	var b := coast[edge+1]
	var tangent := (b-a).normalized()
	var inward := tangent.orthogonal()*_winding(coast)
	var center := a.lerp(b,0.5)
	var turn := -tangent.angle()
	ports.append({"name":label,"description":description,"kind":kind,"point":center,"channel":center-inward*90.0})
	_box(center+inward*12.0,5.88,Vector3(344.,0.16,24.),turn,"#a3a099")
	for i in 12:
		var edge_point := center+tangent*(float(i)-5.5)*27.
		_box(edge_point+inward*1.6,6.35,Vector3(1.1,1.1,1.),turn,"#3d4444")
	for i in 3:
		var at := center+inward*32.0+tangent*(i-1)*76.0
		_box(at,11.8,Vector3(58.,12.,16.),turn,"#d1bc9c" if kind=="passenger" else "#8a5945")
		_box(at,18.3,Vector3(61.,1.7,19.),turn,"#4c5153")
		for j in 4:
			_box(at-inward*8.15+tangent*(j-1.5)*12.,12.4,Vector3(5.,6.,0.3),turn,"#394d51")
	for side in [-1,1]:
		var p: Vector2 = center+tangent*159.*side+inward*3.0
		_box(p,14.0,Vector3(1.,16.4,1.),turn,"#3f4a49")
		_box(p,22.4,Vector3(2.4,1.6,2.),turn,"#ffc879",true)
