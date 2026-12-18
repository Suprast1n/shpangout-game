extends Node3D
## Два продолжения берега за краями верфи. Русло и спусковые полосы пусты.
var arms: Array[Rect2] = []
var channel_gap := 0.0
var workshop_drives: Array[Rect2] = []
var gate_lanes: Array[Rect2] = []
var gate_stock: Array[Rect2] = []
var buildings: Array[Rect2] = []
var walk_shore: Array[Dictionary] = []
var gate_centers := PackedVector3Array()
var quay_plants: Array[Node3D] = []
const Ground := preload("res://scripts/yard_ground.gd")
const BrickTexture := preload("res://shaders/yard_brick.gdshader")
const YardDetail := preload("res://scripts/yard_detail.gd")
const STONE := Color("#6a6b63")
const DAMP := Color("#464c43")
const CAP := Color("#ac9c81")
const WOOD := Color("#54473a")
const BRICK := Color("#825f4c")
const ROOF := Color("#435459")
const DOOR := Color("#58605c")
const SHEET := Color("#4c5a5d")
const SHEET_DARK := Color("#3d4c50")
const SHEET_EDGE := Color("#755947")
const SKID_WOOD := Color("#887055")
const WINDOW := Color("#b2b1a1")
var _groups: Dictionary = {}


func build(coast: float, left: float, right: float, ship_length: float) -> void:
	channel_gap=right-left
	var reach := maxf(120.0,ship_length*1.35)
	var depth := maxf(42.0,ship_length*0.52)
	_arm(coast,left,-1,reach,depth,ship_length)
	_arm(coast,right,1,reach,depth,ship_length)
	_flush()


func _arm(coast: float, inner: float, side: int, reach: float, depth: float, length: float) -> void:
	# Заходит под край земляной площадки, а не упирается в неё торцом.
	var z_start := inner-float(side)*4.0
	var z_end := inner+side*reach
	var land_x := coast+depth+maxf(28.0,length*0.48)
	var segments := 12
	var height := clampf(length*0.014,1.35,3.8)
	var edge_nodes: Array[Vector3]=[]
	for i in segments+1:
		var f := float(i)/segments
		var z := lerpf(z_start,z_end,f)
		var water_edge := coast+lerpf(3.0,depth*0.16,f*f)+sin(f*3.9)*depth*0.08
		edge_nodes.append(Vector3(water_edge,height,z))
	walk_shore.append({"edges":PackedVector3Array(edge_nodes),"end":land_x})
	var top := SurfaceTool.new()
	var wall := SurfaceTool.new()
	var wet := SurfaceTool.new()
	for tool in [top,wall,wet]:
		tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in segments:
		var a := edge_nodes[i]
		var b := edge_nodes[i+1]
		_quad(top,a,b,Vector3(land_x,height,b.z),Vector3(land_x,height,a.z),Vector3.UP)
		var face := (b-a).cross(Vector3.UP).normalized()
		if face.x>0.0:
			face=-face
		_quad(wall,a,b,Vector3(b.x,0.46,b.z),Vector3(a.x,0.46,a.z),face)
		_quad(wet,Vector3(a.x-0.02,0.46,a.z),Vector3(b.x-0.02,0.46,b.z),
			Vector3(b.x-0.02,-1.7,b.z),Vector3(a.x-0.02,-1.7,a.z),face)
		var width := Vector2(b.x-a.x,b.z-a.z).length()
		var mz := (a.z+b.z)*0.5
		var x := (a.x+b.x)*0.5
		var rotation_y := atan2(b.x-a.x,b.z-a.z)
		_box(Vector3(x+0.19,height+0.13,mz),Vector3(0.65,0.26,width+0.025),CAP,rotation_y)
		_box(Vector3(x+0.95,height+0.22,mz),Vector3(0.28,0.42,0.28),WOOD)
		for f in [0.26,0.74]:
			var p := a.lerp(b,f)
			_box(Vector3(p.x-0.10,(height-0.6)*0.5,p.z),Vector3(0.22,height+0.6,0.24),WOOD)
	var soil := Ground.surface(coast,0.0,false,depth,Vector2(z_start,z_end))
	_surface(top,soil)
	_surface(wall,_mat(STONE,true))
	_surface(wet,_mat(DAMP,true))
	arms.append(Rect2(Vector2(coast+2.0,minf(z_start,z_end)),Vector2(land_x-coast-2.0,absf(z_end-z_start))))
	var sheds: Array[Rect2] = []
	for i in (4 if length>=100.0 else 2):
		var fraction := 0.24+float(i)*(0.16 if length>=100.0 else 0.34)
		var p := edge_nodes[roundi(fraction*segments)]
		var z_width := minf(21.0,reach*0.12)
		var deep := 7.0+float(i%2)*2.7
		var base := Vector3(p.x+12.0+4.0*(i%2),height,p.z)
		_shed(base,z_width,deep)
		var limits := Vector2(deep,z_width)
		var footprint := Rect2(Vector2(base.x,base.z)-limits*0.5,limits)
		sheds.append(footprint)
		buildings.append(footprint)
		_workshop_approach(base-Vector3.RIGHT*deep*0.5,i,side)
	_grow_quay(soil,edge_nodes,sheds,height,side,land_x)


func _grow_quay(material: ShaderMaterial, edges: Array[Vector3], sheds: Array[Rect2],
		height: float, side: int, inland_x: float) -> void:
	var keep_clear: Array[Rect2] = []
	for rects in [workshop_drives,gate_stock,sheds]:
		for box: Rect2 in rects:
			keep_clear.append(box.grow(1.35))
	var growth := Ground.new()
	growth.name="QuayWeeds%d" % (quay_plants.size()+1)
	add_child(growth)
	quay_plants.append(growth)
	for i in edges.size()-1:
		if i<1:
			continue
		var edge := edges[i].lerp(edges[i+1],0.5)
		var x := minf(edge.x+13.4+float(i%3)*3.2,inland_x-4.0)
		var size := Vector2(1.9+0.65*float(i%3),2.1+0.61*float(i%4))
		growth.seed_patch(Vector2(x,edge.z),size,height,0.0,keep_clear,1801+side*71+i*11)
	growth.paint(material)


func _shed(base: Vector3, wide: float, deep: float) -> void:
	var h := 4.3
	_box(base+Vector3.UP*(h*0.5),Vector3(deep,h,wide),BRICK)
	_box(base+Vector3.UP*0.21,Vector3(deep+0.31,0.37,wide+0.31),STONE)
	for sign_ in [-1,1]:
		var sign_x := float(sign_)
		var angle := -sign_x*0.29
		_box(base+Vector3(sign_x*deep*0.25,h+deep*0.075,0),
			Vector3(deep*0.55,0.18,wide+0.85),ROOF,0.0,angle)
	_box(base+Vector3(-deep*0.5-0.033,1.55,0),Vector3(0.09,3.10,2.44),DOOR)
	for side in [-1,1]:
		for i in 2:
			var z: float=side*(2.5+float(i)*2.0)
			_box(base+Vector3(-deep*0.5-0.025,2.6,z),Vector3(0.06,0.92,1.18),DOOR)
			_box(base+Vector3(-deep*0.5-0.071,2.62,z),Vector3(0.04,0.68,0.91),WINDOW)
			_box(base+Vector3(-deep*0.5-0.10,2.63,z),Vector3(0.05,0.70,0.08),DOOR)


func _workshop_approach(gate: Vector3,index: int,side: int) -> void:
	gate_centers.append(gate)
	var dimension := Vector2(7.1+float(index%2)*0.65,7.2)
	var center := Vector2(gate.x-dimension.x*0.5-0.035,gate.z)
	var drive := YardDetail.make_drive(dimension,float((index+side+1)%2))
	drive.name="WorkshopDrive%d" % gate_centers.size()
	drive.position=Vector3(center.x,gate.y+0.025,center.y)
	add_child(drive)
	workshop_drives.append(Rect2(center-dimension*0.5,dimension))
	# Запас для тележки и открывания ворот, без металла в створе.
	gate_lanes.append(Rect2(Vector2(gate.x-dimension.x,gate.z-1.42),Vector2(dimension.x,2.84)))
	for end in [-1,1]:
		var place := Vector3(gate.x-1.45-0.18*index,gate.y,gate.z+float(end)*4.10)
		_gate_sheets(place,Vector2(2.25+float(index%3)*0.38,3.32+0.24*float(index%2)),
			8+(index+end+3)%5, float(side*end))


func _gate_sheets(base: Vector3,size: Vector2,count: int,turn: float) -> void:
	gate_stock.append(Rect2(Vector2(base.x,base.z)-size*0.5-Vector2(0.25,0.30),size+Vector2(0.50,0.60)))
	for skid in [-1.0,1.0]:
		_box(base+Vector3(skid*size.x*0.32,0.075,0),Vector3(0.22,0.15,size.y*1.08),SKID_WOOD)
	for i in count:
		var step := float(i)
		var wobble := sin(step*2.15)*0.105
		var p := base+Vector3(wobble,0.179+step*0.054,cos(step*2.18)*0.091)
		var color := SHEET if i%3==0 else SHEET_DARK
		_box(p,Vector3(size.x,0.052,size.y-step*0.015),color,turn*0.032)
		if i%2==0:
			_box(p+Vector3(-size.x*0.498,0.008,0),Vector3(0.028,0.022,size.y*0.92),SHEET_EDGE,turn*0.032)


func _quad(tool: SurfaceTool,a: Vector3,b: Vector3,c: Vector3,d: Vector3,n: Vector3) -> void:
	for p in [a,b,c,a,c,d]:
		tool.set_normal(n)
		tool.add_vertex(p)


func _mat(c: Color, double_sided := false) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color=c
	m.roughness=0.93
	if double_sided:
		m.cull_mode=BaseMaterial3D.CULL_DISABLED
	return m


func _surface(tool: SurfaceTool,material: Material) -> void:
	var mesh := MeshInstance3D.new()
	mesh.mesh=tool.commit()
	mesh.material_override=material
	add_child(mesh)


func _box(p: Vector3,size: Vector3,c: Color,yaw := 0.0,roof_roll := 0.0) -> void:
	if not _groups.has(c):
		_groups[c]=[]
	var orient := Basis(Vector3.UP,yaw)*Basis(Vector3.BACK,roof_roll)
	_groups[c].append(Transform3D(orient.scaled_local(size),p))


func _flush() -> void:
	for c in _groups:
		var transforms: Array=_groups[c]
		var multi := MultiMesh.new()
		multi.transform_format=MultiMesh.TRANSFORM_3D
		multi.mesh=BoxMesh.new()
		multi.instance_count=transforms.size()
		for i in transforms.size():
			multi.set_instance_transform(i,transforms[i])
		var node := MultiMeshInstance3D.new()
		node.multimesh=multi
		if c==BRICK:
			var brick := ShaderMaterial.new()
			brick.shader=BrickTexture
			node.material_override=brick
		else:
			node.material_override=_mat(c)
		add_child(node)
	_groups.clear()
