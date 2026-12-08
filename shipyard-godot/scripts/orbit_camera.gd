extends Camera3D
## Орбитальная камера вокруг судна. ЛКМ/ПКМ — вращение, колесо — зум.

@export var target_path: NodePath = ^"../Ship"
@export var distance := 45.0
@export var pitch := 0.35
@export var yaw := 0.6
var _dragging := false

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_LEFT or event.button_index == MOUSE_BUTTON_RIGHT:
			_dragging = event.pressed
		elif event.button_index == MOUSE_BUTTON_WHEEL_UP:
			distance = max(10.0, distance * 0.9)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			distance = min(300.0, distance * 1.1)
	elif event is InputEventMouseMotion and _dragging:
		yaw -= event.relative.x * 0.005
		pitch = clamp(pitch + event.relative.y * 0.005, -0.2, 1.4)

func _process(_delta: float) -> void:
	var target := get_node_or_null(target_path) as Node3D
	var center := Vector3.ZERO
	if target:
		center = target.global_position
	center.y += 1.5
	var cp := cos(pitch)
	var offset := Vector3(cp * cos(yaw), sin(pitch), cp * sin(yaw)) * distance
	global_position = center + offset
	look_at(center, Vector3.UP)
