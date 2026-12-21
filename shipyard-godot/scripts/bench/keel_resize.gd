extends Button
## Bottom-left resize grip. Keep the upper-right corner and window aspect ratio.
var dialog: Window
var initial := Vector2i.ZERO
var initial_position := Vector2i.ZERO
var travel := Vector2.ZERO
var dragging := false

func _ready() -> void:
	text = "↙"
	tooltip_text = "Потяните за угол, чтобы пропорционально изменить размер окна"
	mouse_default_cursor_shape = CURSOR_BDIAGSIZE
	focus_mode = FOCUS_NONE
	custom_minimum_size = Vector2(30, 26)
	dialog.focus_exited.connect(func(): dragging=false)
	dialog.visibility_changed.connect(func(): dragging=false)

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_LEFT:
		dragging = event.pressed
		if dragging:
			initial = dialog.size
			initial_position = dialog.position
			travel = Vector2.ZERO
		accept_event()
	elif event is InputEventMouseMotion and dragging:
		if not event.button_mask & MOUSE_BUTTON_MASK_LEFT:
			dragging=false
			return
		travel += event.relative
		var diagonal := Vector2(-initial.x, initial.y)
		var lower := maxf(float(dialog.min_size.x)/initial.x, float(dialog.min_size.y)/initial.y)
		var bounds := dialog.get_parent().get_viewport().get_visible_rect().size
		var right := initial_position.x+initial.x
		var upper := minf(float(right-8)/initial.x, (bounds.y-initial_position.y-8)/initial.y)
		var factor := clampf(1.0 + travel.dot(diagonal)/diagonal.length_squared(), lower, maxf(lower,upper))
		var next := Vector2i((Vector2(initial)*factor).round())
		dialog.size = next
		dialog.position = Vector2i(right-dialog.size.x, initial_position.y)
		accept_event()
