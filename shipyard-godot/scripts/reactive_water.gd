extends RefCounted
## Локальная численная рябь от движения смоченных сечений. Это добавка к
## поверхности моря, не источник сил для Rust и не расчёт потока в трюме.
const SIDE := 64
const STEP := 1.0/24.0
const EDGE := 6
const ALIVE_LIMIT := 12.0

var spacing := 1.0
var origin := Vector2.ZERO
var _h := PackedFloat32Array()
var _old := PackedFloat32Array()
var _scratch := PackedFloat32Array()
var _image: Image
var _texture: ImageTexture
var _mat: ShaderMaterial
var _rings: Array[PackedVector3Array] = []
var _pose := Transform3D.IDENTITY
var _pending := 0.0
var _since_sample := 0.0
var _ratio := 0.0
var _loss := PackedFloat32Array()
var _quiet := ALIVE_LIMIT
var _initialized := false
var _coast := INF
var _peak := 0.0


func setup(mat: ShaderMaterial, rings: Array[PackedVector3Array], length_m: float) -> void:
	_mat=mat
	spacing=clampf(length_m/43.0,0.68,12.5)
	var c:=clampf(4.0*sqrt(spacing),3.0,12.0)
	_ratio=pow(c*STEP/spacing,2)
	var damping:=exp(-0.43*STEP)
	_loss.resize(SIDE*SIDE)
	for y in SIDE:
		for x in SIDE:
			var edge:=mini(mini(x,SIDE-1-x),mini(y,SIDE-1-y))
			_loss[y*SIDE+x]=damping if edge>=EDGE else damping*(0.62+0.38*float(edge)/EDGE)
	_h.resize(SIDE*SIDE)
	_old.resize(SIDE*SIDE)
	_scratch.resize(SIDE*SIDE)
	# Не обходим весь контур каждый кадр. Каждая из 13 станций даёт две
	# точки контакта, включая обе оконечности для переднего и заднего хода.
	_rings.clear()
	for i in mini(13,rings.size()):
		_rings.append(rings[roundi(float(i)*(rings.size()-1)/maxi(1,mini(13,rings.size())-1))])
	_mat.set_shader_parameter("reactive_cell",0.0)


func clear() -> void:
	_h.fill(0.0)
	_old.fill(0.0)
	_peak=0.0
	_pending=0.0
	_since_sample=0.0
	_quiet=ALIVE_LIMIT
	_mat.set_shader_parameter("reactive_cell",0.0)


func follow(pose: Transform3D, delta: float, enabled: bool, coast: float, current: Vector2) -> void:
	if not enabled:
		return # пауза оставляет воду в том же состоянии
	if not _initialized or pose.origin.distance_to(_pose.origin)>spacing*16.0:
		clear()
		_pose=pose
		origin=_center(pose.origin)
		_initialized=true
		return
	_pending=minf(_pending+delta,3.0*STEP)
	_since_sample+=delta
	if _pending+0.000001<STEP:
		return
	var steps:=mini(3,floori((_pending+0.000001)/STEP))
	var dt:=maxf(_since_sample,STEP)
	_since_sample=0.0
	_pending=maxf(0.0,_pending-steps*STEP)
	_coast=coast
	var shift:=Vector2(pose.origin.x,pose.origin.z)-origin-Vector2.ONE*0.5*spacing*(SIDE-1)
	if maxf(absf(shift.x),absf(shift.y))>spacing*5.0:
		_recenter(_center(pose.origin))
	# Hold the update-rate independent forcing constant across subticks.
	var motion:=pose.origin-_pose.origin
	var planar:=Vector2(motion.x,motion.z)/dt-current
	var moving:=planar.length_squared()>0.0144 or absf(motion.y)>0.045*dt or not pose.basis.is_equal_approx(_pose.basis)
	var sources:=_contacts(pose,_pose,dt,current) if moving else PackedVector4Array()
	if sources.is_empty() and _quiet>=ALIVE_LIMIT:
		_pose=pose
		return
	for i in steps:
		_step()
		for q in sources:
			# Гребень и впадина — отклонение поверхности, не узор пены.
			_deposit(Vector2(q.x,q.y),q.z)
	_quiet=0.0 if not sources.is_empty() else _quiet+steps*STEP
	_pose=pose
	if _quiet>=ALIVE_LIMIT:
		clear()
		return
	_publish()


func _center(p: Vector3) -> Vector2:
	return (Vector2(p.x,p.z)/spacing).round()*spacing-Vector2.ONE*(spacing*(SIDE/2))


func _recenter(next: Vector2) -> void:
	var shift:=Vector2i(((next-origin)/spacing).round())
	if shift==Vector2i.ZERO:
		return
	# Значения остаются в тех же мировых точках при движении окна.
	_shift(_h,shift)
	_shift(_old,shift)
	origin=next


func _shift(field: PackedFloat32Array, d: Vector2i) -> void:
	_scratch.fill(0.0)
	for y in range(maxi(0,-d.y),mini(SIDE,SIDE-d.y)):
		for x in range(maxi(0,-d.x),mini(SIDE,SIDE-d.x)):
			_scratch[y*SIDE+x]=field[(y+d.y)*SIDE+x+d.x]
	for i in field.size():
		field[i]=_scratch[i]


func _step() -> void:
	var peak:=0.0
	var last_x:=mini(SIDE-2,floori((_coast-origin.x)/spacing)) if is_finite(_coast) else SIDE-2
	for y in range(1,SIDE-1):
		var row:=y*SIDE
		for x in range(1,last_x+1):
			var i:=row+x
			var h:=_h[i]
			var lap:=_h[i-1]+_h[i+1]+_h[i-SIDE]+_h[i+SIDE]-4.0*h
			var loss:=_loss[i]
			var v:=clampf((h+(h-_old[i])*loss+_ratio*lap)*lerpf(loss,1.0,0.77),-1.6,1.6)
			_old[i]=v
			peak=maxf(peak,absf(v))
	var prior:=_h
	_h=_old
	_old=prior
	_peak=peak


func _contacts(pose: Transform3D, prior: Transform3D, dt: float, current: Vector2) -> PackedVector4Array:
	var result:=PackedVector4Array()
	var fore:=Vector2(pose.basis.x.x,pose.basis.x.z).normalized()
	if fore.length_squared()<0.5:
		return result
	var right:=fore.orthogonal()
	var prev:=PackedVector3Array()
	for ring in _rings:
		var wet:=_wet_span(ring,pose,right)
		if wet.is_empty():
			if not prev.is_empty():
				_edge_sources(result,prev[0],prev[1],fore,pose,prior,dt,current)
			prev=wet
			continue
		if prev.is_empty():
			_edge_sources(result,wet[0],wet[1],-fore,pose,prior,dt,current)
		else:
			_edge_sources(result,prev[0],wet[0],-right,pose,prior,dt,current)
			_edge_sources(result,prev[1],wet[1],right,pose,prior,dt,current)
		prev=wet
	if not prev.is_empty():
		_edge_sources(result,prev[0],prev[1],fore,pose,prior,dt,current)
	return result


func _wet_span(ring: PackedVector3Array, pose: Transform3D, right: Vector2) -> PackedVector3Array:
	if ring.is_empty():
		return PackedVector3Array()
	var left:=INF
	var starboard:=-INF
	var left_uv:=Vector3.ZERO
	var right_uv:=Vector3.ZERO
	var prev:=ring[-1]
	var a:=pose*prev
	for local in ring:
		var b:=pose*local
		if (a.y>0.0)!=(b.y>0.0):
			var t:=a.y/(a.y-b.y)
			var p:=a.lerp(b,t)
			var across:=right.dot(Vector2(p.x,p.z))
			if across<left:
				left=across
				left_uv=prev.lerp(local,t)
			if across>starboard:
				starboard=across
				right_uv=prev.lerp(local,t)
		a=b
		prev=local
	return PackedVector3Array([left_uv,right_uv]) if is_finite(left) else PackedVector3Array()


func _edge_sources(result: PackedVector4Array, a: Vector3, b: Vector3, outward: Vector2,
		pose: Transform3D, prior: Transform3D, dt: float, current: Vector2) -> void:
	var direction:=pose.basis*(b-a)
	var edge:=Vector2(direction.x,direction.z)
	var length:=edge.length()
	if length<0.015:
		return
	var normal:=edge.orthogonal()/length
	if normal.dot(outward)<0.0:
		normal=-normal
	var count:=2 if length>2.0*spacing else 1
	# Поток поперёк кромки, а не множитель по номеру шпангоута.
	# У отвесного транца действует вся его смоченная ширина; у острого носа
	# работающее ребро узкое, а нормали большинства участков направлены вбок.
	var forcing:=0.55*STEP*0.68/spacing*minf(1.7,length/spacing)/count
	for i in count:
		var local:=a.lerp(b,(i+0.5)/count)
		var hit:=pose*local
		var velocity:=(hit-prior*local)/dt
		var horizontal:=Vector2(velocity.x,velocity.z)-current
		var squeeze:=0.62*normal.dot(horizontal)-0.58*velocity.y
		var impulse:=clampf(squeeze,-3.3,4.4)*forcing
		if absf(impulse)<0.00018:
			continue
		var p:=Vector2(hit.x,hit.z)
		var near:=p+normal*spacing*0.55
		var far:=p+normal*spacing*2.35
		result.append(Vector4(near.x,near.y,impulse,0.0))
		result.append(Vector4(far.x,far.y,-impulse*0.70,0.0))


func _deposit(p: Vector2, height_increment: float) -> void:
	if p.x>=_coast:
		return
	var g:=(p-origin)/spacing
	var i:=Vector2i(g.floor())
	if i.x<EDGE or i.y<EDGE or i.x>=SIDE-EDGE-1 or i.y>=SIDE-EDGE-1:
		return
	var t:=g-Vector2(i)
	var n:=i.y*SIDE+i.x
	# Вносим разность двух временных слоёв (= скорость), не жёсткую высоту.
	_old[n]-=height_increment*(1.0-t.x)*(1.0-t.y)
	_old[n+1]-=height_increment*t.x*(1.0-t.y)
	_old[n+SIDE]-=height_increment*(1.0-t.x)*t.y
	_old[n+SIDE+1]-=height_increment*t.x*t.y


func _publish() -> void:
	if _peak<0.0004:
		_mat.set_shader_parameter("reactive_cell",0.0)
		return
	var bytes:=_h.to_byte_array()
	if _texture==null:
		_image=Image.create_from_data(SIDE,SIDE,false,Image.FORMAT_RF,bytes)
		_texture=ImageTexture.create_from_image(_image)
		_mat.set_shader_parameter("reactive_heightmap",_texture)
	else:
		_image.set_data(SIDE,SIDE,false,Image.FORMAT_RF,bytes)
		_texture.update(_image)
	_mat.set_shader_parameter("reactive_origin",origin)
	_mat.set_shader_parameter("reactive_cell",spacing)
