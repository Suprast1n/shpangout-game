extends Node
## PNG/JPG в разных видах; станции по щелчку; обе картинки хранятся в проекте.
var editor
var view
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("PROFILE UNDERLAY: ",label," ",value)
	ok = ok and value

func settle() -> void:
	for i in 4:
		await get_tree().process_frame

func mouse(button: MouseButton, local: Vector2, down: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index=button
	event.position=view.global_position+local
	event.pressed=down
	get_viewport().push_input(event,true)

func click(local: Vector2) -> void:
	mouse(MOUSE_BUTTON_LEFT,local,true)
	mouse(MOUSE_BUTTON_LEFT,local,false)

func same_image(a: Dictionary,b: Dictionary) -> bool:
	if a.size()!=b.size():
		return false
	for k in a:
		if typeof(a[k])==TYPE_FLOAT:
			if not is_equal_approx(a[k],b.get(k,INF)):
				return false
		elif a[k]!=b.get(k):
			return false
	return true

func exercise() -> void:
	var tree := get_tree()
	tree.root.size=Vector2i(1600,900)
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	editor=tree.current_scene
	view=editor._view
	check(editor.load_preset("Пустой стапель") and not editor.view_choice.is_item_disabled(1),"profile available before first frame")
	editor._set_mode(1)
	editor.underlay_toggle.button_pressed=true
	await settle()
	var empty: String=editor.current_json()
	var stem := "user://profile-underlay-"+str(Time.get_ticks_usec())
	var jpg := stem+".jpg"
	var png := stem+".png"
	var project := stem+".json"
	var image := Image.create(600,180,false,Image.FORMAT_RGB8)
	image.fill(Color("#F5EFE1"))
	image.fill_rect(Rect2i(0,139,600,2),Color.BLACK)
	image.save_jpg(jpg)
	image.save_png(png)
	var profile = editor.profile_underlay
	check(profile.visible and not editor.underlay.visible and profile.import_file(jpg),"separate profile image from JPG")
	await settle()
	profile.length_m.value=20.0
	click(profile.mapping()*Vector2(-100,0))
	click(profile.mapping()*Vector2(100,0))
	profile.apply.pressed.emit()
	await settle()
	check(profile.calibrated and is_equal_approx(profile.metres,0.1),"calibrated 200 px = 20 m")
	click(profile.mapping()*Vector2(0,50))
	profile.opacity.value=33.0
	profile.locked.button_pressed=true
	await settle()
	check(profile.center.distance_to(Vector2(0,5))<0.0001,"longitudinal zero on baseline")
	var anchor: Vector2=view._to_screen(Vector2(-4,0))
	mouse(MOUSE_BUTTON_WHEEL_UP,anchor,true)
	await settle()
	check(view._to_world(anchor).distance_to(Vector2(-4,0))<0.0001,"profile zoom is anchored")
	var start: Vector2=view.size*0.5
	mouse(MOUSE_BUTTON_MIDDLE,start,true)
	var motion := InputEventMouseMotion.new()
	motion.position=view.global_position+start+Vector2(40,25)
	motion.relative=Vector2(40,25)
	motion.button_mask=MOUSE_BUTTON_MASK_MIDDLE
	get_viewport().push_input(motion,true)
	mouse(MOUSE_BUTTON_MIDDLE,start+motion.relative,false)
	await settle()
	check(view._to_screen(Vector2(-4,0)).distance_to(anchor+motion.relative)<0.0001,"pan moves image and station coordinates together")
	var saved_view_center: Vector2=view._to_world(view.size*0.5)
	var saved_view_scale: float=view._scale
	editor.set_snap(0.1)
	editor.station_pick.button_pressed=true
	click(view._to_screen(Vector2(-4,0)))
	check(editor.trace_x.value==-4.0 and editor.current_json()==empty,"pick starting station without changing hull")
	editor._set_mode(0)
	await settle()
	check(editor.underlay.visible and not profile.visible and editor.underlay.import_file(png),"body gets its own PNG")
	editor.underlay.locked.button_pressed=true
	var body_state: Dictionary=editor.underlay.snapshot()
	var profile_state: Dictionary=profile.snapshot()
	editor.trace_toggle.button_pressed=true
	await settle()
	for p in [Vector2(0,0),Vector2(1,0.2),Vector2(1.6,0.5),Vector2(2,1.1),Vector2(2.2,2),Vector2(2.1,3)]:
		click(view._to_screen(p))
	editor.trace_commit.pressed.emit()
	check(editor.hull.frames.size()==2,"created pair using the section view")
	if editor.hull.frames.size()!=2:
		tree.quit(1)
		return
	check(editor.hull.frames[0].station==-4.0 and editor.hull.frames[1].station==-2.5,"picked X applied to first frame")
	editor._set_mode(1)
	editor.select_frame(0)
	await settle()
	check(view._to_world(view.size*0.5).distance_to(saved_view_center)<0.0001 and is_equal_approx(view._scale,saved_view_scale),"switching back restores profile navigation")
	var before: String=editor.current_json()
	editor.station_pick.button_pressed=true
	click(view._to_screen(Vector2(-5,0)))
	check(editor.hull.frames[0].station==-5.0 and editor.hull.frames[1].station==-2.5,"click moves only selected frame even when image is locked")
	check(editor.undo() and editor.current_json()==before and profile.snapshot()==profile_state,"one undo restores station without touching image")
	check(editor.redo() and editor.hull.frames[0].station==-5.0,"redo restores clicked station")
	var after: String=editor.current_json()
	check(editor.save_to(project),"project with both images saved")
	for path in [png,jpg]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	check(editor.load_from(project) and editor.current_json()==after and same_image(profile_state,profile.snapshot()) and same_image(body_state,editor.underlay.snapshot()),"both images reopen without separate files")
	var corrupted_profile: Dictionary=profile_state.duplicate()
	corrupted_profile.metres=-1.0
	var images := JSON.stringify({"profile_underlay":corrupted_profile,"section_underlay":body_state},"",true,true)
	var broken_json := after.left(after.rfind("}"))+", "+images.substr(1)
	check(editor.load_json(broken_json) and editor.current_json()==after and not profile.texture and same_image(body_state,editor.underlay.snapshot()),"broken side image does not prevent opening the hull or body image")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(project))
	print("ACCEPTANCE PROFILE UNDERLAY: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
