extends Node3D
## Визуальные секторы ходовых огней. Оси проекта: +X в нос, −Z на правый борт.
const PORT := 0
const STARBOARD := 1
const FORE := 2
const AFT := 3
const STERN := 4

const RED := Color("#ff4038")
const GREEN := Color("#25e884")
const WHITE := Color("#fff4d8")
const REACH := 840.0
const SECTOR := 112.5

var lamps: Dictionary = {}
var enabled := false
var _bearing_origin := Vector3.ZERO
static var _texture: GradientTexture2D


static func in_sector(kind: int, bearing: float) -> bool:
	match kind:
		PORT:
			return bearing>=0.0 and bearing<=SECTOR
		STARBOARD:
			return bearing<=0.0 and bearing>=-SECTOR
		FORE,AFT:
			return absf(bearing)<=SECTOR
		STERN:
			return absf(bearing)>=SECTOR
	return false


static func _bounds_at(frames: Array,x: float, fallback: AABB) -> Vector3:
	if frames.size()<2:
		return Vector3(fallback.end.y,fallback.position.z,fallback.end.z)
	var i:=1
	while i<frames.size()-1 and float(frames[i].station)<x:
		i+=1
	var u:=clampf(inverse_lerp(frames[i-1].station,frames[i].station,x),0.0,1.0)
	var a:=_section(frames[i-1].section)
	var b:=_section(frames[i].section)
	return a.lerp(b,u)


static func _section(section: Array) -> Vector3:
	var t:=Vector3(-INF,0.0,0.0)
	for p in section:
		t.x=maxf(t.x,float(p.y))
		t.y=minf(t.y,-float(p.x))
		t.z=maxf(t.z,-float(p.x))
	return t


func build_for_hull(design: Dictionary, box: AABB) -> void:
	var frames: Array=design.get("frames",[])
	var stern: float=frames.front().station if frames.size()>=2 else box.position.x
	var bow: float=frames.back().station if frames.size()>=2 else box.end.x
	var length:=maxf(0.1,bow-stern)
	var fore_x:=lerpf(stern,bow,0.68)
	var aft_x:=lerpf(stern,bow,0.29)
	var step:=clampf(length*0.037,1.05,4.0)
	var fore_floor:=_bounds_at(frames,fore_x,box).x
	var aft_floor:=_bounds_at(frames,aft_x,box).x
	var forward_light:=Vector3(fore_x,fore_floor+step+0.9,0.0)
	var aft_light:=Vector3(aft_x,maxf(aft_floor+step+2.0,forward_light.y+1.0),0.0)
	var existing_fore:=_mast(design,fore_x,stern+length*0.50,INF,0.56)
	if existing_fore.is_finite():
		forward_light=existing_fore
	var existing_aft:=_mast(design,aft_x,-INF,stern+length*0.50,0.72)
	if existing_aft.is_finite():
		aft_light=existing_aft
	aft_light.y=maxf(aft_light.y,forward_light.y+0.5)
	var side_x:=minf(lerpf(stern,bow,0.63),forward_light.x-length*0.015)
	var rail:=_bounds_at(frames,side_x,box)
	_bearing_origin=Vector3((stern+bow)*0.5,0.0,(rail.y+rail.z)*0.5)
	var stern_x:=lerpf(stern,bow,0.03)
	var stern_floor:=_bounds_at(frames,stern_x,box).x
	var size:=clampf(length*0.0026,0.11,0.29)
	_place(PORT,Vector3(side_x,rail.x+1.62,rail.z+0.33),RED,size,1.45)
	_place(STARBOARD,Vector3(side_x,rail.x+1.62,rail.y-0.33),GREEN,size,1.45)
	_place(FORE,forward_light,WHITE,size,0.0 if existing_fore.is_finite() else forward_light.y-fore_floor)
	if length>=50.0:
		_place(AFT,aft_light,WHITE,size,0.0 if existing_aft.is_finite() else aft_light.y-aft_floor)
	_place(STERN,Vector3(stern_x,stern_floor+1.40,0.0),WHITE,size,1.40)


static func _mast(design: Dictionary,target: float,lo: float,hi: float,height: float) -> Vector3:
	var best:=INF
	var point:=Vector3(INF,INF,INF)
	for b: Dictionary in design.get("workbench",{}).get("blocks",[]):
		if b.get("decor_profile","")!="mast":
			continue
		var x: float=(b.at[0]+b.size[0]*0.5)*0.01
		var z: float=-(b.at[1]+b.size[1]*0.5)*0.01
		if x<lo or x>=hi or absf(z)>0.21 or absf(x-target)>=best:
			continue
		best=absf(x-target)
		# У штатной мачты есть наклон к корме; фонарь вынесен перед стволом.
		point=Vector3(x+0.48-b.size[2]*0.00063*height,(b.at[2]+b.size[2]*height)*0.01,z)
	return point


func build_for_packet() -> void:
	# Модель парохода рисуется в масштабе 1:5, координаты — до масштаба.
	_place(PORT,Vector3(10,25.,8.15),RED,1.24,2.1)
	_place(STARBOARD,Vector3(10,25.,-8.15),GREEN,1.24,2.1)
	_place(FORE,Vector3(63.8,36.5,0),WHITE,1.26,0.0)
	_place(STERN,Vector3(-60,23.1,0),WHITE,1.23,2.3)


func _place(kind: int, point: Vector3, color: Color, size: float, post: float) -> void:
	if _texture==null:
		var gradient:=Gradient.new()
		gradient.offsets=PackedFloat32Array([0.0,0.24,0.43,0.72,1.0])
		gradient.colors=PackedColorArray([Color.WHITE,Color(1,1,1,0.96),Color(1,1,1,0.47),Color(1,1,1,0.10),Color(1,1,1,0)])
		_texture=GradientTexture2D.new()
		_texture.width=48
		_texture.height=48
		_texture.fill=GradientTexture2D.FILL_RADIAL
		_texture.fill_from=Vector2(0.5,0.5)
		_texture.fill_to=Vector2(1.0,0.5)
		_texture.gradient=gradient
	if post>0.0:
		var support:=CylinderMesh.new()
		support.height=post
		support.top_radius=size*0.105
		support.bottom_radius=size*0.16
		support.radial_segments=7
		_mount(support,point-Vector3.UP*(post*0.5))
	var housing:=BoxMesh.new()
	housing.size=Vector3(size*0.8,size*0.52,size*0.76)
	_mount(housing,point-Vector3.UP*size*0.31)
	var lamp:=Sprite3D.new()
	lamp.name=["PortRed","StarboardGreen","ForwardWhite","AftWhite","SternWhite"][kind]
	lamp.texture=_texture
	lamp.billboard=BaseMaterial3D.BILLBOARD_ENABLED
	lamp.pixel_size=size*2.7/float(_texture.width)
	lamp.position=point
	lamp.modulate=color
	lamp.hide()
	add_child(lamp)
	lamps[kind]=lamp


func _mount(mesh: Mesh, point: Vector3) -> void:
	var body:=MeshInstance3D.new()
	var mat:=StandardMaterial3D.new()
	mat.albedo_color=Color("#3a4143")
	mat.metallic=0.25
	mat.roughness=0.58
	body.mesh=mesh
	body.material_override=mat
	body.position=point
	add_child(body)


func set_active(on: bool) -> void:
	enabled=on
	if not on:
		for lamp: Sprite3D in lamps.values():
			lamp.hide()


func sync(viewer: Camera3D) -> void:
	if not enabled or not viewer:
		return
	var eye:=to_local(viewer.global_position)-_bearing_origin
	var bearing:=snappedf(rad_to_deg(atan2(eye.z,eye.x)),0.0001)
	var distance:=viewer.global_position.distance_to(to_global(_bearing_origin))
	var alpha:=1.0-smoothstep(REACH*0.70,REACH,distance)
	for kind: int in lamps:
		var lamp: Sprite3D=lamps[kind]
		lamp.visible=alpha>0.0 and in_sector(kind,bearing)
		if lamp.visible:
			var color:=lamp.modulate
			color.a=alpha
			lamp.modulate=color
			# Огни на расстоянии остаются точками, но не рисуются поверх препятствий.
			lamp.scale=Vector3.ONE*maxf(1.0,distance*0.009/maxf(0.10,lamp.pixel_size*48.0*global_basis.x.length()))
