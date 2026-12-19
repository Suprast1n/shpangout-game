extends Node
## Полный урок: открыть носовой чертёж, довести форму, поставить листы и сохранить.
const TITLE := "Лайнер · по чертежу"
const SNAP := 0.01
var editor
var ok := true

func _ready() -> void:
	run.call_deferred()

func check(value: bool, label: String) -> void:
	print("LINER LESSON: ",label," ",value)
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

func key(code: Key, shift := false) -> void:
	for down in [true,false]:
		var event := InputEventKey.new()
		event.ctrl_pressed=true
		event.shift_pressed=shift
		event.keycode=code
		event.physical_keycode=code
		event.pressed=down
		get_viewport().push_input(event,true)

func drag_point(point: int, target: Vector2) -> void:
	var v = editor._view
	var start: Vector2=v.global_position+v._to_screen(v._v2(editor.hull.frames[48].section[point]))
	var end: Vector2=v.global_position+v._to_screen(target)
	mouse(start,MOUSE_BUTTON_LEFT,true)
	var move := InputEventMouseMotion.new()
	move.position=end
	move.button_mask=MOUSE_BUTTON_MASK_LEFT
	get_viewport().push_input(move,true)
	mouse(end,MOUSE_BUTTON_LEFT,false)

func has_flat_top(mesh: ArrayMesh) -> bool:
	var a: Array=mesh.surface_get_arrays(0)
	var positions: PackedVector3Array=a[Mesh.ARRAY_VERTEX]
	var indices: PackedInt32Array=a[Mesh.ARRAY_INDEX]
	if indices.is_empty():
		for j in range(0,positions.size(),3):
			if absf(positions[j].y-18)<0.0001 and absf(positions[j+1].y-18)<0.0001 and absf(positions[j+2].y-18)<0.0001:
				return true
	for j in range(0,indices.size(),3):
		if absf(positions[indices[j]].y-18)<0.0001 and absf(positions[indices[j+1]].y-18)<0.0001 and absf(positions[indices[j+2]].y-18)<0.0001:
			return true
	return false

func run() -> void:
	var tree := get_tree()
	tree.root.size=Vector2i(1600,900)
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	editor=tree.current_scene
	if not editor.load_preset(TITLE):
		printerr(editor._status.text)
		tree.quit(1)
		return
	await settle()
	var frames: Array=editor.hull.frames.duplicate(true)
	var view = editor._view
	check(frames.size()==55 and frames[-1].station-frames[0].station==270.0,"one 270 metre hull")
	check(editor.hull.sheets.size()==80 and is_zero_approx(editor.hull.sheets[str(46*11)][1]),"40 metre bow without plating")
	var underlay: Dictionary=editor.underlay.snapshot()
	check(underlay.get("locked",false) and underlay.get("calibrated",false) and is_equal_approx(underlay.get("metres",0),0.025),"embedded 10 metre ruler")
	check(editor.selected_frame==48 and editor.view_choice.selected==0 and view.neighbors,"opens on the middle bow section")
	if DisplayServer.get_name()!="headless" and OS.has_environment("LINER_SECTION_CAPTURE"):
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(OS.get_environment("LINER_SECTION_CAPTURE"))
	var before: String=editor.current_json()
	var focus: Vector2=view.global_position+view._to_screen(Vector2(5,1))
	for i in 4:
		mouse(focus,MOUSE_BUTTON_WHEEL_UP,true)
		mouse(focus,MOUSE_BUTTON_WHEEL_UP,false)
	await settle()
	for spec in [[1,Vector2(4.77,0.36)],[2,Vector2(6.74,1.62)]]:
		var index: int=spec[0]
		var target: Vector2=spec[1]
		var prior: String=editor.current_json()
		drag_point(index,target)
		var changed: String=editor.current_json()
		check(changed!=prior and view._v2(editor.hull.frames[48].section[index]).distance_to(target)<SNAP,"drag bow point "+str(index))
		key(KEY_Z)
		check(editor.current_json()==prior,"undo bow point "+str(index))
		key(KEY_Z,true)
		check(editor.current_json()==changed,"redo bow point "+str(index))
	check(editor.hull.frames[47]==frames[47] and editor.hull.frames[49]==frames[49],"neighbor sections remain unchanged")
	check(before!=editor.current_json() and underlay==editor.underlay.snapshot(),"only hull edit changes project geometry")
	var panels: Array=[]
	for bay in range(46,54):
		for row in 11:
			if row!=5:
				panels.append([bay,row])
	editor._set_mode(4)
	await settle()
	editor._edit_plan({"kind":"sheet","frame":46,"panels":panels,"material":1,"mm":22})
	await settle()
	check(editor.hull.sheets.size()==80 and editor.hull.sheets[str(53*11+10)][1]==22,"bow panels installed")
	var mesh: ArrayMesh=editor.bench.stage.shell.mesh
	check(mesh!=null and not has_flat_top(mesh),"rendered steel shell leaves the top open")
	var handles=editor.bench.stage.handles
	var a: PackedVector3Array=handles._sheet_quad(47,2)
	var b: PackedVector3Array=handles._sheet_quad(48,2)
	check(a[2].is_equal_approx(b[1]) and a[3].is_equal_approx(b[0]),"neighboring panels share the edited edge")
	if DisplayServer.get_name()!="headless" and OS.has_environment("LINER_HULL_CAPTURE"):
		var stage = editor.bench.stage
		stage.camera.look_at_from_position(Vector3(152,29,-35),Vector3(111,8,0))
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(OS.get_environment("LINER_HULL_CAPTURE"))
	var path := ProjectSettings.globalize_path("user://liner-lesson-test-"+str(Time.get_ticks_usec())+".json")
	check(editor.save_to(path),"initial save")
	var staged: String=editor.current_json()
	editor._set_mode(0)
	editor.select_frame(48)
	check(editor.move_point(48,1,Vector2(4.79,0.36)),"additional edit before Ctrl+S")
	var expected: String=editor.current_json()
	key(KEY_S)
	await settle()
	check(expected!=staged and editor.load_from(path) and editor.current_json()==expected and editor.underlay.snapshot()==underlay,"Ctrl+S and reopen preserve hull, plates and underlay")
	DirAccess.remove_absolute(path)
	print("ACCEPTANCE LINER LESSON: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
