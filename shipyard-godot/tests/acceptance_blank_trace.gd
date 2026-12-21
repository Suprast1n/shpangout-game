extends Node
## Начать на пустом стапеле: подложка, ручные точки, каркас, сохранение.
var editor
var view
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("BLANK TRACE: ",label," ",value)
	ok = ok and value

func settle() -> void:
	for i in 4:
		await get_tree().process_frame

func click(local: Vector2) -> void:
	for down in [true,false]:
		var event := InputEventMouseButton.new()
		event.button_index=MOUSE_BUTTON_LEFT
		event.position=view.global_position+local
		event.pressed=down
		get_viewport().push_input(event,true)

func exercise() -> void:
	var tree := get_tree()
	tree.root.size=Vector2i(1600,900)
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	editor=tree.current_scene
	check(editor.load_preset("Пустой стапель"),"empty slipway")
	view=editor._view
	check(editor.start_blueprint.visible and not editor.view_choice.is_item_disabled(0),"starts before frames")
	editor.start_blueprint.pressed.emit()
	await settle()
	check(view.mode==0 and editor.underlay.visible and view._scale>1.0,"empty projection shows a usable image plane")
	var stem := "user://trace-test-"+str(Time.get_ticks_usec())
	var png := stem+".png"
	var project := stem+".json"
	var image := Image.create(600,400,false,Image.FORMAT_RGB8)
	image.fill(Color("#F5EFE1"))
	image.fill_rect(Rect2i(299,0,2,400),Color.BLACK)
	image.fill_rect(Rect2i(0,299,600,2),Color.BLACK)
	image.save_png(png)
	check(editor.underlay.import_file(png),"import before frames")
	await settle()
	var underlay = editor.underlay
	underlay.length_m.value=10.
	await settle()
	click(underlay.mapping()*Vector2(-100,0))
	click(underlay.mapping()*Vector2(100,0))
	underlay.calibrate()
	await settle()
	check(underlay.calibrated and is_equal_approx(underlay.metres,0.05),"calibrate blank view")
	click(underlay.mapping()*Vector2(0,100))
	await settle()
	check(underlay.center.distance_to(Vector2(0,5))<0.0001,"align origin on blank view")
	underlay.locked.button_pressed=true
	var saved_image: Dictionary=underlay.snapshot()
	check(editor.save_to(project) and editor.load_from(project) and editor.hull.frames.is_empty() and underlay.snapshot()==saved_image,"blank project saves and restores the calibrated image")
	await settle()
	var empty: String=editor.current_json()
	editor.set_snap(0.1)
	editor.trace_toggle.button_pressed=true
	await settle()
	click(view._to_screen(Vector2(0.02,0.1)))
	click(view._to_screen(Vector2(-1,0.2)))
	check(view.trace_points.size()==1 and view.trace_points[0].x==0,"keel on centerline; wrong half rejected")
	for p in [Vector2(1,0.2),Vector2(1.6,0.5),Vector2(2,1.1),Vector2(2.2,2),Vector2(2.1,3)]:
		click(view._to_screen(p))
	check(view.trace_points.size()==6 and not editor.trace_commit.disabled and editor.current_json()==empty,"six clicks preview only")
	check(editor.undo() and view.trace_points.size()==5 and editor.current_json()==empty,"undo removes last draft point")
	click(view._to_screen(Vector2(2.1,3)))
	editor.trace_x.value=19.9
	editor.trace_pitch.value=1.5
	editor.trace_commit.pressed.emit()
	check(editor.current_json()==empty and view.trace_points.size()==6,"bad station preserves draft")
	editor.trace_x.value=-2
	editor.trace_pitch.value=1.5
	editor.trace_commit.pressed.emit()
	var frames: Array=editor.hull.frames
	if frames.size()!=2:
		printerr(editor._status.text)
		tree.quit(1)
		return
	check(frames[0].station==-2.0 and frames[1].station==-0.5 and frames[0].section==frames[1].section and frames[0].section.size()==11,"two stations from the mirrored contour")
	check(not editor.hull.lofted_shell and editor.undo_stack.size()==1 and underlay.snapshot()==saved_image,"unplated frames in one undo step; underlay unchanged")
	check(editor.undo() and editor.current_json()==empty and underlay.snapshot()==saved_image,"undo returns to blank drawing")
	check(editor.redo() and editor.hull.frames.size()==2,"redo restores both frames")
	editor.set_snap(0.1)
	check(editor.move_point(1,2,Vector2(1.8,0.5)) and editor.hull.frames[0].section!=editor.hull.frames[1].section,"second frame can be edited independently")
	check(editor.add_frame() and editor.hull.frames.size()==3,"extend with existing frame tools")
	editor.plate_button.pressed.emit()
	check(editor.hull.lofted_shell and editor.save_to(project) and editor.load_from(project) and underlay.snapshot()==saved_image,"plate, save and reopen the same project")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(png))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(project))
	print("ACCEPTANCE BLANK TRACE: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
