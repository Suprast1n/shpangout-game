extends Camera3D
## Орбитальная камера вокруг судна. ЛКМ/ПКМ — вращение, колесо — зум.

@export var target_path: NodePath = ^"../Ship"
@export var distance := 45.0
var max_distance := 300.0
var min_distance := 10.0
var center_offset := Vector3(0,1.5,0)
var follow_local_offset := false
@export var pitch := 0.35
@export var yaw := 0.6
var _dragging := false
var inspect_bounds := AABB()
var inspector: Control
var inspect_zoom := 1.0
var original_angles := Vector2.ZERO

func inspect(box: AABB, panel: Control) -> void:
	if panel and not inspector:
		original_angles = Vector2(yaw,pitch)
		yaw = 1.24
		pitch = 0.31
		inspect_zoom = 1.0
	elif not panel and inspector:
		yaw=original_angles.x
		pitch=original_angles.y
		h_offset=0.0
		v_offset=0.0
	inspect_bounds=box
	inspector=panel
	projection = PROJECTION_ORTHOGONAL if panel else PROJECTION_PERSPECTIVE
	_process(0.0)


func _unhandled_input(event: InputEvent) -> void:
	if not current:
		_dragging = false
		return
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT:
			_dragging = event.pressed
		elif inspector and event.button_index in [MOUSE_BUTTON_WHEEL_UP,MOUSE_BUTTON_WHEEL_DOWN]:
			inspect_zoom=clampf(inspect_zoom*(0.9 if event.button_index==MOUSE_BUTTON_WHEEL_UP else 1.0/0.9),0.1,4.0)
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP:
			distance = maxf(min_distance,distance*0.9)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			distance = minf(max_distance,distance*1.1)
	elif event is InputEventMouseMotion and _dragging:
		# Азимут растёт от +X к +Z: это поворачивает взгляд вправо.
		yaw += event.relative.x * 0.005
		pitch = clamp(pitch + event.relative.y * 0.005, -0.2, 1.4)

func _process(_delta: float) -> void:
	var target := get_node_or_null(target_path) as Node3D
	var center := Vector3.ZERO
	if target:
		center=target.to_global(center_offset) if follow_local_offset else target.global_position+center_offset
	else:
		center = center_offset
	var radius := distance
	if inspector and target:
		center = target.to_global(inspect_bounds.get_center())
		var screen := get_viewport().get_visible_rect().size
		var sidebar := minf(inspector.size.x+16,screen.x*0.6) if inspector.is_visible_in_tree() else 0.0
		var avoid_right := inspector.get_global_rect().get_center().x>=screen.x*0.5
		var span := maxf(1.0,inspect_bounds.size.length())
		radius = span*1.5
		size = span*inspect_zoom*maxf(0.65,1.12*screen.y/maxf(1,screen.x-sidebar))
		h_offset = size*sidebar*0.5/maxf(1,screen.y)*(1.0 if avoid_right else -1.0)
		v_offset = size*0.035
	var cp := cos(pitch)
	var offset := Vector3(cp * cos(yaw), sin(pitch), cp * sin(yaw)) * radius
	global_position = center + offset
	look_at(center, Vector3.UP)
