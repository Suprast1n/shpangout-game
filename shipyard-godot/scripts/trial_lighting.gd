extends RefCounted
## Local weather grade. Clear scenes keep their original, shared sky resource.
var scene_env: WorldEnvironment
var clear_environment: Environment
var environment: Environment
var key: DirectionalLight3D
var dome: ProceduralSkyMaterial
var amount := 0.0
var clear := {}
var _normal_shadow: Vector3
var _near_weight := 0.0

func setup(world_node: WorldEnvironment, source: DirectionalLight3D) -> void:
	scene_env=world_node
	key=source
	_normal_shadow=Vector3(key.directional_shadow_split_1,key.shadow_bias,key.shadow_normal_bias)
	clear_environment=scene_env.environment
	environment=clear_environment

# Вплотную к двустороннему листу хорошо заметны полосы от самозатенения.
# Сжимаем первый каскад только вблизи корпуса, дальний вид остаётся прежним.
func close_shadow(eye: Vector3, bounds: AABB) -> void:
	var gap:=eye.distance_to(eye.clamp(bounds.position,bounds.end))
	var weight:=1.-smoothstep(.1,.8,gap)
	if is_equal_approx(weight,_near_weight):
		return
	_near_weight=weight
	var settings:=_normal_shadow.lerp(Vector3(.035,.55,.55),weight)
	key.directional_shadow_split_1=settings.x
	key.shadow_bias=settings.y
	key.shadow_normal_bias=settings.z

func _begin_clouds() -> void:
	clear_environment=scene_env.environment
	environment=clear_environment.duplicate()
	environment.sky=clear_environment.sky.duplicate()
	dome=clear_environment.sky.sky_material.duplicate()
	environment.sky.sky_material=dome
	clear={
		"key_energy":key.light_energy, "key_color":key.light_color,
		"key_angle":key.light_angular_distance, "shadow":key.shadow_opacity,
		"ambient_energy":environment.ambient_light_energy,
		"ambient_color":environment.ambient_light_color,
		"sky_share":environment.ambient_light_sky_contribution,
		"sky_top":dome.sky_top_color, "sky_horizon":dome.sky_horizon_color,
		"ground_top":dome.ground_horizon_color, "ground_bottom":dome.ground_bottom_color,
		"sun_size":dome.sun_angle_max, "sun_curve":dome.sun_curve,
		"fog_color":environment.fog_light_color,
	}

func weather(spec: Dictionary, spectral: bool) -> float:
	var cloud:=0.0
	if spectral:
		var wind_cloud:=smoothstep(7.5,23.0,float(spec.get("wind",0.0)))
		var sea_cloud:=smoothstep(0.35,2.1,float(spec.get("height",0.0)))
		cloud=0.73*wind_cloud+0.27*sea_cloud
	if is_equal_approx(cloud,amount):
		return amount
	if is_zero_approx(amount):
		_begin_clouds()
	amount=cloud
	# Lower and broaden the key, then return some light as a neutral sky fill.
	# In Compatibility the weaker shadow still works even without area shadows.
	key.light_energy=lerpf(clear.key_energy,0.44,cloud)
	key.light_color=Color(clear.key_color).lerp(Color("#e7eaf0"),cloud)
	key.light_angular_distance=lerpf(clear.key_angle,5.8,cloud)
	key.shadow_opacity=lerpf(clear.shadow,0.57,cloud)
	if is_zero_approx(cloud):
		scene_env.environment=clear_environment
		environment=clear_environment
		dome=null
		return amount
	environment.ambient_light_energy=lerpf(clear.ambient_energy,0.78,cloud)
	environment.ambient_light_color=Color(clear.ambient_color).lerp(Color("#a6bac5"),cloud)
	environment.ambient_light_sky_contribution=lerpf(clear.sky_share,0.58,cloud)
	environment.fog_light_color=Color(clear.fog_color).lerp(Color("#a4afb5"),cloud)
	# Keep the spray and first navigation gate in clear air. Let the sea and
	# silhouettes converge on the sky color only in the middle/far field.
	if cloud>0.38:
		var haze:=smoothstep(0.38,1.0,cloud)
		environment.fog_mode=Environment.FOG_MODE_DEPTH
		environment.fog_depth_begin=lerpf(54.0,30.0,haze)
		environment.fog_depth_end=lerpf(475.0,265.0,haze)
		environment.fog_depth_curve=1.34
		environment.fog_density=lerpf(0.41,0.65,haze)
		environment.fog_sky_affect=lerpf(clear_environment.fog_sky_affect,0.45,haze)
		environment.fog_light_color=Color(clear.fog_color).lerp(Color("#abb5bb"),cloud)
	else:
		environment.fog_mode=clear_environment.fog_mode
		environment.fog_density=clear_environment.fog_density
		environment.fog_sky_affect=clear_environment.fog_sky_affect
	dome.sky_top_color=Color(clear.sky_top).lerp(Color("#586779"),cloud)
	dome.sky_horizon_color=Color(clear.sky_horizon).lerp(Color("#abb5bb"),cloud)
	dome.ground_horizon_color=Color(clear.ground_top).lerp(Color("#abb5bb"),cloud)
	dome.ground_bottom_color=Color(clear.ground_bottom).lerp(Color("#444f57"),cloud)
	dome.sun_angle_max=lerpf(clear.sun_size,24.0,cloud)
	dome.sun_curve=lerpf(clear.sun_curve,0.28,cloud)
	if scene_env.environment!=environment:
		scene_env.environment=environment
	return amount


# Вечер — отдельный визуальный слой поверх погоды. Снимаем его перед
# обновлением облачности, чтобы день всегда возвращался к текущей погоде.
var dusk := false
var _day_environment: Environment
var _day_rotation := Vector3.ZERO
var _day_color := Color.WHITE
var _day_energy := 1.0

func set_dusk(on: bool) -> void:
	if on==dusk:
		return
	dusk=on
	if not on:
		scene_env.environment=_day_environment
		key.rotation_degrees=_day_rotation
		key.light_color=_day_color
		key.light_energy=_day_energy
		_day_environment=null
		return
	_day_environment=scene_env.environment
	_day_rotation=key.rotation_degrees
	_day_color=key.light_color
	_day_energy=key.light_energy
	var night: Environment=_day_environment.duplicate()
	night.sky=_day_environment.sky.duplicate()
	var sky: ProceduralSkyMaterial=_day_environment.sky.sky_material.duplicate()
	night.sky.sky_material=sky
	sky.sky_top_color=Color("#142743").lerp(Color("#253143"),amount)
	sky.sky_horizon_color=Color("#9a7581").lerp(Color("#516079"),amount)
	sky.ground_horizon_color=sky.sky_horizon_color
	sky.ground_bottom_color=Color("#172638")
	sky.sun_angle_max=10.0
	sky.sun_curve=0.36
	night.ambient_light_source=Environment.AMBIENT_SOURCE_COLOR
	night.ambient_light_color=Color("#8da9d6")
	night.ambient_light_energy=0.25
	night.fog_light_color=Color("#45546a")
	key.rotation_degrees=Vector3(-8.0,35.0,0.0)
	key.light_color=Color("#ffc5a4").lerp(Color("#adbad4"),amount)
	key.light_energy=lerpf(0.42,0.20,amount)
	scene_env.environment=night
