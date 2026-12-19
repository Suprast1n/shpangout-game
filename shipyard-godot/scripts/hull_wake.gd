extends RefCounted
## Декорация: отслеживает движение видимого корпуса, не посылая сил в ShipSim.
## Горизонтальные сечения на уровне моря описывают только смоченную часть.
const SAMPLE_TIME := 0.065
var rings: Array[PackedVector3Array] = []
var shader: ShaderMaterial
var previous := Vector3.ZERO
var velocity := Vector2.ZERO
var elapsed := 0.0
var age := 0.0
var strength := 0.0
var heading := Vector2.RIGHT


func setup(source: Array[PackedVector3Array], box: AABB, material: ShaderMaterial, pose: Transform3D) -> void:
	shader=material
	previous=pose.origin
	strength=0.0
	velocity=Vector2.ZERO
	elapsed=0.0
	age=0.0
	shader.set_shader_parameter("wake_strength",0.0)
	rings.clear()
	if source.is_empty():
		for x in [box.position.x,box.end.x]:
			rings.append(PackedVector3Array([
				Vector3(x,box.position.y,box.position.z),Vector3(x,box.end.y,box.position.z),
				Vector3(x,box.end.y,box.end.z),Vector3(x,box.position.y,box.end.z)]))
	else:
		var step := maxi(1,ceili(float(source.size())/64.0))
		for i in range(0,source.size()-1,step):
			rings.append(source[i])
		rings.append(source[-1])


func follow(pose: Transform3D, delta: float, enabled: bool, coast := INF, current := Vector2.ZERO) -> void:
	var position := pose.origin
	if not enabled or position.distance_to(previous)>90.0:
		previous=position
		elapsed=0.0
		velocity=Vector2.ZERO
		if strength>0.0:
			strength=0.0
			shader.set_shader_parameter("wake_strength",0.0)
		return
	elapsed+=delta
	age+=delta
	if elapsed < SAMPLE_TIME:
		return
	var movement := position-previous
	previous=position
	velocity=velocity.lerp(Vector2(movement.x,movement.z)/elapsed-current,1.0-exp(-8.5*elapsed))
	var speed := velocity.length()
	if strength<=0.0 and speed<=0.13:
		elapsed=0.0
		return
	if speed>0.13:
		heading=velocity/speed
	var side := heading.orthogonal()
	var footprint := waterline(pose,heading,coast)
	var active := footprint.size.x>0.12 and footprint.size.y>0.12
	var target := smoothstep(0.13,3.8,speed) if active else 0.0
	strength=move_toward(strength,target,elapsed*(2.9 if target>strength else 0.8)) if active else 0.0
	elapsed=0.0
	shader.set_shader_parameter("wake_strength",strength)
	if strength<=0.0:
		return
	var origin := heading*footprint.get_center().x+side*footprint.get_center().y
	shader.set_shader_parameter("wake_origin",origin)
	shader.set_shader_parameter("wake_heading",heading)
	shader.set_shader_parameter("wake_hull",footprint.size)
	shader.set_shader_parameter("wake_speed",minf(speed,18.0))
	shader.set_shader_parameter("wake_time",age)


func waterline(pose: Transform3D, direction: Vector2, coast: float) -> Rect2:
	var right := direction.orthogonal()
	var lo := Vector2(INF,INF)
	var hi := -lo
	for ring in rings:
		var before := pose*ring[-1]
		for local in ring:
			var after := pose*local
			if (before.y>0.0)!=(after.y>0.0):
				var meet := before.lerp(after,before.y/(before.y-after.y))
				if meet.x<=coast:
					var at := Vector2(meet.x,meet.z)
					var p := Vector2(at.dot(direction),at.dot(right))
					lo=lo.min(p)
					hi=hi.max(p)
			before=after
	return Rect2(lo,hi-lo) if lo.is_finite() else Rect2()
