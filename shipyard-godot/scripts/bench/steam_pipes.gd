extends "res://scripts/bench/machine_mesh.gd"
## Геометрия в метрах. Положение штуцеров согласовано с SteamPipe::points в Rust.
var branches:Dictionary={}
var headers:Dictionary={}
var signature:Array=[]
var vapor:MultiMeshInstance3D

static func xyz(p:Array)->Vector3:
	return Vector3(p[0],p[1],p[2])*0.01

static func route(a:Dictionary,b:Dictionary,via:Array,header:=false)->PackedVector3Array:
	var da:=xyz(a.size)
	var db:=xyz(b.size)
	var start:=xyz(a.at)+da*Vector3(0.06,0.5,0.76)
	var end:=xyz(b.at)+db*Vector3(0.07 if header else 0.21,0.5,0.795)
	var offset:=0.32 if header else 0.14
	end.y+=db.y*(-offset if start.y<end.y else offset)
	var points:=PackedVector3Array([start])
	for p in via: points.append(xyz(p))
	points.append(end)
	return points

func rebuild(blocks:Array,connections:Array,cut:Vector3i,selected:=Vector2i.ZERO,index:=-1):
	var links:=connections.filter(func(l):return l.has("pipe"))
	if links.is_empty() and signature.is_empty(): return
	var parts:={}
	for b in blocks:
		if b.kind in ["boiler","steamengine"]: parts[int(b.id)]=b
	var data:=[links,parts,cut,selected,index] if not links.is_empty() else []
	if data==signature: return
	signature=data.duplicate(true)
	branches.clear()
	headers.clear()
	for child in get_children():
		if child!=vapor:
			remove_child(child)
			child.queue_free()
	for l in links:
		var a:Dictionary=parts.get(int(l.a),{})
		var b:Dictionary=parts.get(int(l.b),{})
		if a.is_empty() or b.is_empty(): continue
		var key:=Vector2i(a.id,b.id) if a.kind=="boiler" else Vector2i(b.id,a.id)
		var header:bool=l.pipe.get("header",false)
		var path:=route(parts[key.x],parts[key.y],l.pipe.via_cm,header)
		if Array(path).any(func(p):return p.x*100>cut.x or p.y*100>cut.y or p.z*100>cut.z): continue
		for i in path.size():
			var p:=path[i]
			path[i]=Vector3(p.x,p.z,-p.y)
		if header:
			if not headers.has(key.y):
				var manifold:=preload("res://scripts/bench/steam_header.gd").new()
				headers[key.y]=manifold
				add_child(manifold)
				var engine:Dictionary=parts[key.y]
				var dim:=xyz(engine.size)
				var mid:=xyz(engine.at)+dim*Vector3(0.07,0.5,0.795)
				manifold.position=Vector3(mid.x,mid.z,-mid.y)
				manifold.build(dim)
			# Корпус невозвратного клапана между аварийной муфтой и коллектором.
			var axis:=path[-2].direction_to(path[-1])
			var d:=minf(path[-2].distance_to(path[-1])*0.16,0.09)
			if d>0.001:
				var seat:=path[-1]-axis*d*1.35
				var radius:float=l.pipe.diameter_mm*0.0008+0.016
				_tube(self,seat-axis*d,seat+axis*d,radius,BRASS)
				_tube(self,seat-axis*d*0.6,seat+axis*d*0.6,radius*1.09,IRON)
		_build_line(key,path,l.pipe.diameter_mm*0.0005+0.006,l.pipe.open,index if key==selected else -1)
	_finish()

func _build_line(key:Vector2i,path:PackedVector3Array,r:float,on:bool,mark:int):
	for i in path.size()-1:
		var a:=path[i]
		var b:=path[i+1]
		if a.distance_to(b)<0.001: return
		var axis:=a.direction_to(b)
		_tube(self,a,b,r,COPPER)
		for p in [a,b]:
			_tube(self,p-axis*r*0.46,p+axis*r*0.46,r*1.38,BRASS)
		if i>0:
			var joint:=SphereMesh.new()
			joint.radius=r*1.42
			joint.height=joint.radius*2.
			joint.radial_segments=16
			joint.rings=8
			_add(self,joint,a,Basis.IDENTITY,BRASS)
			if i-1==mark:
				var indicator:=TorusMesh.new()
				indicator.inner_radius=r*1.9
				indicator.outer_radius=r*2.6
				_add(self,indicator,a,Basis.IDENTITY,Color("3fffc3"))
	var valve:=path[0].lerp(path[1],0.25 if path.size()==2 else 0.5)
	var along:=path[0].direction_to(path[1])
	var up:=Vector3.UP if absf(along.y)<0.95 else Vector3.BACK
	up=up.slide(along).normalized()
	var k:=clampf(r,0.034,0.12)
	_tube(self,valve-along*k*1.52,valve+along*k*1.52,k*1.58,BRASS)
	_tube(self,valve,valve+up*k*2.25,k,IRON)
	_tube(self,valve,valve+up*k*4.5,k*0.34,STEEL)
	var wheel:=Node3D.new()
	add_child(wheel)
	wheel.basis=Basis(Quaternion(Vector3.UP,up))
	var rim:=TorusMesh.new()
	rim.inner_radius=k*2.55
	rim.outer_radius=k*3.1
	_add(wheel,rim,Vector3.ZERO,Basis.IDENTITY,Color("dd4532"))
	for i in 3:
		var spoke:=Vector3.RIGHT.rotated(Vector3.UP,i*PI/3.)*2.8*k
		_tube(wheel,-spoke,spoke,0.18*k,RED,8)
	_tube(wheel,Vector3.DOWN*k*0.3,Vector3.UP*k*0.4,0.6*k,BRASS,8)
	var origin:=path[-2].lerp(path[-1],0.75 if path.size()==2 else 0.5)
	var direction:=path[-2].direction_to(path[-1])
	_tube(self,origin-direction*r*0.65,origin+direction*r*0.65,r*1.6,STEEL)
	branches[key]={"wheel":wheel,"valve":valve,"lift":up*k,"origin":origin,"leak":0.0}
	_state(branches[key],on,0.)

func _state(branch:Dictionary,on:bool,leak:float):
	branch.wheel.position=branch.valve+branch.lift*(4.5 if on else 2.85)
	branch.leak=leak if on else 0.

func refresh(lines:Array):
	for line in lines:
		var key:=Vector2i(line.boiler,line.engine)
		if branches.has(key):
			_state(branches[key],line.open,line.leak if line.broken else 0.)

# Короткий факел у повреждённой муфты. На паузе фаза неподвижна.
func jets(time:float,card:Mesh):
	if branches.is_empty(): return
	if vapor==null:
		vapor=MultiMeshInstance3D.new()
		add_child(vapor)
		vapor.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		vapor.multimesh=MultiMesh.new()
		vapor.multimesh.transform_format=MultiMesh.TRANSFORM_3D
		vapor.multimesh.use_custom_data=true
		vapor.multimesh.mesh=card
		vapor.multimesh.instance_count=branches.size()*16
	var count:=0
	for branch in branches.values():
		if branch.leak<=0.: continue
		var intensity:=sqrt(clampf(branch.leak/0.32,0.,1.))
		for i in 16:
			var t:=fposmod(time*2.2+i/16.,1.)
			var roll:=time*4.+t*9.
			var drift:=Vector3(cos(roll)*0.09,1.,sin(roll)*0.12)
			var pos:Vector3=branch.origin+drift*t*1.25*intensity
			var width:=0.08+0.69*t*intensity
			vapor.multimesh.set_instance_transform(count,Transform3D(Basis.IDENTITY.scaled(Vector3.ONE*width),pos))
			vapor.multimesh.set_instance_custom_data(count,Color(t,fposmod(roll*0.1,1.),intensity*(1.-t),1.))
			count+=1
	vapor.multimesh.visible_instance_count=count
