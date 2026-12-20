extends Node3D
## Световая проба в масштабе игрока; не меняет проект судна или физику рейса.
const Motion := preload("res://scripts/walk_motion.gd")
const Arm := preload("res://scripts/player_sleeves.gd")
const WoodShader := preload("res://shaders/promenade_wood.gdshader")
const GlassShader := preload("res://shaders/promenade_glass.gdshader")
const LENGTH := 27.0
const WIDTH := 5.30
const ROOF := 2.79
const THRESHOLD := 12.0
const EYE := 1.65
const LIGHT := Color("#e3d6bd")
const WALL := Color("#9a9d8e")
const STEEL := Color("#626360")
const TEAK := Color("#633c24")
const MAHOGANY := Color("#4c2b21")
const BRASS := Color("#a1874c")

var actor := CharacterBody3D.new()
var view := Camera3D.new()
var sun := DirectionalLight3D.new()
var weather := WorldEnvironment.new()
var gallery_glass := Node3D.new()
var outer_glass := ShaderMaterial.new()
var etched_glass := ShaderMaterial.new()
var _mat := {}
var _motion := Motion.new()
var _arm := Arm.new()
var _yaw := -PI/2.0
var _pitch := 0.0
var _label := Label.new()
var _heading := Label.new()
var _cloudy := false
var _leaving := false
var _sea_mat: ShaderMaterial
var _sky: ProceduralSkyMaterial
var _sky_fill: Array[OmniLight3D] = []
var _colliders := StaticBody3D.new()


func _ready() -> void:
	_colliders.name="WalkableEnvelope"
	add_child(_colliders)
	add_child(gallery_glass)
	gallery_glass.name="GlazedOuterGallery"
	outer_glass.shader=GlassShader
	etched_glass.shader=GlassShader
	etched_glass.set_shader_parameter("etched",1.0)
	_build_shell()
	_build_gallery()
	_build_bulkhead()
	_build_details()
	_build_environment()
	_build_walker()
	_build_hud()
	_sync_weather()
	Input.mouse_mode=Input.MOUSE_MODE_CAPTURED


func _exit_tree() -> void:
	Input.mouse_mode=Input.MOUSE_MODE_VISIBLE


func _material(color: Color, rough := 0.74, metal := 0.0) -> StandardMaterial3D:
	var key: String=color.to_html()+str(rough)+":"+str(metal)
	if not _mat.has(key):
		var m:=StandardMaterial3D.new()
		m.albedo_color=color
		m.roughness=rough
		m.metallic=metal
		_mat[key]=m
	return _mat[key]


func _piece(parent: Node3D,shape: Mesh,p: Vector3,material: Material) -> MeshInstance3D:
	var n:=MeshInstance3D.new()
	n.mesh=shape
	n.material_override=material
	n.position=p
	parent.add_child(n)
	return n


func _box(p: Vector3,dimensions: Vector3,material: Material,parent: Node3D = null,
		blocking := false) -> MeshInstance3D:
	var mesh:=BoxMesh.new()
	mesh.size=dimensions
	var n:=_piece(self if parent==null else parent,mesh,p,material)
	if blocking:
		_block(n.position,dimensions)
	return n


func _block(p: Vector3,dimensions: Vector3) -> void:
	var shape:=BoxShape3D.new()
	shape.size=dimensions
	var hit:=CollisionShape3D.new()
	hit.shape=shape
	hit.position=p
	_colliders.add_child(hit)


func _pane(parent: Node3D,x: float,z: float,y: float,w: float,h: float,etched: bool) -> void:
	var mesh:=QuadMesh.new()
	mesh.size=Vector2(w,h)
	var n:=_piece(parent,mesh,Vector3(x,y,z),etched_glass if etched else outer_glass)
	n.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF


func _build_shell() -> void:
	var wood:=ShaderMaterial.new()
	wood.shader=WoodShader
	var floor_mesh:=PlaneMesh.new()
	floor_mesh.size=Vector2(LENGTH,WIDTH)
	_piece(self,floor_mesh,Vector3(LENGTH*0.5,0.,WIDTH*0.5),wood)
	_block(Vector3(LENGTH*0.5,-0.17,WIDTH*0.5),Vector3(LENGTH,0.34,WIDTH))
	_box(Vector3(LENGTH*0.5,-0.27,WIDTH+0.01),Vector3(LENGTH,0.61,0.30),_material(LIGHT))
	_box(Vector3(LENGTH*0.5,-3.15,WIDTH-0.10),Vector3(LENGTH+4.0,5.75,0.38),_material(Color("#243640")))
	_box(Vector3(LENGTH*0.5,ROOF+0.13,WIDTH*0.5),Vector3(LENGTH,0.26,WIDTH+0.16),_material(LIGHT))
	_block(Vector3(LENGTH*0.5,ROOF+0.11,WIDTH*0.5),Vector3(LENGTH,0.24,WIDTH))
	for i in 12:
		var x: float=1.1+2.25*i
		_box(Vector3(x,ROOF-0.14,WIDTH*0.5),Vector3(0.12,0.23,WIDTH),_material(LIGHT))
		_box(Vector3(x,ROOF-0.25,0.23),Vector3(0.36,0.055,0.46),_material(STEEL))
	_box(Vector3(LENGTH*0.5,ROOF-0.15,0.28),Vector3(LENGTH,0.07,0.062),_material(STEEL))
	for x in [0.0,LENGTH]:
		_box(Vector3(x,1.39,WIDTH*0.5),Vector3(0.18,2.77,WIDTH),_material(WALL),self,true)
		var door:=_box(Vector3(x+(0.10 if x==0.0 else -0.10),1.01,2.5),Vector3(0.07,2.02,0.94),_material(LIGHT))
		_box(door.position+Vector3(0.06 if x==0.0 else -0.06,0.02,0.32),
			Vector3(0.10,0.085,0.12),_material(BRASS,0.32,0.72))


func _build_gallery() -> void:
	var paint:=_material(LIGHT,0.60)
	var frame:=_material(_dark_trim(),0.53,0.12)
	_box(Vector3(THRESHOLD*0.5,0.43,WIDTH),Vector3(THRESHOLD,0.86,0.19),paint)
	_box(Vector3(THRESHOLD*0.5,2.65,WIDTH),Vector3(THRESHOLD,0.26,0.19),paint)
	for i in 6:
		var x: float=(i+0.5)*2.0
		_pane(gallery_glass,x,WIDTH,1.68,1.88,1.63,false)
		_box(Vector3(x,1.67,WIDTH),Vector3(1.88,0.049,0.075),frame)
		_box(Vector3(x,0.865,WIDTH),Vector3(1.88,0.083,0.12),frame)
		_box(Vector3(x,2.49,WIDTH),Vector3(1.88,0.084,0.12),frame)
	for i in 7:
		_box(Vector3(i*2.0,1.65,WIDTH),Vector3(0.16,1.78,0.17),paint)
	for x in [12.0,14.45,16.9,19.35,21.8,24.25,26.8]:
		_box(Vector3(x,1.88,WIDTH),Vector3(0.14,1.82,0.16),paint)
	for y in [0.34,0.69]:
		_box(Vector3((LENGTH+THRESHOLD)*0.5,y,WIDTH),Vector3(LENGTH-THRESHOLD,0.038,0.039),
			_material(STEEL,0.58,0.45))
	_box(Vector3((LENGTH+THRESHOLD)*0.5,1.03,WIDTH),Vector3(LENGTH-THRESHOLD,0.09,0.135),
		_material(TEAK,0.42))
	_block(Vector3(LENGTH*0.5,1.27,WIDTH),Vector3(LENGTH,2.64,0.14))
	var seam:=_material(BRASS,0.49,0.45)
	_box(Vector3(THRESHOLD,0.012,WIDTH*0.5),Vector3(0.048,0.022,WIDTH),seam)


func _dark_trim() -> Color:
	return Color("#596561")


func _build_bulkhead() -> void:
	var white:=_material(WALL,0.77)
	var enamel:=_material(LIGHT,0.53)
	var dark_wood:=_material(MAHOGANY,0.37)
	var z: float=0.0
	_box(Vector3(LENGTH*0.5,0.42,z),Vector3(LENGTH,0.84,0.17),white)
	_box(Vector3(LENGTH*0.5,2.48,z),Vector3(LENGTH,0.60,0.17),white)
	_box(Vector3(LENGTH*0.5,0.10,0.13),Vector3(LENGTH,0.18,0.135),dark_wood)
	_box(Vector3(LENGTH*0.5,0.90,-0.78),Vector3(LENGTH,1.77,0.13),dark_wood)
	_box(Vector3(LENGTH*0.5,2.19,-0.78),Vector3(LENGTH,0.80,0.13),_material(Color("#675343")))
	var start:=0.0
	for x: float in [2.4,6.65,10.9,15.2,19.8,24.07]:
		var edge:=x-0.40
		_box(Vector3((start+edge)*0.5,1.51,z),Vector3(edge-start,1.38,0.17),white)
		_pane(self,x,0.048,1.46,0.76,1.19,true)
		for side in [-1,1]:
			_box(Vector3(x+float(side)*0.42,1.46,0.094),Vector3(0.108,1.33,0.08),dark_wood)
		for y in [0.84,1.47,2.075]:
			_box(Vector3(x,y,0.095),Vector3(0.82,0.065,0.07),dark_wood)
		_box(Vector3(x,0.80,0.14),Vector3(0.99,0.068,0.22),enamel)
		_box(Vector3(x-0.06,1.68,-0.50),Vector3(0.17,0.40,0.09),_material(Color("#b99562"),0.54,0.24))
		start=x+0.40
	_box(Vector3((start+LENGTH)*0.5,1.51,z),Vector3(LENGTH-start,1.38,0.17),white)
	_block(Vector3(LENGTH*0.5,1.45,0.),Vector3(LENGTH,2.9,0.17))


func _build_details() -> void:
	var lamps:=_material(Color("#ffdfae"),0.42)
	lamps.emission_enabled=true
	lamps.emission=Color("#ffe3c3")
	lamps.emission_energy_multiplier=0.37
	for x: float in [2.2,6.6,11.0,15.4,19.8,24.2]:
		var at:=Vector3(x,ROOF-0.15,0.95)
		var cup:=CylinderMesh.new()
		cup.height=0.088
		cup.top_radius=0.145
		cup.bottom_radius=0.129
		cup.radial_segments=18
		_piece(self,cup,at,_material(BRASS,0.38,0.58))
		var bulb:=SphereMesh.new()
		bulb.radius=0.105
		bulb.height=0.085
		bulb.radial_segments=14
		bulb.rings=7
		_piece(self,bulb,at-Vector3.UP*0.06,lamps)
	for k in 6:
		_chair(1.95+k*1.17,0.79+0.045*sin(float(k)),0.14 if k%2==0 else -0.06)
	for k in 6:
		_chair(14.25+k*1.19,0.78,-0.08 if k%2==0 else 0.05)
	for n in [8.8,21.6]:
		var fire:=_material(Color("#95724b"),0.48)
		_box(Vector3(n,1.75,0.16),Vector3(0.37,0.65,0.20),fire)
		_box(Vector3(n,1.78,0.274),Vector3(0.29,0.49,0.036),_material(Color("#714a39")))
	# Табличка на уровне палубы, а не навигационный маркер.
	var sign:=Label3D.new()
	sign.text="PROMENADE  •  A"
	sign.font_size=42
	sign.pixel_size=0.0040
	sign.modulate=Color("#e4d1a1")
	sign.outline_size=4
	sign.position=Vector3(11.57,2.48,0.16)
	add_child(sign)


func _chair(x: float,z: float,turn: float) -> void:
	var chair:=Node3D.new()
	add_child(chair)
	chair.position=Vector3(x,0.,z)
	chair.rotation.y=turn
	var varnish:=_material(TEAK,0.56)
	var light_wood:=_material(Color("#855a36"),0.62)
	for side in [-1,1]:
		var arm_x:=float(side)*0.25
		var leg:=_box(Vector3(arm_x,0.24,0.06),Vector3(0.046,0.51,0.052),varnish,chair)
		leg.rotation.x=0.50
		leg=_box(Vector3(arm_x,0.27,0.07),Vector3(0.046,0.59,0.049),varnish,chair)
		leg.rotation.x=-0.59
		var stem:=_box(Vector3(arm_x,0.69,-0.125),Vector3(0.045,0.64,0.057),varnish,chair)
		stem.rotation.x=0.30
		_box(Vector3(arm_x,0.57,0.08),Vector3(0.048,0.041,0.48),light_wood,chair)
	for row in 5:
		var back:=_box(Vector3(0.,0.575+row*0.085,-0.099-row*0.026),Vector3(0.47,0.057,0.023),
			light_wood,chair)
		back.rotation.x=0.30
	for row in 7:
		_box(Vector3(0.,0.43,0.044+row*0.063),Vector3(0.48,0.029,0.043),light_wood,chair)
	_block(Vector3(x,0.50,z+0.10),Vector3(0.58,1.06,0.98))


func _build_environment() -> void:
	var env:=Environment.new()
	_sky=ProceduralSkyMaterial.new()
	var sky:=Sky.new()
	sky.sky_material=_sky
	env.background_mode=Environment.BG_SKY
	env.sky=sky
	env.ambient_light_source=Environment.AMBIENT_SOURCE_COLOR
	env.tonemap_mode=Environment.TONE_MAPPER_FILMIC
	weather.environment=env
	add_child(weather)
	add_child(sun)
	var reflection:=ReflectionProbe.new()
	reflection.name="GallerySpecular"
	reflection.position=Vector3(8.7,1.43,2.58)
	reflection.size=Vector3(16.7,3.8,7.3)
	reflection.box_projection=true
	reflection.intensity=0.49
	reflection.max_distance=38.0
	reflection.update_mode=ReflectionProbe.UPDATE_ONCE
	add_child(reflection)
	# Рассеянный свет неба и воды, отражённый внутрь под крышу.
	for x in [2.4,7.3,12.2,17.1,22.0,26.5]:
		var fill:=OmniLight3D.new()
		fill.position=Vector3(x,1.18,3.8)
		fill.omni_range=6.4
		fill.omni_attenuation=1.38
		fill.light_specular=0.16
		fill.shadow_enabled=false
		add_child(fill)
		_sky_fill.append(fill)
	sun.name="SunAcrossDeck"
	sun.shadow_enabled=true
	sun.directional_shadow_max_distance=58.
	sun.shadow_bias=0.055
	sun.shadow_normal_bias=0.46
	sun.position=Vector3(-11.,13.,22.)
	sun.look_at(Vector3(0.,0.,0.))
	var ocean:=PlaneMesh.new()
	ocean.size=Vector2(4900.,4900.)
	var sea_mesh:=_piece(self,ocean,Vector3(LENGTH*0.5,-5.7,200.),_material(Color("#345565")))
	sea_mesh.name="SeaBeyondTheRail"
	_sea_mat=ShaderMaterial.new()
	_sea_mat.shader=preload("res://shaders/promenade_sea.gdshader")
	sea_mesh.material_override=_sea_mat


func _sync_weather() -> void:
	var env:=weather.environment
	_sky.sky_top_color=Color("#83a3b6") if _cloudy else Color("#517da2")
	_sky.sky_horizon_color=Color("#b9c9cc") if _cloudy else Color("#bfd0d4")
	_sky.ground_horizon_color=_sky.sky_horizon_color
	_sky.ground_bottom_color=Color("#667884")
	sun.light_energy=0.49 if _cloudy else 1.78
	sun.light_color=Color("#dce8f1") if _cloudy else Color("#ffe4bd")
	sun.light_angular_distance=2.7 if _cloudy else 0.38
	sun.shadow_opacity=0.40 if _cloudy else 0.90
	env.ambient_light_color=Color("#b6c9d6") if _cloudy else Color("#9db2c5")
	env.ambient_light_energy=0.68 if _cloudy else 0.47
	for fill in _sky_fill:
		fill.light_color=Color("#bdd3e1") if _cloudy else Color("#adc8df")
		fill.light_energy=0.66 if _cloudy else 0.72
	_sea_mat.set_shader_parameter("overcast",1.0 if _cloudy else 0.0)


func _build_walker() -> void:
	actor.name="PromenadeWalker"
	actor.floor_snap_length=0.20
	actor.position=Vector3(1.12,0.08,2.68)
	add_child(actor)
	var capsule:=CapsuleShape3D.new()
	capsule.radius=0.25
	capsule.height=1.61
	var hit:=CollisionShape3D.new()
	hit.shape=capsule
	hit.position.y=0.805
	actor.add_child(hit)
	view.name="PromenadeView"
	view.fov=71.0
	view.near=0.036
	view.far=2400.
	view.position.y=EYE
	actor.rotation.y=_yaw
	actor.add_child(view)
	view.make_current()


func _build_hud() -> void:
	var overlay:=CanvasLayer.new()
	add_child(overlay)
	overlay.add_child(_arm)
	overlay.add_child(_heading)
	_heading.position=Vector2(25.,22.)
	_heading.add_theme_font_size_override("font_size",24)
	_heading.add_theme_color_override("font_outline_color",Color("#192b31"))
	_heading.add_theme_constant_override("outline_size",7)
	overlay.add_child(_label)
	_label.horizontal_alignment=HORIZONTAL_ALIGNMENT_CENTER
	_label.add_theme_color_override("font_outline_color",Color("#152329"))
	_label.add_theme_constant_override("outline_size",6)
	_label.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	_label.grow_horizontal=Control.GROW_DIRECTION_BOTH
	_label.offset_top=-47.
	_label.text="WASD · мышь   |   Shift — бег   Ctrl — красться   Пробел — прыжок   T — погода   Esc — меню"
	_label.mouse_filter=Control.MOUSE_FILTER_IGNORE
	_update_label()


func _update_label() -> void:
	var zone: String="Закрытая галерея" if actor.position.x<THRESHOLD else "Открытый борт"
	var caption: String="ПАЛУБА А · СВЕТОВАЯ ПРОБА\n%s  /  %s"%[zone,"Пасмурно" if _cloudy else "Солнце"]
	if _heading.text!=caption:
		_heading.text=caption


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.mouse_mode==Input.MOUSE_MODE_CAPTURED:
		_yaw-=event.relative.x*0.0025
		_pitch=clampf(_pitch-event.relative.y*0.0025,-1.43,1.43)
		actor.rotation.y=_yaw
		view.rotation.x=_pitch
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.keycode==KEY_ESCAPE and not _leaving:
			_leaving=true
			var result:=get_tree().change_scene_to_file(TrialSession.MENU)
			if result!=OK:
				_leaving=false
		elif event.physical_keycode==KEY_T or event.keycode==KEY_T:
			_cloudy=not _cloudy
			_sync_weather()
			_update_label()
	elif event is InputEventMouseButton and event.pressed:
		Input.mouse_mode=Input.MOUSE_MODE_CAPTURED


func _physics_process(delta: float) -> void:
	var input:=Input.get_vector("walk_left","walk_right","walk_forward","walk_back")
	var sneaking:=Input.is_physical_key_pressed(KEY_CTRL)
	var running:=Input.is_physical_key_pressed(KEY_SHIFT)
	var direction: Vector3=actor.basis*Vector3(input.x,0.,input.y)
	var speed:=3.15*Motion.speed_scale(sneaking,running)
	actor.velocity.x=direction.x*speed
	actor.velocity.z=direction.z*speed
	var was_grounded:=actor.is_on_floor()
	if was_grounded:
		actor.velocity.y=Motion.JUMP_SPEED if Input.is_action_just_pressed("walk_jump") else -0.34
	else:
		actor.velocity.y-=Motion.GRAVITY*delta
	actor.move_and_slide()
	if not was_grounded and actor.is_on_floor():
		_motion.touchdown()
	var bob:=_motion.step(delta,input.length(),sneaking,not actor.is_on_floor(),running)
	view.position.y=lerpf(view.position.y,EYE-Motion.SNEAK_DEPTH*_motion.crouch_blend+bob,
		1.0-exp(-Motion.EYE_RATE*delta))
	_arm.set_pose(_motion.gait,_motion.pace,_motion.crouch_blend,0.0 if actor.is_on_floor() else 1.0,_motion.landing)
	_update_label()
