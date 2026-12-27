extends Node3D
## Кривошипно-шатунный механизм. Ось коленвала X, ход поршней вдоль Y.
## Угол задаёт привод Rust. Все размеры в метрах.
const IRON := Color("244348")
const EDGE := Color("49716f")
const STEEL := Color("a6b6bd")
const BRASS := Color("e2ad59")
const DARK := Color("18252b")
const COPPER := Color("bc643c")
const RED := Color("8c3527")
var size:Vector3
var angle:=0.
var rpm:=0.
var enabled:=true
var radius:float
var rod_length:float
var shaft:=Node3D.new()
var jackets:=Node3D.new()
var sliders:Array[Node3D]=[]
var rods:Array[Node3D]=[]
var bearings:Array[Vector3]=[]
var _parts:Dictionary={}
var _materials:Dictionary={}

# Объединяем детали одного цвета, которые движутся как одно целое.
func _add(group:Node3D,mesh:PrimitiveMesh,at:Vector3,rotation_:Basis,color:Color):
	if not _parts.has(group): _parts[group]={}
	if not _parts[group].has(color):
		var tool:=SurfaceTool.new()
		tool.begin(Mesh.PRIMITIVE_TRIANGLES)
		_parts[group][color]=tool
	_parts[group][color].append_from(mesh,0,Transform3D(rotation_,at))

func _finish():
	for group in _parts:
		var node:=MeshInstance3D.new()
		var result:=ArrayMesh.new()
		for color in _parts[group]:
			if not _materials.has(color):
				var m:=StandardMaterial3D.new()
				m.albedo_color=color
				m.metallic=0.48 if color in [BRASS,STEEL,COPPER] else 0.18
				m.roughness=0.39 if m.metallic>0.3 else 0.54
				_materials[color]=m
			_parts[group][color].set_material(_materials[color])
			_parts[group][color].commit(result)
		node.mesh=result
		group.add_child(node)
	_parts.clear()

func _bar(group:Node3D,p:Vector3,dim:Vector3,color:Color):
	var box:=BoxMesh.new()
	box.size=dim
	_add(group,box,p,Basis.IDENTITY,color)

func _tube(group:Node3D,a:Vector3,b:Vector3,r:float,color:Color,segments:=16):
	var c:=CylinderMesh.new()
	c.height=a.distance_to(b)
	c.top_radius=r
	c.bottom_radius=r
	c.radial_segments=segments
	c.rings=0
	_add(group,c,(a+b)*0.5,Basis(Quaternion(Vector3.UP,(b-a).normalized())),color)

func _ring(group:Node3D,p:Vector3,r:float,thickness:float,color:Color):
	var ring:=TorusMesh.new()
	ring.inner_radius=r-thickness
	ring.outer_radius=r+thickness
	ring.rings=48
	ring.ring_segments=10
	_add(group,ring,p,Basis(Vector3.BACK,PI/2.),color)

func build(dim:Vector3):
	size=dim
	var h:=size.y
	var w:=size.z
	var l:=size.x
	var k:=minf(h,minf(w,l*0.55))
	radius=minf(0.083*h,w*0.235)
	rod_length=0.255*h
	var center:=Vector3.UP*h*0.215
	add_child(shaft)
	shaft.position=center
	add_child(jackets)
	_bar(self,Vector3.UP*h*0.037,Vector3(l,h*0.074,w),DARK)
	_bar(self,Vector3.UP*h*0.079,Vector3(l*0.99,h*0.017,w*0.98),EDGE)
	for sign_ in [-1.,1.]:
		var sill:=Vector3(0,h*0.096,w*0.443*sign_)
		_bar(self,sill,Vector3(l*0.98,h*0.027,w*0.083),IRON)
		for j in 17:
			var bolt:Vector3=sill+Vector3.RIGHT*(j-8)*l*0.057
			_tube(self,bolt,bolt+Vector3.UP*h*0.022,k*0.013,BRASS,6)
	for i in 3:
		var pit:=Vector3((i-1)*l*0.29,h*0.087,0.)
		_bar(self,pit,Vector3(l*0.22,h*0.002,w*0.66),DARK)
	# В промежутках между щеками остаются только смещённые шатунные шейки.
	var prev:=-l*0.5
	for i in 3:
		var x:=(i-1)*l*0.29
		var dx:=minf(l*0.055,k*0.105)
		_tube(shaft,Vector3.RIGHT*prev,Vector3.RIGHT*(x-dx),k*0.055,STEEL)
		prev=x+dx
		var dir:=Vector3.UP.rotated(Vector3.RIGHT,TAU*i/3.)
		var pin:=Vector3.RIGHT*x+dir*radius
		_tube(shaft,pin-Vector3.RIGHT*dx,pin+Vector3.RIGHT*dx,k*0.048,STEEL)
		for side in [-1.,1.]:
			var foot:Vector3=Vector3.RIGHT*(x+dx*side)
			_tube(shaft,foot-dir*radius*0.48,foot+dir*radius,k*0.049,IRON)
			var journal:Vector3=foot+dir*radius
			_tube(shaft,journal-Vector3.RIGHT*k*0.023,journal+Vector3.RIGHT*k*0.023,k*0.061,BRASS)
		_stage(i,center+Vector3.RIGHT*x,k)
	_tube(shaft,Vector3.RIGHT*prev,Vector3.RIGHT*l*0.5,k*0.055,STEEL)
	# Опоры находятся между цилиндрами, оставляя свободный ход шатунов.
	for j in 4:
		var x:=(j-1.5)*l*0.29
		var bed:=Vector3.RIGHT*x
		_bar(self,bed+Vector3.UP*h*0.15,Vector3(k*0.083,h*0.127,w*0.31),IRON)
		var bearing_base:=bed+center
		_bar(self,bearing_base+Vector3.UP*k*0.038,Vector3(k*0.088,k*0.055,w*0.26),EDGE)
		for side in [-1.,1.]:
			var nut:Vector3=bearing_base+Vector3.BACK*k*0.096*side
			_tube(self,nut,nut+Vector3.UP*k*0.088,k*0.02,BRASS,6)
		_tube(self,bed+center-Vector3.RIGHT*k*0.044,bed+center+Vector3.RIGHT*k*0.044,k*0.075,BRASS)
		for side in [-1.,1.]:
			var a:=bed+Vector3(0,h*0.11,w*side*0.44)
			var b:=bed+Vector3(0,h*0.623,w*side*0.245)
			_tube(self,a,b,k*0.040,EDGE)
			_tube(self,a,a.lerp(b,0.12),k*0.055,IRON)
			_tube(self,a.lerp(b,0.93),b,k*0.052,BRASS)
			for offset in [0.12,0.17,0.89]:
				_tube(self,a.lerp(b,offset),a.lerp(b,offset+0.013),k*0.045,BRASS)
	_bar(self,Vector3.UP*h*0.627,Vector3(l*0.912,h*0.026,w*0.62),IRON)
	_bar(self,Vector3.UP*h*0.644,Vector3(l*0.912,h*0.009,w*0.62),EDGE)
	for side in [-1.,1.]:
		_bar(self,Vector3(0,h*0.636,w*0.311*side),Vector3(l*0.914,h*0.004,k*0.008),BRASS)
	var hub:=Vector3.LEFT*l*0.478
	var wheel:=minf(h*0.125,w*0.36)
	_ring(shaft,hub,wheel*0.95,wheel*0.046,STEEL)
	_ring(shaft,hub,wheel*0.87,wheel*0.06,RED)
	for i in 8:
		var spoke:=hub+Vector3.UP.rotated(Vector3.RIGHT,TAU*i/8.)*wheel*0.87
		_tube(shaft,hub,spoke,wheel*0.04,BRASS if i==0 else RED)
	_finish()
	pose(0.,0.)

func _stage(i:int,bearing:Vector3,k:float):
	bearings.append(bearing)
	var h:=size.y
	var x:=Vector3.RIGHT*bearing.x
	var r:=minf(size.x*0.121,size.z*0.257)*(0.60+0.20*i)
	var sleeve:=x+Vector3.UP*h*0.795
	_tube(jackets,sleeve-Vector3.UP*h*0.135,sleeve+Vector3.UP*h*0.135,r,IRON,40)
	# Ревизионный лючок с наружным фланцем.
	var dial:=x+Vector3(0,h*0.791,r*0.958)
	_tube(jackets,dial,dial+Vector3.BACK*k*0.026,k*0.088,BRASS,32)
	var face:=dial+Vector3.BACK*k*0.026
	_tube(jackets,face,face+Vector3.BACK*k*0.004,k*0.072,EDGE,32)
	for tick in 8:
		var ray:=Vector3.UP.rotated(Vector3.BACK,tick*TAU/8.)
		var nut:=face+ray*k*0.057
		_tube(jackets,nut,nut+Vector3.BACK*k*0.012,k*0.008,BRASS,6)
	for y in [0.68,0.897]:
		var rim:Vector3=x+Vector3.UP*h*y
		_tube(jackets,rim,rim+Vector3.UP*h*0.011,r*1.024,BRASS,40)
	for y in [0.649,0.918]:
		var cap:Vector3=x+Vector3.UP*h*y
		_tube(self,cap,cap+Vector3.UP*h*0.025,r*1.104,EDGE,40)
		_tube(self,cap,cap+Vector3.UP*h*0.006,r*1.125,BRASS,40)
		for j in 12:
			var bolt:Vector3=cap+Vector3.RIGHT.rotated(Vector3.UP,j*TAU/12.)*r*0.987
			_tube(self,bolt,bolt+Vector3.UP*h*0.038,k*0.013,BRASS,6)
	_tube(self,x+Vector3.UP*h*0.94,x+Vector3.UP*h*0.956,r*0.84,IRON,32)
	_tube(self,x+Vector3.UP*h*0.955,x+Vector3.UP*h*0.966,r*0.39,BRASS,32)
	var pipe:=x+Vector3.FORWARD*size.z*0.34
	_tube(self,pipe+Vector3.UP*h*0.64,pipe+Vector3.UP*h*0.973,k*0.042,COPPER)
	_tube(self,pipe+Vector3.UP*h*0.959,x+Vector3.UP*h*0.959,k*0.036,COPPER)
	for side in [-1.,1.]:
		var guide:Vector3=x+Vector3.RIGHT*k*0.091*side
		_bar(self,guide+Vector3.UP*h*0.5,Vector3(k*0.025,h*0.244,k*0.061),STEEL)
	var ram:=Node3D.new()
	add_child(ram)
	sliders.append(ram)
	_bar(ram,Vector3.ZERO,Vector3(k*0.155,k*0.098,k*0.11),BRASS)
	_tube(ram,Vector3.ZERO,Vector3.UP*h*0.328,k*0.034,STEEL)
	_tube(ram,Vector3.UP*h*0.307,Vector3.UP*h*0.348,r*0.96,STEEL,36)
	_tube(ram,Vector3.UP*h*0.323,Vector3.UP*h*0.332,r*0.977,DARK,36)
	var rod:=Node3D.new()
	add_child(rod)
	rods.append(rod)
	_tube(rod,Vector3.ZERO,Vector3.UP*rod_length,k*0.035,STEEL)
	_tube(rod,Vector3.LEFT*k*0.069,Vector3.RIGHT*k*0.069,k*0.067,BRASS)
	_tube(rod,Vector3.UP*rod_length-Vector3.RIGHT*k*0.074,Vector3.UP*rod_length+Vector3.RIGHT*k*0.074,k*0.035,DARK)

func pose(phase:float,speed:float):
	angle=phase
	rpm=speed
	shaft.rotation.x=phase
	for i in 3:
		var a:=phase+TAU*i/3.
		var z:=radius*sin(a)
		var dy:=sqrt(rod_length*rod_length-z*z)
		var pin:=bearings[i]+Vector3(0,radius*cos(a),z)
		sliders[i].position=pin+Vector3(0,dy,-z)
		rods[i].transform=Transform3D(Basis(Vector3.RIGHT,atan2(-z,dy)),pin)
