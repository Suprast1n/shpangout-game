extends Node

const Units := preload("res://scripts/bench/length_units.gd")
var e
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("EDITOR CONTROLS: ",label," ",value)
	ok = ok and value

func settle() -> void:
	for i in 4:
		await get_tree().process_frame

func mouse(at: Vector2, down: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index=MOUSE_BUTTON_LEFT
	event.position=at
	event.pressed=down
	get_viewport().push_input(event,true)

func motion(at: Vector2, shift := true) -> void:
	var event := InputEventMouseMotion.new()
	event.position=at
	event.shift_pressed=shift
	event.button_mask=MOUSE_BUTTON_MASK_LEFT
	get_viewport().push_input(event,true)

func exercise() -> void:
	var tree := get_tree()
	tree.root.size = Vector2i(1600,900)
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	e=tree.current_scene
	if e.ship==null:
		check(false,"ShipSim loads")
		tree.quit(1)
		return
	e._set_imperial(false)
	e.load_preset("Килевой катер · проба")
	e._set_mode(0)
	e.set_snap(0.01)
	e.select_frame(4)
	e._edit_plan({"kind":"point","frame":4,"point":2,"x":0.623,"y":0.713,"symmetry":true})
	await settle()
	var v: Control=e._view
	var fixture: Dictionary=e.hull.frames[4].section[2].duplicate()
	var before: String=e.current_json()
	var pix: Vector2=v.global_position+v._to_screen(Vector2(fixture.x,fixture.y))
	mouse(pix,true)
	motion(pix+Vector2(35,-7))
	motion(pix+Vector2(55,-38))
	mouse(pix+Vector2(55,-38),false)
	var after: Dictionary=e.hull.frames[4].section[2]
	check(after.y==fixture.y and after.x>fixture.x,"2D Shift locks original off-grid height")
	e.undo()
	check(e.current_json()==before,"Shift drag is one undo")
	await settle()
	mouse(pix,true)
	motion(pix+Vector2(4,-22))
	mouse(pix+Vector2(4,-22),false)
	after=e.hull.frames[4].section[2]
	check(after.x==fixture.x and after.y>fixture.y,"2D Shift vertical keeps off-grid width")
	e.undo()
	e._set_mode(4)
	await settle()
	var stage = e.bench.stage
	var handles = stage.handles
	handles.toggle.button_pressed=true
	await settle()
	var p3: Vector2=handles._project(handles.frame,2)
	var moved: Vector2=stage.camera.unproject_position(Vector3(handles.frame.station,fixture.y+0.02,-fixture.x-0.18))
	mouse(stage.global_position+p3,true)
	motion(stage.global_position+moved)
	mouse(stage.global_position+moved,false)
	after=e.hull.frames[4].section[2]
	check(after.y==fixture.y and after.x>fixture.x,"3D Shift locks original off-grid height")
	e.undo()
	e._set_mode(0)
	await settle()
	before=e.current_json()
	var step_before: float=e.snap_step
	e._set_imperial(true)
	check(e.current_json()==before and step_before==e.snap_step,"switch leaves geometry and current snap intact")
	check(e.snap_menu.get_item_text(0).contains("\"") and Units.length(Units.FOOT*12)=="12' 0\"","imperial scale and labels")
	check(is_equal_approx(Units.parse_imperial("6' 2 1/2\""),1.8923)
		and is_equal_approx(Units.parse_imperial("-2′ 3″"),-0.6858)
		and is_nan(Units.parse_imperial("5/0")), "signed feet, fractional inches, invalid entry")
	var field: SpinBox=e.trace_x
	var entry: LineEdit=field.get_child(field.get_child_count()-1)
	entry.text="6' 2 1/2\""
	entry.text_submitted.emit(entry.text)
	check(is_equal_approx(field.value,1.8923) and entry.visible and not field.get_line_edit().visible,"imperial field edits the physical value")
	var signed_before: float=field.value
	entry.text="16/0"
	entry.text_submitted.emit(entry.text)
	check(field.value==signed_before,"invalid text leaves the physical value intact")
	e.load_preset("Пустой стапель")
	e._set_mode(4)
	var frames=e.bench.frames
	frames.fold.folded=false
	await settle()
	var length: SpinBox=frames.fields.length
	var length_entry: LineEdit=length.get_child(length.get_child_count()-1)
	length_entry.text="40'"
	length_entry.text_submitted.emit(length_entry.text)
	check(is_equal_approx(length.value,1219) and not frames.keel_button.disabled,"frame fields feed original centimetre model")
	frames.keel_button.pressed.emit()
	await settle()
	var dialog: Window=frames.dialog
	var content: VBoxContainer=frames.curve.get_parent()
	var grip: Button=content.get_child(1)
	var old_size: Vector2i=dialog.size
	var old_pos: Vector2i=dialog.position
	frames.curve.rise[1]=0.3
	var press := InputEventMouseButton.new()
	press.button_index=MOUSE_BUTTON_LEFT
	press.pressed=true
	press.position=grip.get_global_rect().get_center()
	dialog.push_input(press,true)
	var drag := InputEventMouseMotion.new()
	drag.button_mask=MOUSE_BUTTON_MASK_LEFT
	drag.position=press.position+Vector2(-94,56)
	drag.relative=Vector2(-94,56)
	dialog.push_input(drag,true)
	await settle()
	check(dialog.visible and dialog.size.x>old_size.x and dialog.size.y>old_size.y
		and absf(float(dialog.size.x)/dialog.size.y-float(old_size.x)/old_size.y)<0.02,
		"bottom-left grip enlarges both dimensions proportionally")
	check(dialog.position.y==old_pos.y and dialog.position.x+dialog.size.x==old_pos.x+old_size.x
		and frames.curve.rise[1]==0.3,"resize keeps top-right anchor and the keel trace")
	e._set_imperial(false)
	print("ACCEPTANCE EDITOR CONTROLS: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
