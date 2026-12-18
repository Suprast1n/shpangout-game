extends Node3D
## Отдельная береговая камера. Точки опоры и препятствия совпадают с декорациями,
## но не добавляют тел в физическое ядро и не управляют строящимся судном.
signal changed(walking: bool)

const EYE := 1.65
const RADIUS := 0.26
const PACE := 3.25
const RUN := 6.30

var active := false
var feet := Vector3.ZERO
var view := Camera3D.new()
var floors: Array[Dictionary] = []
var quays: Array[Dictionary] = []
var blockers: Array[Rect2] = []
var _started := false
var _spawn := Vector2.ZERO
var _from: Camera3D
var _pitch := 0.0
var _yaw := PI*0.5
var _previous_mouse := Input.MOUSE_MODE_VISIBLE
var _ribbon := CanvasLayer.new()


func setup(spawn: Vector2, camera_far: float) -> void:
	_spawn=spawn
	view.name="YardWalkCamera"
	view.fov=75.0
	view.near=0.045
	view.far=camera_far
	add_child(view)
	_ribbon.layer=3
	add_child(_ribbon)
	_ribbon.add_child(preload("res://scripts/player_sleeves.gd").new())
	var hint := Label.new()
	hint.mouse_filter=Control.MOUSE_FILTER_IGNORE
	hint.text="ВЕРФЬ   ·   WASD — ходьба   ·   Shift — бег   ·   мышь — обзор   ·   G / Esc — выйти из прогулки"
	hint.horizontal_alignment=HORIZONTAL_ALIGNMENT_CENTER
	hint.add_theme_color_override("font_shadow_color",Color("#111d25"))
	hint.add_theme_constant_override("shadow_offset_x",2)
	hint.add_theme_constant_override("shadow_offset_y",2)
	_ribbon.add_child(hint)
	hint.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	hint.grow_horizontal=Control.GROW_DIRECTION_BOTH
	hint.offset_top=-51.0
	_ribbon.hide()
	set_physics_process(false)


func add_floor(area: Rect2, x_origin: float, base_y: float, slope := 0.0) -> void:
	floors.append({"area":area,"x":x_origin,"y":base_y,"slope":slope})


func add_quay(edges: PackedVector3Array, end_x: float) -> void:
	quays.append({"edges":edges,"xmax":end_x})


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


func _physics_process(delta: float) -> void:
	var command := Input.get_vector("walk_left","walk_right","walk_forward","walk_back")
	var speed := RUN if Input.is_physical_key_pressed(KEY_SHIFT) else PACE
	var heading := Basis(Vector3.UP,_yaw)*Vector3(command.x,0,command.y)
	advance(Vector2(heading.x,heading.z)*speed*delta)
	view.global_position=Vector3(feet.x,lerpf(view.global_position.y,feet.y+EYE,minf(delta*20.0,1.0)),feet.z)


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
	return blockers.any(func(item: Rect2): return item.grow(RADIUS).has_point(p))


func _attempt(step: Vector2) -> bool:
	if step.is_zero_approx():
		return true
	var point := Vector2(feet.x,feet.z)+step
	if _blocked(point):
		return false
	var y := ground(point)
	if not is_finite(y) or y-feet.y>0.42 or feet.y-y>0.49:
		return false
	# У кромки воды — невидимая граница шириной в радиус персонажа.
	var edge := point+step.normalized()*RADIUS
	var ahead := ground(edge)
	if not is_finite(ahead) or y-ahead>0.57:
		return false
	feet=Vector3(point.x,y,point.y)
	return true
