extends Node3D
## Отдельная береговая камера. Точки опоры и препятствия совпадают с декорациями,
## но не добавляют тел в физическое ядро и не управляют строящимся судном.
signal changed(walking: bool)

const EYE := 1.65
const RADIUS := 0.26
const PACE := 3.25
const Motion := preload("res://scripts/walk_motion.gd")
const Arm := preload("res://scripts/player_sleeves.gd")
const STEP_UP := 0.42
const STEP_DOWN := 0.49

var active := false
var feet := Vector3.ZERO
var view := Camera3D.new()
var floors: Array[Dictionary] = []
var quays: Array[Dictionary] = []
var upper: Array[Dictionary] = []
var sneak := false
var air_height := 0.0
var air_velocity := 0.0
var pose := Motion.new()
var arm := Arm.new()
var blockers: Array[Rect2] = []
var elevated_guards: Array[Dictionary] = []
var _started := false
var _spawn := Vector2.ZERO
var _from: Camera3D
var _pitch := 0.0
var _yaw := PI*0.5
var _previous_mouse := Input.MOUSE_MODE_VISIBLE
var _ribbon := CanvasLayer.new()
var _crane_hint := Label.new()
var _crane_area := Rect2()
var _crane_floor := 0.0


func setup(spawn: Vector2, camera_far: float) -> void:
	_spawn=spawn
	view.name="YardWalkCamera"
	view.fov=75.0
	view.near=0.045
	view.far=camera_far
	add_child(view)
	_ribbon.layer=3
	add_child(_ribbon)
	_ribbon.add_child(arm)
	var hint := Label.new()
	hint.mouse_filter=Control.MOUSE_FILTER_IGNORE
	hint.text="ВЕРФЬ   ·   WASD — ходьба   ·   Пробел — прыжок   ·   Shift — бег   ·   Ctrl — красться   ·   мышь — обзор   ·   G / Esc — выйти из прогулки"
	hint.horizontal_alignment=HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_color_override("font_shadow_color",Color("#111d25"))
	hint.add_theme_constant_override("shadow_offset_x",2)
	hint.add_theme_constant_override("shadow_offset_y",2)
	_ribbon.add_child(hint)
	hint.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	hint.grow_horizontal=Control.GROW_DIRECTION_BOTH
	hint.offset_top=-51.0
	_crane_hint.mouse_filter=Control.MOUSE_FILTER_IGNORE
	_crane_hint.text="E — спустить корпус"
	_crane_hint.horizontal_alignment=HORIZONTAL_ALIGNMENT_CENTER
	_crane_hint.add_theme_color_override("font_color",Color("#ffdda1"))
	_crane_hint.add_theme_color_override("font_outline_color",Color("#101b22"))
	_crane_hint.add_theme_constant_override("outline_size",6)
	_ribbon.add_child(_crane_hint)
	_crane_hint.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	_crane_hint.grow_horizontal=Control.GROW_DIRECTION_BOTH
	_crane_hint.offset_top=-87.0
	_crane_hint.hide()
	_ribbon.hide()
	set_physics_process(false)


func set_crane_station(area: Rect2, y: float) -> void:
	_crane_area=area
	_crane_floor=y
	_crane_hint.visible=at_crane_station()

func at_crane_station() -> bool:
	return active and absf(feet.y-_crane_floor)<0.15 and _crane_area.has_point(Vector2(feet.x,feet.z))


func add_floor(area: Rect2, x_origin: float, base_y: float, slope := 0.0) -> void:
	floors.append({"area":area,"x":x_origin,"y":base_y,"slope":slope})


func add_quay(edges: PackedVector3Array, end_x: float) -> void:
	quays.append({"edges":edges,"xmax":end_x})


func add_stair(route: Dictionary) -> void:
	var a: Vector3=route.foot
	var b: Vector3=route.head
	upper.append({"area":route.flight,"x":a.x,"y":a.y,"slope":(b.y-a.y)/(b.x-a.x)})
	for area in [route.landing,route.threshold,route.catwalk]:
		upper.append({"area":area,"x":0.0,"y":route.deck_y,"slope":0.0})


func add_elevated_floor(area: Rect2, x_origin: float, base_y: float, slope := 0.0) -> void:
	upper.append({"area":area,"x":x_origin,"y":base_y,"slope":slope})


func add_elevated_guard(area: Rect2, x_origin: float, base_y: float, height: float, slope := 0.0) -> void:
	elevated_guards.append({"area":area,"x":x_origin,"y":base_y,"slope":slope,"height":height})


func support(point: Vector2, around_y: float) -> float:
	var best := ground(point)
	for deck in upper:
		if deck.area.has_point(point):
			var y: float=deck.y+(point.x-deck.x)*deck.slope
			if y<=around_y+STEP_UP and y>best:
				best=y
	return best


func ground(point: Vector2) -> float:
	var top := -INF
	for floor in floors:
		if floor.area.has_point(point):
			var y: float=floor.y+(point.x-floor.x)*floor.slope
			top=maxf(top,y)
	for quay in quays:
		if point.x>=quay.xmax:
			continue
		var edge: PackedVector3Array=quay.edges
		for i in edge.size()-1:
			var a := edge[i]
			var b := edge[i+1]
			if point.y<minf(a.z,b.z) or point.y>maxf(a.z,b.z):
				continue
			var edge_x := lerpf(a.x,b.x,inverse_lerp(a.z,b.z,point.y))
			if point.x>=edge_x:
				top=maxf(top,a.y)
			break
	return top


func start() -> bool:
	if active:
		return true
	if not _started:
		var y := ground(_spawn)
		if not is_finite(y) or _blocked(_spawn):
			return false
		feet=Vector3(_spawn.x,y,_spawn.y)
		_started=true
	_from=get_viewport().get_camera_3d()
	_previous_mouse=Input.mouse_mode
	active=true
	pose.reset()
	view.global_position=feet+Vector3.UP*EYE
	view.rotation=Vector3(_pitch,_yaw,0)
	view.make_current()
	Input.mouse_mode=Input.MOUSE_MODE_CAPTURED
	_ribbon.show()
	set_physics_process(true)
	changed.emit(true)
	return true


func stop() -> void:
	if not active:
		return
	active=false
	air_height=0.0
	air_velocity=0.0
	sneak=false
	Input.mouse_mode=_previous_mouse
	if is_instance_valid(_from):
		_from.make_current()
	_ribbon.hide()
	set_physics_process(false)
	changed.emit(false)


func _exit_tree() -> void:
	if active:
		Input.mouse_mode=_previous_mouse


func look(relative: Vector2) -> void:
	_yaw=wrapf(_yaw-relative.x*0.0025,-PI,PI)
	_pitch=clampf(_pitch-relative.y*0.0025,-1.44,1.44)
	view.rotation=Vector3(_pitch,_yaw,0)


func jump() -> void:
	if active and is_zero_approx(air_height) and is_zero_approx(air_velocity):
		air_velocity=Motion.JUMP_SPEED


func _physics_process(delta: float) -> void:
	var command := Input.get_vector("walk_left","walk_right","walk_forward","walk_back")
	sneak=Input.is_action_pressed("walk_sneak")
	var running := not sneak and Input.is_action_pressed("walk_run")
	var speed := PACE*Motion.speed_scale(sneak,running)
	var heading := Basis(Vector3.UP,_yaw)*Vector3(command.x,0,command.y)
	var from := feet
	advance(Vector2(heading.x,heading.z)*speed*delta)
	if air_velocity!=0.0 or air_height>0.0:
		air_velocity-=Motion.GRAVITY*delta
		air_height+=air_velocity*delta
		if air_height<=0.0:
			air_height=0.0
			air_velocity=0.0
			pose.touchdown()
	var moved := clampf(Vector2(feet.x-from.x,feet.z-from.z).length()/maxf(speed*delta,0.0001),0.0,1.0)
	var bob := pose.step(delta,moved,sneak,air_height>0.0,running)
	arm.set_pose(pose.gait,pose.pace,pose.crouch_blend,air_height,pose.landing)
	var eye := feet.y+EYE-Motion.SNEAK_DEPTH*pose.crouch_blend+bob+air_height
	view.global_position=Vector3(feet.x,lerpf(view.global_position.y,eye,minf(delta*Motion.EYE_RATE,1.0)),feet.z)
	if _crane_area.has_area():
		_crane_hint.visible=at_crane_station()

func advance(delta: Vector2) -> void:
	if not active or delta.is_zero_approx():
		return
	# Мелкие шаги не дают проскочить через тонкие опоры и края причала.
	var steps := maxi(1,ceili(delta.length()/0.18))
	var step := delta/float(steps)
	for i in steps:
		if not _attempt(step):
			_attempt(Vector2(step.x,0))
			_attempt(Vector2(0,step.y))


func _blocked(p: Vector2) -> bool:
	for guard in elevated_guards:
		if not guard.area.grow(RADIUS).has_point(p):
			continue
		var base: float = guard.y+(p.x-guard.x)*guard.slope
		if feet.y+air_height>=base-STEP_UP and feet.y+air_height<base+guard.height+0.04:
			return true
	var y := ground(p)
	if not is_finite(y) or feet.y>y+1.10:
		return false
	return blockers.any(func(item: Rect2): return item.grow(RADIUS).has_point(p))


func _attempt(step: Vector2) -> bool:
	if step.is_zero_approx():
		return true
	var point := Vector2(feet.x,feet.z)+step
	if _blocked(point):
		return false
	var y := support(point,feet.y)
	if not is_finite(y) or y-feet.y>STEP_UP or feet.y-y>STEP_DOWN:
		return false
	# У кромки воды — невидимая граница шириной в радиус персонажа.
	var edge := point+step.normalized()*RADIUS
	var ahead := support(edge,y)
	if not is_finite(ahead) or y-ahead>0.57:
		return false
	feet=Vector3(point.x,y,point.y)
	return true
