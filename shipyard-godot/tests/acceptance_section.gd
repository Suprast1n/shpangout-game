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
	var hydro: String=e.ship.design_hydro_report(before)
	var trial: Dictionary=e.run_probe(1.0)
	await sheet()
	check(trial.ok and trial==e.run_probe(1.0),"identical physics after 120 ticks")
	check(e.current_json()==before and e.ship.design_hydro_report(e.current_json())==hydro,"geometry and hydro unchanged")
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
	check(registered(),"registration after zoom")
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
	check(registered(),"registration after undo and switching")
	click(e.fit_section.get_global_rect().get_center())
	for i in 3:
		await tree.process_frame
	check(is_equal_approx(v._scale,initial) and before==e.current_json() and e.redo_stack.size()==1,"fit does not alter history")
	await transfer(trial)
	check(e.current_json()==before and e.ship.design_hydro_report(e.current_json())==hydro,"reopened hydro and hull unchanged")
	print("ACCEPTANCE SECTION: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)

func sheet() -> void:
	var image := Image.create(600,400,false,Image.FORMAT_RGB8)
	image.fill(Color("eee7cf"))
	var ink := Color("24405e")
	image.fill_rect(Rect2i(299,0,2,400),ink)
	image.fill_rect(Rect2i(0,319,600,2),ink)
	image.fill_rect(Rect2i(200,69,201,3),ink)
	for x in [200,400]:
		image.fill_rect(Rect2i(x-1,58,3,25),ink)
	for x in range(-120,121):
		var z := roundi(55+absf(x)*0.18+x*x*0.004)
		image.fill_rect(Rect2i(300+x,320-z,1,2),ink)
	var dir := "user://sheet_"+str(Time.get_ticks_usec())
	DirAccess.make_dir_recursive_absolute(dir+"/copy")
	var png := dir+"/test.png"
	var jpg := dir+"/test.jpg"
	image.save_png(png)
	image.save_jpg(jpg)
	var u=e.underlay
	e.underlay_toggle.button_pressed=true
	for i in 4:
		await get_tree().process_frame
	check(u.import_file(jpg) and u.import_file(png),"import JPEG and PNG")
	for i in 4:
		await get_tree().process_frame
	var a: Vector2=v.global_position+u.mapping()*Vector2(-100,-130)
	var b: Vector2=v.global_position+u.mapping()*Vector2(100,-130)
	click(a)
	click(a)
	check(u.apply.disabled,"reject zero segment")
	click(b)
	u.length_m.value=2
	click(u.apply.get_global_rect().get_center())
	check(is_equal_approx(u.metres,0.01) and (u.mapping()*Vector2(-100,-130)).distance_to(a-v.global_position)<0.01,"2 m calibration pinned at first point")
	for i in 4:
		await get_tree().process_frame
	u.angle.value=3
	var basis: Transform2D=u.mapping()
	check(is_equal_approx(basis.x.length(),basis.y.length()) and absf(basis.get_rotation()-deg_to_rad(3))<0.00001,"uniform rotation")
	u.reset_tool(u.Tool.MOVE)
	var prev: Vector2=u.center
	drag(v.global_position+v.size*0.5)
	check(prev.distance_to(u.center)>0.001,"move image")
	u.angle.value=0
	u.reset_tool(u.Tool.ALIGN)
	click(v.global_position+u.mapping()*Vector2(0,120))
	check((u.mapping()*Vector2(0,120)).distance_to(v._origin)<0.01,"align centreline and baseline")
	u.opacity.value=63
	u.shown.button_pressed=false
	check(u.tools.disabled,"hidden sheet inactive")
	u.shown.button_pressed=true
	u.locked.button_pressed=true
	check(not u.angle.editable and u.tools.disabled,"lock")
	var p: Vector2=v.global_position+v.size*0.5
	mouse(p,3,true)
	var motion := InputEventMouseMotion.new()
	motion.position=p+Vector2(14,9)
	motion.relative=Vector2(14,9)
	motion.button_mask=MOUSE_BUTTON_MASK_MIDDLE
	var old: Vector2=v._origin
	get_viewport().push_input(motion,true)
	mouse(motion.position,3,false)
	check(v._origin.distance_to(old+motion.relative)<0.01 and registered(),"pan keeps registration")
	project_dir=dir

var project_dir := ""

func registered() -> bool:
	return (e.underlay.mapping()*Vector2(5,64)).distance_to(v._to_screen(Vector2(0.05,0.56)))<0.02

func transfer(trial: Dictionary) -> void:
	var u=e.underlay
	u.locked.button_pressed=false
	u.angle.value=-1.25
	u.locked.button_pressed=true
	var state: Dictionary=u.snapshot()
	var mark: Vector2=u.mapping()*Vector2(5,64)
	var geometry: String=e.current_json()
	var path := project_dir+"/ship.json"
	var moved := project_dir+"/copy/moved.json"
	check(e.save_to(path) and DirAccess.rename_absolute(path,moved)==OK,"move JSON alone")
	for file in ["test.jpg","test.png"]:
		DirAccess.remove_absolute(project_dir+"/"+file)
	e.load_preset("Баржа")
	check(u.texture==null and e.load_from(moved),"open moved project")
	for i in 4:
		await get_tree().process_frame
	var restored: Dictionary=u.snapshot()
	var scale_before: float=state.get("metres")
	state.erase("metres")
	restored.erase("metres")
	check(u.texture!=null and restored==state and absf(u.metres-scale_before)<1e-12 and
		(u.mapping()*Vector2(5,64)).distance_to(mark)<0.01,"portable image, scale and registration")
	check(e.current_json()==geometry and trial==e.run_probe(1.0),"moved project physics")
	var missing := FileAccess.get_file_as_string(moved).replace(state.image,"")
	check(e.load_json(missing) and u.texture==null and "Подложка" in e._status.text,"missing image warning")
	DirAccess.remove_absolute(moved)
	DirAccess.remove_absolute(project_dir+"/copy")
	DirAccess.remove_absolute(project_dir)
