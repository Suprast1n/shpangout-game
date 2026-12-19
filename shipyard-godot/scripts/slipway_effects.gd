extends Node3D
## Только звук и декорации. Поза корпуса используется для чтения, не для расчёта физики.
const Sound := preload("res://scripts/launch_sound.gd")
const Foam := preload("res://shaders/launch_foam.gdshader")
const DROPLETS := 60
const WATER_Y := 0.0
var slide_audio := AudioStreamPlayer.new()
var splash_audio := AudioStreamPlayer.new()
var contact_count := 0
var contact_point := Vector3.ZERO
var contact_probe := Vector3.ZERO
var foam := MeshInstance3D.new()
var spray := MultiMeshInstance3D.new()
var age := 0.0
var lifetime := 4.0
var _spray_seconds := 1.2
var _coast := 0.0
var _length := 0.0
var _beam := 0.0
var _probes := PackedVector3Array()
var _foam_mat := ShaderMaterial.new()
var _spray_origins := PackedVector3Array()
var _spray_velocities := PackedVector3Array()
var _spray_sizes := PackedFloat32Array()


func setup(bounds: AABB, frames: Array, coast: float) -> void:
	_coast=coast
	_length=bounds.size.x
	_beam=bounds.size.z
	lifetime=clampf(3.3+_length*0.009,3.3,5.7)
	_spray_seconds=clampf(0.75+_beam*0.03,0.85,1.8)
	for frame in frames:
		# Вращение при спуске вокруг Z: нижняя точка сечения задаёт момент
		# касания, а у кормы она может быть выше киля на миделе.
		var lowest := Vector3(float(frame.station),INF,0.0)
		for p in frame.section:
			if p.y<lowest.y or (is_equal_approx(p.y,lowest.y) and absf(p.x)<absf(lowest.z)):
				lowest.y=p.y
				lowest.z=-p.x
		if is_finite(lowest.y):
			_probes.append(lowest)
	if _probes.is_empty():
		# У блочного корпуса нет теоретического чертежа.
		_probes.append(Vector3(bounds.position.x,bounds.position.y,bounds.get_center().z))

	slide_audio.name="TimberSlide"
	slide_audio.max_polyphony=1
	add_child(slide_audio)
	splash_audio.name="SternSplash"
	splash_audio.max_polyphony=1
	add_child(splash_audio)

	var plane := PlaneMesh.new()
	plane.size=Vector2(clampf(_beam*2.7,7.5,83.0),clampf(_beam*2.3,6.0,68.0))
	foam.name="SurfaceFoam"
	foam.mesh=plane
	_foam_mat.shader=Foam
	_foam_mat.set_shader_parameter("water_edge",_coast)
	foam.material_override=_foam_mat
	foam.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(foam)
	foam.hide()

	var drops := MultiMesh.new()
	drops.transform_format=MultiMesh.TRANSFORM_3D
	var gem := SphereMesh.new()
	gem.radial_segments=6
	gem.rings=3
	drops.mesh=gem
	drops.instance_count=DROPLETS
	spray.name="SternSpray"
	spray.multimesh=drops
	var spray_material := StandardMaterial3D.new()
	spray_material.albedo_color=Color("#b7dbdd")
	spray_material.roughness=0.36
	spray.material_override=spray_material
	spray.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(spray)
	spray.hide()
	set_process(false)


func start() -> void:
	slide_audio.stream=Sound.slide()
	# Гул набирается вместе с движением корпуса, без щелчка при старте.
	slide_audio.volume_db=-60.0
	slide_audio.pitch_scale=1.04 if _length<35.0 else 0.90
	slide_audio.play()


func observe(previous: Transform3D, current: Transform3D, fraction: float) -> void:
	if slide_audio.playing:
		var gain := smoothstep(0.0,0.19,fraction)*(1.0-smoothstep(0.66,1.0,fraction))
		if contact_count>0:
			gain*=1.0-0.76*smoothstep(0.0,0.65,age)
		slide_audio.volume_db=lerpf(-60.0,-11.5,gain)
	if contact_count>0:
		return
	var earliest := INF
	var hit := Vector3.ZERO
	for local in _probes:
		var before := previous*local
		var after := current*local
		if after.x>_coast or after.y>WATER_Y:
			continue
		var y_entry := (before.y-WATER_Y)/(before.y-after.y) if before.y>WATER_Y else 0.0
		var x_entry := (before.x-_coast)/(before.x-after.x) if before.x>_coast else 0.0
		var entry := maxf(y_entry,x_entry)
		if entry<earliest:
			earliest=entry
			hit=before.lerp(after,entry)
			contact_probe=local
	if is_finite(earliest):
		_impact(Vector3(hit.x,WATER_Y,hit.z))


func _impact(hit: Vector3) -> void:
	contact_point=hit
	contact_count+=1
	age=0.0
	foam.position=hit+Vector3.UP*0.115
	_foam_mat.set_shader_parameter("age",0.0)
	foam.show()
	spray.position=hit
	spray.show()
	_spray_origins.clear()
	_spray_velocities.clear()
	_spray_sizes.clear()
	var rng := RandomNumberGenerator.new()
	rng.seed=31051911
	var spread := clampf(_beam*0.43,1.2,12.5)
	var lift := clampf(2.4+_beam*0.24,2.4,8.5)
	for i in DROPLETS:
		var side := -1.0 if i%2==0 else 1.0
		_spray_origins.append(Vector3(rng.randf_range(-0.2,0.18)*spread,0.10,side*spread*rng.randf_range(0.06,0.47)))
		_spray_velocities.append(Vector3(-spread*rng.randf_range(0.08,0.58),
			lift*rng.randf_range(0.40,1.0),side*spread*rng.randf_range(0.46,0.94)))
		_spray_sizes.append(rng.randf_range(0.09,0.20)*clampf(_beam*0.13,0.66,2.6))
	_update_spray()
	splash_audio.stream=Sound.splash()
	splash_audio.pitch_scale=1.05 if _length<35.0 else 0.93
	splash_audio.volume_db=-6.5 if _length>=35.0 else -12.0
	splash_audio.play()
	set_process(true)


func _process(delta: float) -> void:
	age=minf(age+delta,lifetime)
	_foam_mat.set_shader_parameter("age",age/lifetime)
	if age<_spray_seconds:
		_update_spray()
	else:
		spray.hide()
	if age>=lifetime:
		foam.hide()
		set_process(false)


func _update_spray() -> void:
	for i in DROPLETS:
		var p := _spray_origins[i]+_spray_velocities[i]*age+Vector3.DOWN*4.9*age*age
		var size := _spray_sizes[i]*(1.0-smoothstep(0.35,1.0,age/_spray_seconds))
		if p.y<0.05 or p.x+contact_point.x>_coast:
			size=0.0
		spray.multimesh.set_instance_transform(i,Transform3D(Basis.from_scale(Vector3(size,size*1.65,size)),p))


func stop(skipped: bool) -> void:
	slide_audio.stop()
	if skipped:
		splash_audio.stop()
		foam.hide()
		spray.hide()
		set_process(false)
