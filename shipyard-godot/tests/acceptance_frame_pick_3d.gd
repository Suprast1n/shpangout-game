extends Node
## Проверяем щелчок через реальный viewport, не прямым вызовом выбора.
var editor
var stage
var handles
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("FRAME PICK: ",label," ",value)
	ok = ok and value

func settle() -> void:
	for i in 4:
		await get_tree().process_frame

func mouse(local: Vector2, down: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index=MOUSE_BUTTON_LEFT
	event.position=stage.global_position+local
	event.pressed=down
	get_viewport().push_input(event,true)

func motion(local: Vector2, mask := 0) -> void:
	var event := InputEventMouseMotion.new()
	event.position=stage.global_position+local
	event.button_mask=mask
	get_viewport().push_input(event,true)

func click(local: Vector2) -> void:
	mouse(local,true)
	mouse(local,false)

func pixel(f: Dictionary) -> Vector2:
	# Середина длинного участка контура, не ручка в вершине.
	var a: Vector3=stage.frame_profiles.point(f,3)
	var b: Vector3=stage.frame_profiles.point(f,4)
	return stage.camera.unproject_position(a.lerp(b,0.5))

func exercise() -> void:
	var tree := get_tree()
	tree.root.size=Vector2i(1600,900)
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	editor=tree.current_scene
	check(editor.load_preset("Учебный лайнер с чертежом"),"270 m lesson loaded")
	editor._set_mode(4)
	stage=editor.bench.stage
	handles=stage.handles
	editor.select_frame(48)
	await settle()
	handles.toggle.button_pressed=true
	await settle()
	var other: Dictionary=editor.hull.frames[44]
	# Чистый вид с борта: перпендикулярная плоскость ручек почти ребром,
	# но контуры соседних шпангоутов всё равно можно выбрать.
	stage.target=Vector3(other.station,7,0)
	stage.yaw=0.
	stage.pitch=0.
	stage.extent=28.
	stage._camera()
	var camera_before: Transform3D=stage.camera.global_transform
	var blueprint: String=editor.current_json()
	var history: int=editor.undo_stack.size()
	var cursor := pixel(other)
	check(Rect2(Vector2(15,100),stage.size-Vector2(30,120)).has_point(cursor),"target is in the stage below toolbars")
	motion(cursor)
	check(handles.hovered_station==44 and editor.selected_frame==48 and handles.info.text.contains("44"),"hover highlights target and number without choosing it")
	click(cursor)
	check(editor.selected_frame==44 and handles.station==44 and handles.focus_station.text.contains("44"),"pick selects the frame and displays its number")
	check(camera_before.is_equal_approx(stage.camera.global_transform) and blueprint==editor.current_json() and history==editor.undo_stack.size(),"click does not refocus, edit, or add undo")
	# При смене ширины инспектора прежний пиксель может попасть на раму.
	var empty := Vector2(stage.size.x-20,110)
	while empty.x>20 and handles._pick_frame(empty)>=0:
		empty.x-=4
	check(handles._pick_frame(empty)<0,"clear pixel outside the contour pick radius")
	click(empty)
	check(editor.selected_frame==44,"miss keeps selection")
	var another := pixel(editor.hull.frames[45])
	mouse(another,true)
	motion(another+Vector2(28,0),MOUSE_BUTTON_MASK_LEFT)
	mouse(another+Vector2(28,0),false)
	check(editor.selected_frame==44,"drag across a contour is not a click")
	mouse(another,true)
	var esc := InputEventKey.new()
	esc.keycode=KEY_ESCAPE
	esc.pressed=true
	get_viewport().push_input(esc,true)
	mouse(another,false)
	check(editor.selected_frame==44,"Escape cancels pending pick")
	click(another)
	check(editor.selected_frame==45,"neighbour can be picked without changing camera")
	handles.open_section.pressed.emit()
	await settle()
	check(editor.view_choice.selected==0 and editor._view.selected_frame==45 and not handles.toggle.button_pressed,"section button opens the identical station")
	check(editor.current_json()==blueprint and editor.undo_stack.size()==history,"opening section keeps design and history")
	print("ACCEPTANCE FRAME PICK 3D: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
