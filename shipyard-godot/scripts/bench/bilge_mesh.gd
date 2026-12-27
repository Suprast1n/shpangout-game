extends "res://scripts/bench/machine_mesh.gd"
## Всасывающая линия, сетчатый приёмник и паровой кран. Размеры в метрах.
const GREEN:=Color("278885")
var signature:Array=[]
var paths:Dictionary={}
var couplings:Dictionary={}
var wheels:Dictionary={}
var marker:MeshInstance3D

static func xyz(p:Array)->Vector3:
	return Vector3(p[0],p[1],p[2])*0.01

static func center(p:Dictionary)->Vector3:
	return xyz(p.at)+xyz(p.size)*0.5

static func pos(v:Vector3)->Vector3:
	return Vector3(v.x,v.z,-v.y)

func rebuild(blocks:Array,connections:Array,cut:Vector3i):
	var links:=connections.filter(func(l):return l.has("bilge"))
	if links.is_empty() and signature.is_empty(): return
	var parts:={}
	for b in blocks:
		if b.kind in ["pump","boiler"]: parts[int(b.id)]=b
	var data:=[links,parts,cut] if not links.is_empty() else []
	if data==signature:
		if marker: marker.hide()
		return
	signature=data.duplicate(true)
	paths.clear()
	couplings.clear()
	wheels.clear()
	marker=null
	for child in get_children():
		remove_child(child)
		child.queue_free()
	var built:={}
	for l in links:
		var a:Dictionary=parts.get(int(l.a),{})
		var b:Dictionary=parts.get(int(l.b),{})
		if a.is_empty() or b.is_empty(): continue
		var pump:=a if a.kind=="pump" else b
		var boiler:=a if a.kind=="boiler" else b
		if [pump,boiler].any(func(v):return v.at[0]>=cut.x or v.at[1]>=cut.y or v.at[2]>=cut.z): continue
		var pipe:Dictionary=l.bilge
		var m:Dictionary=pipe.get("manifold",{})
		var routes:=[pipe]
		var start:=pos(center(pump))
		if not m.is_empty():
			var joint:=pos(xyz(m.junction_cm))
			if m.junction_cm[0]>cut.x or m.junction_cm[1]>cut.y or m.junction_cm[2]>cut.z: continue
			if not built.has(joint):
				built[joint]=true
				_tube(self,joint-Vector3.UP*0.12,joint+Vector3.UP*0.12,0.18,IRON,24)
				for offset in [-0.12,0.1]:
					_tube(self,joint+Vector3.UP*offset,joint+Vector3.UP*(offset+0.025),0.20,BRASS,24)
			if start.distance_to(joint)>0.001:
				_tube(self,start,joint,pipe.diameter_mm*0.0005+0.005,GREEN)
			start=joint
			routes.append_array(m.get("branches",[]))
		for j in routes.size():
			var route:Dictionary=routes[j]
			if route.via_cm.any(func(v):return v[0]>cut.x or v[1]>cut.y or v[2]>cut.z): continue
			var path:=PackedVector3Array()
			for v in route.via_cm: path.append(pos(xyz(v)))
			var key:=Vector2i(pump.id,j)
			_suction(start,path,route.diameter_mm*0.0005+0.005)
			if not m.is_empty():
				var valve:=start.lerp(path[0],0.72)
				var top:=valve+Vector3.UP*0.19
				_tube(self,valve,top,0.028,BRASS)
				_wheel(key,top,m.open if j==0 else route.open,Color("3bc0ad"))
				path.append(start)
				couplings[key]={"radius":route.diameter_mm*0.0005+0.005}
			paths[key]=path
		_steam(pump,boiler,pipe.open)
	_finish()

func _suction(start:Vector3,path:PackedVector3Array,r:float):
	var last:=start
	var end:=path[-1]
	# Координата водозабора задаёт нижнюю кромку корзины.
	for i in path.size():
		var p:=path[i]
		if i==path.size()-1: p.y+=r*1.6
		if p.distance_to(last)>0.001:
			var dir:=last.direction_to(p)
			_tube(self,last,p,r,GREEN)
			_tube(self,p-dir*r*0.6,p+dir*r*0.6,r*1.18,BRASS)
			_tube(self,last-dir*r*0.35,last+dir*r*0.35,r*1.2,IRON)
		last=p
	var high:=end+Vector3.UP*r*2.35
	_tube(self,end,high,r*1.61,DARK,24)
	for i in 16:
		var offset:=Vector3.RIGHT.rotated(Vector3.UP,i*TAU/16.)*r*1.66
		_tube(self,end+offset,high+offset,r*0.081,STEEL,6)
	for p in [end,high-Vector3.UP*r*0.26]:
		_tube(self,p,p+Vector3.UP*r*0.26,r*1.8,BRASS,24)

func _steam(pump:Dictionary,boiler:Dictionary,on:bool):
	var origin:=pos(center(pump))
	# Вспомогательный паропровод от торца котла к головке насоса.
	var size:=xyz(boiler.size)
	var tap:=pos(center(boiler)+Vector3(-0.45*size.x,0.,0.17*size.z))
	var head:Vector3=origin+Vector3.UP*pump.size[2]*0.0045
	var corner:=Vector3(head.x,tap.y,head.z)
	var bend:=Vector3(head.x,head.y,tap.z)
	var last:=tap
	for p in [corner,bend,head]:
		if last.distance_to(p)>0.001:
			_tube(self,last,p,0.023,COPPER)
			var dir:=last.direction_to(p)
			_tube(self,p-dir*0.028,p+dir*0.028,0.036,BRASS)
		last=p
	var valve:=head+Vector3.UP*0.086
	_tube(self,head,valve,0.022,BRASS)
	_wheel(int(pump.id),valve,on,Color("d9492c"))

func _wheel(key,valve:Vector3,on:bool,color:Color):
	var wheel:=Node3D.new()
	add_child(wheel)
	var rim:=TorusMesh.new()
	rim.inner_radius=0.082
	rim.outer_radius=0.102
	_add(wheel,rim,Vector3.ZERO,Basis.IDENTITY,color)
	for i in 3:
		var spoke:=Vector3.RIGHT.rotated(Vector3.UP,i*PI/3.)*0.09
		_tube(wheel,-spoke,spoke,0.007,color,8)
	_tube(wheel,Vector3.DOWN*0.018,Vector3.UP*0.018,0.022,BRASS,8)
	wheel.position=valve
	wheels[key]={"node":wheel,"top":valve.y}
	set_open(key,on)

func set_open(id,on:bool):
	if wheels.has(id):
		var handle:Dictionary=wheels[id]
		handle.node.position.y=handle.top-(0. if on else 0.045)

func mark(pump:int,index:int,route:=0):
	var id:=Vector2i(pump,route)
	if not paths.has(id): return
	if not marker:
		marker=MeshInstance3D.new()
		var circle:=TorusMesh.new()
		circle.inner_radius=0.22
		circle.outer_radius=0.245
		var mat:=StandardMaterial3D.new()
		mat.shading_mode=BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.albedo_color=Color("74fcd6")
		circle.material=mat
		marker.mesh=circle
		add_child(marker)
	marker.position=paths[id][index]+Vector3.UP*0.025
	marker.show()

# Координаты муфты приходят от физики. Переключаем только кожух, трубы остаются на месте.
func set_damage(key:Vector2i,t:Dictionary):
	if not couplings.has(key): return
	var parts:Dictionary=couplings[key]
	if not parts.has("sleeve"):
		var path:PackedVector3Array=paths[key]
		var at:=pos(Vector3(t.joint[0],t.joint[1],t.joint[2]))
		var dir:=path[-1].direction_to(path[0])
		if path.size()>=4: dir=path[-4].direction_to(path[-3])
		if dir.length_squared()<0.5: return
		var r:float=parts.radius
		var fitting:=Node3D.new()
		add_child(fitting)
		fitting.position=at
		fitting.basis=Basis(Quaternion(Vector3.UP,dir))
		var axis:=Vector3.UP*r
		_tube(fitting,-axis,axis,r*1.12,Color("141c22"),24)
		for side in [-1.,1.]:
			_tube(fitting,axis*side*1.08,axis*side*1.36,r*1.43,BRASS,24)
			_tube(fitting,axis*side*0.15,axis*side*1.1,r*1.25,Color("904326"),24)
		var sleeve:=Node3D.new()
		fitting.add_child(sleeve)
		_tube(sleeve,-axis*1.1,axis*1.1,r*1.28,STEEL,24)
		for i in 8:
			var point:=Vector3.RIGHT.rotated(Vector3.UP,i*TAU/8.)*r*1.32
			_tube(fitting,point-axis*1.45,point+axis*1.45,r*0.075,IRON,6)
		parts.sleeve=sleeve
		_finish()
	parts.sleeve.visible=not t.damaged
