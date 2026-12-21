extends Node
## Проверяем 2D-навигацию на реальном редакторе и регрессию ручек палубы.
var editor
var view
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("VIEW NAV: ",label," ",value)
	ok = ok and value

func settle() -> void:
	for i in 4:
		await get_tree().process_frame

func mouse(position: Vector2, button: MouseButton, down: bool) -> void:
	var event := InputEventMouseButton.new()
	event.position=position
	event.button_index=button
	event.pressed=down
	get_viewport().push_input(event,true)

func motion(position: Vector2, offset: Vector2, mask: MouseButtonMask) -> void:
	var event := InputEventMouseMotion.new()
	event.position=position
	event.relative=offset
	event.button_mask=mask
	get_viewport().push_input(event,true)

func wheel(position: Vector2, button := MOUSE_BUTTON_WHEEL_UP) -> void:
	mouse(position,button,true)
	mouse(position,button,false)

func transform() -> Vector3:
	return Vector3(view._origin.x,view._origin.y,view._scale)

func exercise() -> void:
	var tree := get_tree()
	tree.root.size=Vector2i(1600,900)
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	editor=tree.current_scene
	if not editor.load_preset("Учебный лайнер с чертежом"):
		tree.quit(1)
		return
	view=editor._view
	var base: String=editor.current_json()
	var drawing: Dictionary=editor.underlay.snapshot()
	var saved: Dictionary={}
	var fitted: Dictionary={}
	for mode in [0,1,2]:
		editor._set_mode(mode)
		await settle()
		fitted[mode]=transform()
		check(editor.fit_section.is_visible_in_tree() and editor.underlay_toggle.visible==(mode<2),"fit and underlay visibility %d" % mode)
		var cursor: Vector2=view.size*Vector2(0.74,0.54)
		var global_cursor: Vector2=view.global_position+cursor
		var point: Vector2=view._to_world(cursor)
		wheel(global_cursor)
		wheel(global_cursor)
		await settle()
		check(view._scale>fitted[mode].z and view._to_world(cursor).distance_to(point)<0.001,"cursor anchored zoom %d" % mode)
		wheel(global_cursor,MOUSE_BUTTON_WHEEL_DOWN)
		await settle()
		check(is_equal_approx(view._scale,fitted[mode].z*1.25) and view._to_world(cursor).distance_to(point)<0.001,"cursor anchored zoom out %d" % mode)
		var offset:=Vector2(-54+mode*20,24+mode*7)
		var old_origin: Vector2=view._origin
		mouse(global_cursor,MOUSE_BUTTON_MIDDLE,true)
		motion(global_cursor+offset,offset,MOUSE_BUTTON_MASK_MIDDLE)
		mouse(global_cursor+offset,MOUSE_BUTTON_MIDDLE,false)
		await settle()
		check(view._origin.distance_to(old_origin+offset)<0.01 and not view.panning,"pan and release %d" % mode)
		saved[mode]=transform()
	for mode in [0,2,1]:
		editor._set_mode(mode)
		await settle()
		check(transform().distance_to(saved[mode])<0.01,"restores independent view %d" % mode)
	editor.fit_section.pressed.emit()
	await settle()
	check(transform().distance_to(fitted[1])<0.01,"fit resets profile")
	for mode in [0,2]:
		editor._set_mode(mode)
		await settle()
		check(transform().distance_to(saved[mode])<0.01,"fit kept other view %d" % mode)
	check(editor.current_json()==base and editor.undo_stack.is_empty() and editor.underlay.snapshot()==drawing,"camera changes neither hull, undo, nor drawing")
	if not editor.load_preset("Палубы · проба"):
		tree.quit(1)
		return
	check(view.view_scales.is_empty(),"new project has no inherited views")
	editor._set_mode(1)
	view.deck_tools=true
	view.active_deck=0
	await settle()
	var deck: Dictionary=editor.hull.decks[0]
	var world: Vector2=view._deck_handles(deck,editor.hull.frames)[1]
	var cursor: Vector2=view.global_position+view._to_screen(world)
	wheel(cursor)
	await settle()
	var deck_camera:=transform()
	var before: String=editor.current_json()
	mouse(cursor,MOUSE_BUTTON_LEFT,true)
	check(view._deck_handle>=0,"deck handle is editable at zoom")
	wheel(cursor)
	mouse(cursor,MOUSE_BUTTON_MIDDLE,true)
	mouse(cursor,MOUSE_BUTTON_MIDDLE,false)
	check(transform().distance_to(deck_camera)<0.01 and not view.panning,"camera inputs do not interrupt deck dragging")
	var end: Vector2=view.global_position+view._to_screen(world+Vector2(0,0.25))
	motion(end,end-cursor,MOUSE_BUTTON_MASK_LEFT)
	mouse(end,MOUSE_BUTTON_LEFT,false)
	await settle()
	check(editor.current_json()!=before and editor.undo_stack.size()==1,"deck edits still form one action")
	check(editor.undo() and editor.current_json()==before,"deck undo keeps previous hull")
	print("ACCEPTANCE VIEW NAVIGATION: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
