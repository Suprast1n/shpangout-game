extends Node3D
## Маленький салон на палубе игрока. Дверь отделана отдельно от точной
## коллизии створки; окраска не меняет ни проём, ни модель затопления.
const HALF_LENGTH := 2.8
const WIDTH := 2.95
const DOOR_WIDTH := 0.96
const DOOR_TOP := 2.08
const TOP := 2.65
const WOOD := Color("#67432f")
const CREAM := Color("#ddd1ad")
const BRASS := Color("#a98443")
const SALOON_GLASS:=preload("res://shaders/promenade_glass.gdshader")

var faces := PackedVector3Array()
var door_points := PackedVector3Array()
var hinge := Node3D.new()
var panels_count:=0
var handle_node: Node3D
var door_face: MeshInstance3D
var _dir:=1.0
var _tween: Tween
var _materials := {}


func build(deck: Dictionary,outline: PackedVector3Array,deck_edge: float) -> void:
	var cfg: Dictionary=deck.saloon
	var at:=lerpf(deck.x[0],deck.x[1],float(cfg.at)*0.01)
	var side: int=0 if bool(cfg.port_side) else 1
	_dir=1.0 if side==0 else -1.0
	var out: float=INF if side==0 else -INF
	for k in range(-3,4):
		var span:=_pair(outline,at+float(k)*0.95)
		out=minf(out,span.x) if side==0 else maxf(out,span.y)
	var outer:=out-_dir*1.70
	var span:=_pair(outline,at)
	var t:=clampf(2.*(outer-span.y)/maxf(0.01,span.x-span.y)-1.,-1.,1.)
	position=Vector3(at,deck_edge+float(deck.camber)*(1.0-t*t),outer)
	var wall:=_mat(CREAM,0.64)
	var timber:=_mat(WOOD,0.48)
	var left: float=(-HALF_LENGTH-DOOR_WIDTH*0.5)*0.5
	var slab_width: float=HALF_LENGTH-DOOR_WIDTH*0.5
	for x in [left,-left]:
		_bay(x,slab_width,wall,timber)
		_trim(Vector3(x,0.31,-_dir*0.062),Vector3(slab_width,0.74,0.033),timber)
	_wall(Vector3(0.,(DOOR_TOP+TOP)*0.5,0.),Vector3(DOOR_WIDTH,TOP-DOOR_TOP,0.105),wall)
	_wall(Vector3(0.,1.18,-_dir*WIDTH),Vector3(HALF_LENGTH*2.,TOP+0.29,0.115),wall)
	_trim(Vector3(0.,0.31,-_dir*(WIDTH-0.071)),Vector3(HALF_LENGTH*2.,0.75,0.038),timber)
	for x in [-HALF_LENGTH,HALF_LENGTH]:
		_wall(Vector3(x,1.18,-_dir*WIDTH*0.5),Vector3(0.108,TOP+0.29,WIDTH),wall)
		_trim(Vector3(x-signf(x)*0.063,0.31,-_dir*WIDTH*0.5),Vector3(0.038,0.75,WIDTH),timber)
	_wall(Vector3(0.,TOP+0.056,-_dir*WIDTH*0.5),Vector3(HALF_LENGTH*2.+0.10,0.12,WIDTH+0.10),wall)
	for x in [-0.52,0.52]:
		_trim(Vector3(x,1.04,_dir*0.015),Vector3(0.078,2.08,0.16),timber)
	_trim(Vector3(0.,DOOR_TOP+0.03,_dir*0.015),Vector3(1.13,0.081,0.16),timber)
	_door(cfg)
	_furniture()
	# Плашка находится над реальным проёмом, а не в видах камеры.
	var sign:=Label3D.new()
	sign.text="САЛОН"
	sign.font_size=42
	sign.pixel_size=0.00275
	sign.position=Vector3(0.,2.34,_dir*0.071)
	sign.rotation.y=0.0 if _dir>0.0 else PI
	sign.modulate=Color("#573b24")
	sign.outline_size=0
	add_child(sign)


func _pair(outline: PackedVector3Array,x: float) -> Vector2:
	for i in range(2,outline.size(),2):
		var a:=outline[i-2]
		var b:=outline[i]
		if x<=b.x:
			var u:=clampf(inverse_lerp(a.x,b.x,x),0.,1.)
			return Vector2(lerpf(a.z,b.z,u),lerpf(outline[i-1].z,outline[i+1].z,u))
	return Vector2(outline[outline.size()-2].z,outline[outline.size()-1].z)


func _mat(c: Color, rough := 0.63, metal := 0.0) -> StandardMaterial3D:
	var key:=c.to_html()+str(rough)+":"+str(metal)
	if not _materials.has(key):
		var m:=StandardMaterial3D.new()
		m.albedo_color=c
		m.roughness=rough
		m.metallic=metal
		_materials[key]=m
	return _materials[key]


func _box(p: Vector3,size: Vector3,m: Material,parent: Node3D) -> MeshInstance3D:
	var mesh:=BoxMesh.new()
	mesh.size=size
	var node:=MeshInstance3D.new()
	node.mesh=mesh
	node.material_override=m
	parent.add_child(node)
	node.position=p
	return node


func _trim(p: Vector3,size: Vector3,m: Material) -> void:
	_box(p,size,m,self)


func _wall(p: Vector3,size: Vector3,m: Material) -> void:
	var n:=_box(p,size,m,self)
	for vertex in n.mesh.get_faces():
		faces.append(position+p+vertex)


func _bay(x: float,span: float,wall: Material,timber: Material) -> void:
	const W := 0.96
	const LO := 1.10
	const HI := 1.90
	for side in [-1.0,1.0]:
		var w: float=(span-W)*0.5
		_wall(Vector3(x+side*(W+w)*0.5,1.18,0.),Vector3(w,TOP+0.29,0.105),wall)
	_wall(Vector3(x,(LO-0.30)*0.5,0.),Vector3(W,LO+0.30,0.105),wall)
	_wall(Vector3(x,(HI+TOP)*0.5,0.),Vector3(W,TOP-HI,0.105),wall)
	var sheet:=QuadMesh.new()
	sheet.size=Vector2(W,HI-LO)
	var glass:=MeshInstance3D.new()
	glass.mesh=sheet
	var material:=ShaderMaterial.new()
	material.shader=SALOON_GLASS
	material.set_shader_parameter("etched",0.85)
	glass.material_override=material
	glass.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(glass)
	glass.position=Vector3(x,(HI+LO)*0.5,0.)
	var a:=position+Vector3(x-W*0.5,LO,0.)
	var b:=position+Vector3(x+W*0.5,LO,0.)
	var c:=position+Vector3(x+W*0.5,HI,0.)
	var d:=position+Vector3(x-W*0.5,HI,0.)
	for v in [a,b,c,a,c,d]:
		faces.append(v)
	for side in [-1.0,1.0]:
		_trim(Vector3(x+W*0.5*side,(HI+LO)*0.5,0.),Vector3(0.055,HI-LO+0.045,0.125),timber)
	for y in [LO,HI]:
		_trim(Vector3(x,y,0.),Vector3(W,0.057,0.125),timber)


func _door(cfg: Dictionary) -> void:
	hinge.name="SaloonLeafPivot"
	add_child(hinge)
	hinge.position=Vector3(-DOOR_WIDTH*0.5+0.016,0.0,0.0)
	var c: Array=cfg.color
	var base:=Color8(int(c[0]),int(c[1]),int(c[2]))
	var body_size:=Vector3(DOOR_WIDTH-0.032,DOOR_TOP-0.055,0.067)
	var center:=Vector3(body_size.x*0.5,DOOR_TOP*0.5-0.005,0.)
	door_face=_box(center,body_size,_mat(base,0.43),hinge)
	door_face.name="DoorLeaf"
	for sx in [-1,1]:
		for sy in [-1,1]:
			for sz in [-1,1]:
				door_points.append(center+body_size*Vector3(sx,sy,sz)*0.5)
	var style: int=int(cfg.panels)
	if style>0:
		panels_count=style*2
		for j in style:
			var center_y: float=1.05 if style==1 else 0.55+0.99*j
			var h: float=1.55 if style==1 else 0.73
			for side in [-1,1]:
				var z: float=0.043*side
				_box(Vector3(center.x,center_y,z),Vector3(0.60,h,0.032),_mat(base.darkened(0.21),0.50),hinge)
				for s in [-1,1]:
					_box(Vector3(center.x+0.302*s,center_y,z*1.08),Vector3(0.04,h+0.027,0.042),_mat(base.lightened(0.075),0.35),hinge)
					_box(Vector3(center.x,center_y+0.5*h*s,z*1.08),Vector3(0.60,0.039,0.042),_mat(base.lightened(0.075),0.35),hinge)
	_handle(int(cfg.handle),body_size.x-0.12)


func _handle(style: int,x: float) -> void:
	handle_node=Node3D.new()
	handle_node.name="DoorHandle"
	handle_node.set_meta("style",style)
	hinge.add_child(handle_node)
	var metal:=_mat(BRASS,0.30,0.71)
	for side in [-1,1]:
		_box(Vector3(x,1.01,0.043*side),Vector3(0.10,0.20,0.020),metal,handle_node)
		if style==0:
			var knob:=SphereMesh.new()
			knob.radius=0.044
			knob.height=0.088
			knob.radial_segments=12
			var node:=MeshInstance3D.new()
			node.mesh=knob
			node.material_override=metal
			node.position=Vector3(x,1.02,0.088*side)
			handle_node.add_child(node)
		elif style==1:
			_box(Vector3(x,1.025,0.084*side),Vector3(0.034,0.034,0.105),metal,handle_node)
			_box(Vector3(x-0.055,1.025,0.13*side),Vector3(0.137,0.035,0.044),metal,handle_node)
		else:
			for y in [0.94,1.15]:
				_box(Vector3(x,y,0.085*side),Vector3(0.043,0.040,0.105),metal,handle_node)
			_box(Vector3(x,1.045,0.13*side),Vector3(0.034,0.25,0.043),metal,handle_node)


var _ceiling_light: OmniLight3D

func _furniture() -> void:
	var wood:=_mat(WOOD,0.52)
	var velvet:=_mat(Color("#6d3834"),0.84)
	for x in [-1.77,1.77]:
		_wall(Vector3(x,0.23,-_dir*(WIDTH-0.37)),Vector3(1.54,0.44,0.65),wood)
		_trim(Vector3(x,0.48,-_dir*(WIDTH-0.34)),Vector3(1.52,0.12,0.61),velvet)
		_trim(Vector3(x,0.70,-_dir*(WIDTH-0.13)),Vector3(1.52,0.55,0.17),velvet)
	var light:=OmniLight3D.new()
	light.position=Vector3(0.,2.25,-_dir*1.43)
	light.light_color=Color("#ffdda1")
	light.light_energy=0.64
	light.omni_range=3.4
	light.light_specular=0.20
	light.shadow_enabled=false
	add_child(light)
	_ceiling_light=light
	var glow:=_mat(Color("#f6d69d"))
	glow.emission_enabled=true
	glow.emission=Color("#f6cf90")
	glow.emission_energy_multiplier=0.42
	_trim(Vector3(0.,2.54,-_dir*1.46),Vector3(0.36,0.12,0.32),glow)


func set_dusk(on: bool) -> void:
	if _ceiling_light:
		_ceiling_light.light_energy=1.18 if on else 0.64


func can_close(world_feet: Vector3) -> bool:
	var pos:=to_local(world_feet)
	return not (absf(pos.x)<0.80 and pos.z*_dir>-1.16 and pos.z*_dir<0.30 and pos.y>-0.56 and pos.y<2.1)


func move_door(open: bool) -> void:
	if _tween:
		_tween.kill()
	_tween=create_tween().set_process_mode(Tween.TWEEN_PROCESS_PHYSICS)
	_tween.tween_property(hinge,"rotation:y",_dir*PI*0.5 if open else 0.0,0.30).set_trans(Tween.TRANS_CUBIC)
