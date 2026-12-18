extends Node

var e
var v
var ok := true

func _ready() -> void:
	run.call_deferred()

func check(value: bool, label: String) -> void:
	print("SECTION: ",label," ",value)
	ok = ok and value

func mouse(p: Vector2, button: int, down: bool) -> void:
	var event := InputEventMouseButton.new()
	event.position=p
	event.button_index=button
	event.pressed=down
	get_viewport().push_input(event,true)

func click(p: Vector2) -> void:
	mouse(p,1,true)
	mouse(p,1,false)

func key(code: Key, shift := false) -> void:
	for down in [true,false]:
		var event := InputEventKey.new()
		event.shift_pressed=shift
		event.ctrl_pressed=true
		event.physical_keycode=code
		event.keycode=code
		event.pressed=down
		get_viewport().push_input(event,true)

func drag(p: Vector2) -> void:
	mouse(p,1,true)
	for i in range(1,5):
		var event := InputEventMouseMotion.new()
		event.position=p+Vector2(3,-1)*i
		event.button_mask=MOUSE_BUTTON_MASK_LEFT
		get_viewport().push_input(event,true)
	mouse(p+Vector2(12,-4),1,false)

func button(title: String) -> Vector2:
	for b in e.find_children("*","Button",true,false):
		if b.text==title:
			return b.get_global_rect().get_center()
	return Vector2.ZERO

func run() -> void:
	var tree := get_tree()
	tree.root.size=Vector2i(1600,900)
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	e=tree.current_scene
	e.load_preset("Килевой катер · проба")
	# Closely spaced bow handles on both sides of the keel.
	e.set_snap(0.01)
	for i in [6,7,8]:
		check(e.move_point(i,1,Vector2(0.05+0.03*(7-i),0.56)),"bow fixture %d" % i)
	check(e.load_json(e.current_json()),"valid bow fixture")
	var fixture: Dictionary=e.hull.duplicate(true)
	e._set_mode(0)
	e.set_snap(0.01)
	e.select_frame(7)
	v=e._view
	for i in 5:
		await tree.process_frame
	var before: String=e.current_json()
	var point: Vector2=v._v2(e.hull.frames[7].section[1])
	var p: Vector2=v.global_position+v._to_screen(point)
	click(e.neighbors.get_global_rect().get_center())
	check(v.neighbors,"neighbors enabled")
	var initial: float=v._scale
	var anchor: Vector2=p-v.global_position
	for i in 10:
		mouse(p,MOUSE_BUTTON_WHEEL_UP,true)
		mouse(p,MOUSE_BUTTON_WHEEL_UP,false)
	await tree.process_frame
	await tree.process_frame
	if OS.has_environment("SECTION_CAPTURE") and DisplayServer.get_name()!="headless":
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(OS.get_environment("SECTION_CAPTURE"))
	var zoom: float=v._scale
	var origin: Vector2=v._origin
	check(zoom>initial*8.0 and v._to_screen(point).distance_to(anchor)<0.01 and before==e.current_json() and e.undo_stack.is_empty(),"cursor anchor and unchanged hull")
	var ghost: Vector2=v.global_position+v._to_screen(v._v2(e.hull.frames[6].section[1]))
	drag(ghost)
	check(e.selected_frame==7 and e.current_json()==before and e.undo_stack.is_empty(),"neighbor read only")
	drag(p)
	var after: String=e.current_json()
	check(e.hull.frames[7].section[1]!=fixture.frames[7].section[1] and e.hull.frames[7].section[0]==fixture.frames[7].section[0] and e.hull.frames[6]==fixture.frames[6] and e.hull.frames[8]==fixture.frames[8],"only middle frame changed")
	check(before!=after and e.undo_stack.size()==1,"one drag")
	key(KEY_Z)
	check(e.current_json()==before and e.undo_stack.is_empty(),"Ctrl+Z immediately after release")
	key(KEY_Z,true)
	check(e.current_json()==after,"Ctrl+Shift+Z")
	click(button("↶ Отмена"))
	check(e.current_json()==before,"button undo")
	click(button("↷ Повтор"))
	check(e.current_json()==after,"button redo")
	key(KEY_Z)
	check(e.current_json()==before,"Ctrl+Z")
	click(p)
	check(e.undo_stack.is_empty() and e.redo_stack.size()==1,"click keeps redo")
	key(KEY_Y)
	check(e.current_json()==after,"Ctrl+Y")
	key(KEY_Z)
	e._frame_spin.value=8
	for i in 3:
		await tree.process_frame
	check(e.selected_frame==8 and before==e.current_json() and is_equal_approx(v._scale,zoom) and v._origin.distance_to(origin)<0.01,"last bow frame keeps view")
	e._frame_spin.value=6
	for i in 3:
		await tree.process_frame
	check(e.selected_frame==6 and v._origin.distance_to(origin)<0.01,"previous frame keeps view")
	click(e.fit_section.get_global_rect().get_center())
	for i in 3:
		await tree.process_frame
	check(is_equal_approx(v._scale,initial) and before==e.current_json() and e.redo_stack.size()==1,"fit does not alter history")
	print("ACCEPTANCE SECTION: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
