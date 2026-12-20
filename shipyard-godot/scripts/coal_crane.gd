extends Node3D
## Кран Угольной гавани. Анимация следует времени симуляции; груз и
## выплата меняются одной штатной командой только после успешного переноса.
signal finished(ok: bool, message: String)

const RAIL_LIMIT := 150.0
const OUTREACH := 57.0
const GANTRY_TOP := 28.0
const HIGH := 22.0
const LEGS := ["Подвести кран","Опустить захват","Поднять груз","Перенести груз","Опустить груз"]
const IRON := "#505553"
const TRUSS := "#665645"
const CABLE := "#343638"

var gantry := Node3D.new()
var trolley := Node3D.new()
var hook := Node3D.new()
var cable := MeshInstance3D.new()
var bundle := Node3D.new()
var steel := Node3D.new()
var coal := Node3D.new()
var _materials := {}
var _clock: Node3D
var _target: Callable
var _permit: Callable
var _commit: Callable
var _incoming := false
var _phase := -1
var _start := 0.0
var _duration := 0.0
var _prior := Vector3.ZERO
var _end := Vector3.ZERO
var _at := Vector3.ZERO
var _yaw := 0.0
var _last_check := 0.0
var _last_frame := -1.0
var _retreat := false
var _land := Vector3.ZERO
var _cargo_height := 1.1


func build(point: Vector2) -> void:
	position=Vector3(point.x,0.0,point.y)
	for z in [2.4,17.4]:
		_box(self,Vector3(0.,3.64,z),Vector3(322.,0.35,1.65),"#777770")
		_box(self,Vector3(0.,3.96,z),Vector3(320.,0.30,0.20),"#343a3b")
	add_child(gantry)
	gantry.name="TravellingGantry"
	for x in [-3.7,3.7]:
		for z in [2.4,17.4]:
			_beam(gantry,Vector3(x,4.7,z),Vector3(x*0.68,27.8,z),0.92,IRON)
			_box(gantry,Vector3(x,5.1,z),Vector3(3.2,1.7,1.9),IRON)
			for offset in [-1.0,1.0]:
				var wheel:=CylinderMesh.new()
				wheel.height=0.48
				wheel.top_radius=0.65
				wheel.bottom_radius=0.65
				wheel.radial_segments=12
				var n:=_part(gantry,wheel,Vector3(x+offset,4.76,z),CABLE)
				n.rotation.x=PI/2.0
		_beam(gantry,Vector3(x,9.0,2.4),Vector3(x*0.68,26.8,17.4),0.42,TRUSS)
		_beam(gantry,Vector3(x,9.0,17.4),Vector3(x*0.68,26.8,2.4),0.42,TRUSS)
	for end in [2.4,17.4]:
		_beam(gantry,Vector3(-3.7,10.,end),Vector3(2.5,26.0,end),0.37,TRUSS)
		_beam(gantry,Vector3(3.7,10.,end),Vector3(-2.5,26.0,end),0.37,TRUSS)
	for x in [-2.5,2.5]:
		for y in [28.0,32.0]:
			_box(gantry,Vector3(x,y,-19.5),Vector3(0.52,0.62,79.),IRON)
		for j in 10:
			var z: float=19.-j*7.8
			_beam(gantry,Vector3(x,28.,z),Vector3(x,32.,z),0.30,TRUSS)
			_beam(gantry,Vector3(x,28.,z),Vector3(x,32.,z-7.8),0.33,TRUSS)
			_beam(gantry,Vector3(-2.5,32.,z),Vector3(2.5,32.,z-7.8),0.22,TRUSS)
	_box(gantry,Vector3(0.,30.,18.),Vector3(5.2,3.4,4.0),IRON)
	_box(gantry,Vector3(3.85,24.8,3.0),Vector3(2.3,2.2,3.2),"#6c4a31")
	_box(gantry,Vector3(3.85,25.25,1.37),Vector3(1.65,0.82,0.07),"#8aa5a9")
	_box(gantry,Vector3(5.02,25.25,2.8),Vector3(0.07,0.82,2.0),"#798e95")
	gantry.add_child(trolley)
	trolley.name="HoistTrolley"
	_box(trolley,Vector3(0.,0.15,0.),Vector3(4.5,0.85,1.85),"#936b42")
	_box(trolley,Vector3(0.,-0.58,0.),Vector3(2.6,0.8,1.4),IRON)
	add_child(cable)
	var line:=CylinderMesh.new()
	line.height=1.0
	line.top_radius=0.065
	line.bottom_radius=0.065
	line.radial_segments=8
	cable.mesh=line
	cable.material_override=_material(CABLE)
	cable.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(hook)
	hook.name="CraneHook"
	_box(hook,Vector3(0.,0.58,0.),Vector3(0.70,0.53,0.54),"#b89450")
	_box(hook,Vector3(0.14,0.04,0.),Vector3(0.15,0.65,0.16),CABLE)
	_box(hook,Vector3(-0.02,-0.25,0.),Vector3(0.47,0.13,0.16),CABLE)
	_box(hook,Vector3(-0.23,-0.17,0.),Vector3(0.12,0.28,0.16),CABLE)
	add_child(bundle)
	bundle.name="SuspendedCargo"
	bundle.add_child(steel)
	bundle.add_child(coal)
	for j in 6:
		_box(steel,Vector3(0.,(j-2.5)*0.12,0.),Vector3(2.17,0.098,1.40),
			"#5b7277" if j%2==0 else "#42575b")
	for x in [-0.73,0.73]:
		_box(steel,Vector3(x,0.02,0.0),Vector3(0.14,0.77,1.48),"#775539")
	_box(coal,Vector3(0.,-0.03,0.),Vector3(2.12,1.10,1.39),"#594b3d")
	_box(coal,Vector3(0.,0.57,0.),Vector3(1.93,0.14,1.20),"#2b2a25")
	for x in [-0.83,0.83]:
		_box(coal,Vector3(x,0.0,0.),Vector3(0.16,1.17,1.48),"#674d32")
	for cargo in [steel,coal]:
		for x in [-0.73,0.73]:
			_beam(cargo,Vector3(x,0.44,0.),Vector3(0.,1.02,0.),0.07,CABLE)
	bundle.hide()
	_pose(Vector3(0.,HIGH,14.),false)


func _material(hex: String) -> StandardMaterial3D:
	if not _materials.has(hex):
		var mat:=StandardMaterial3D.new()
		mat.albedo_color=Color(hex)
		mat.roughness=0.84
		mat.metallic=0.23
		_materials[hex]=mat
	return _materials[hex]


func _part(parent: Node3D,mesh: Mesh,p: Vector3,hex: String) -> MeshInstance3D:
	var node:=MeshInstance3D.new()
	node.mesh=mesh
	node.material_override=_material(hex)
	parent.add_child(node)
	node.position=p
	return node


func _box(parent: Node3D,p: Vector3,dimensions: Vector3,hex: String) -> MeshInstance3D:
	var mesh:=BoxMesh.new()
	mesh.size=dimensions
	return _part(parent,mesh,p,hex)


func _beam(parent: Node3D,a: Vector3,b: Vector3,width: float,hex: String) -> void:
	var delta:=b-a
	var n:=_box(parent,(a+b)*0.5,Vector3(width,delta.length()+width*0.2,width),hex)
	n.basis=Basis(Quaternion(Vector3.UP,delta.normalized()))


func ready_for_job() -> bool:
	return _phase<0


func busy() -> bool:
	return _phase>=0 and not _retreat


func can_reach(world_hatch: Vector3) -> bool:
	var p:=to_local(world_hatch)
	return absf(p.x)<=RAIL_LIMIT and p.z>=-OUTREACH and p.z<=0.0 and p.y<17.0 and p.y>=-5.0


func start(vessel: Node3D,target: Callable,allowed: Callable,commit: Callable,
		incoming: bool,hatch_size: Vector2) -> bool:
	if _phase>=0 or not allowed.call():
		return false
	var p: Vector3=target.call()
	if not can_reach(p):
		return false
	_clock=vessel
	_target=target
	_permit=allowed
	_commit=commit
	_incoming=incoming
	coal.visible=incoming
	steel.visible=not incoming
	var scale_fit:=minf(1.0,minf(hatch_size.x/2.7,hatch_size.y/1.82))
	if scale_fit<0.35:
		return false
	bundle.scale=Vector3.ONE*scale_fit
	_cargo_height=1.03*scale_fit
	var hatch:=to_local(p)
	_land=Vector3(hatch.x,5.14,14.)
	_last_check=-1.0
	_move_to(0,_source(true),6.2)
	_last_frame=_start
	_pose(_at,false)
	return true


func cancel() -> void:
	if busy():
		_abort("Подъём отменён. Груз остался на месте.")


func status() -> String:
	if not busy():
		return ""
	var elapsed:=float(_clock.simulation_time())-_start
	return "Кран: %s (%d/5 · %d%%)"%[LEGS[_phase],_phase+1,clampi(roundi(100.*elapsed/_duration),0,100)]


func _source(high: bool) -> Vector3:
	return _endpoint(not _incoming,high)


func _destination(high: bool) -> Vector3:
	return _endpoint(_incoming,high)


func _endpoint(onboard: bool,high: bool) -> Vector3:
	var p:=to_local(_target.call()) if onboard else _land
	if high:
		p.y=HIGH
	return p


func _move_to(phase: int,goal: Vector3,speed: float) -> void:
	_phase=phase
	_prior=_at
	_end=goal
	_start=float(_clock.simulation_time())
	_duration=maxf(0.50,_prior.distance_to(goal)/speed)


func _process(_delta: float) -> void:
	if _phase<0 or not is_instance_valid(_clock):
		return
	var now:=float(_clock.simulation_time())
	if now<=_last_frame:
		return
	_last_frame=now
	if _retreat:
		var ratio:=clampf((now-_start)/_duration,0.,1.)
		_pose(_prior.lerp(_end,smoothstep(0.,1.,ratio)),false)
		if ratio>=1.0:
			_phase=-1
			_retreat=false
		return
	if now-_last_check>0.15:
		_last_check=now
		if not _permit.call() or not can_reach(_target.call()):
			_abort("Подъём прерван: люк закрыт или судно отошло.")
			return
	var ratio:=clampf((now-_start)/_duration,0.,1.)
	# Горизонтальные координаты люка обновляются вместе с покачиванием корпуса.
	var live:=_source(_phase!=1) if _phase<=2 else _destination(_phase==3)
	var blended:=_end.lerp(live,ratio)
	_yaw=lerp_angle(_yaw,_clock.global_rotation.y if _phase in [1,2,3,4] else 0.,0.13)
	_pose(_prior.lerp(blended,smoothstep(0.,1.,ratio)),_phase>=2)
	if ratio<1.0:
		return
	match _phase:
		0: _move_to(1,_source(false),6.4)
		1: _move_to(2,_source(true),6.4)
		2: _move_to(3,_destination(true),7.2)
		3: _move_to(4,_destination(false),6.4)
		4:
			var accepted: bool=_permit.call() and can_reach(_target.call()) and _commit.call()
			bundle.hide()
			_retreat=true
			_move_to(5,Vector3(_at.x,HIGH,_at.z),6.7)
			finished.emit(accepted,"" if accepted else "Операция не принята. Груз остался на месте.")


func _abort(message: String) -> void:
	# Пока команда не принята, масса и деньги остаются нетронутыми.
	bundle.hide()
	_retreat=true
	_move_to(5,Vector3(_at.x,HIGH,_at.z),6.7)
	finished.emit(false,message)


func _pose(load_center: Vector3,carrying: bool) -> void:
	_at=load_center
	gantry.position.x=load_center.x
	trolley.position=Vector3(0.,GANTRY_TOP,load_center.z)
	hook.position=load_center+Vector3.UP*_cargo_height
	var top:=GANTRY_TOP-0.8
	var end:=hook.position.y+0.65
	cable.position=Vector3(load_center.x,(top+end)*0.5,load_center.z)
	cable.scale=Vector3(1.,maxf(0.03,top-end),1.)
	bundle.position=load_center
	bundle.rotation.y=_yaw
	bundle.visible=carrying
