extends Node
## Стапель → киль → форма → шпангоуты и стрингеры → обшивка → спуск и прогулка.
func _ready() -> void:
	run.call_deferred()

func _check(condition: bool,label: String) -> bool:
	print("SHAPED: ",label,": ",condition)
	return condition

func _has_deck_triangle(mesh: ArrayMesh, top: float) -> bool:
	var arrays: Array = mesh.surface_get_arrays(0)
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	for i in range(0,indices.size(),3):
		if absf(vertices[indices[i]].y-top)<0.0001 and absf(vertices[indices[i+1]].y-top)<0.0001 and absf(vertices[indices[i+2]].y-top)<0.0001:
			return true
	return false

func run() -> void:
	var tree := get_tree()
	if DisplayServer.get_name()=="headless":
		tree.root.content_scale_size = Vector2i(1280,720)
		tree.root.size = Vector2i(1280,720)
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor = tree.current_scene
	var ok := _check(editor.load_preset("Пустой стапель"),"empty slipway")
	var bench = editor.bench
	var frames = bench.frames
	frames.fold.folded=false
	frames.refresh()
	frames.keel_button.pressed.emit()
	await tree.process_frame
	var curve = frames.curve
	var press := InputEventMouseButton.new()
	press.button_index = MOUSE_BUTTON_LEFT
	press.pressed = true
	press.position = Vector2(curve.size.x-24,36+(curve.size.y-78)*0.25)
	curve._gui_input(press)
	frames.dialog.hide()
	frames.dialog.confirmed.emit()
	if not _check(editor.hull.get("profiled_keel",false) and bench.data.blocks.is_empty()
			and editor.hull.frames[-1].section[0].y>editor.hull.frames[0].section[0].y
			and bench.stage.frame_profiles.get_children().filter(func(node): return node is MultiMeshInstance3D).size()==2,"draw keel before building frames without duplicate straight block"):
		printerr(editor._status.text)
		tree.quit(1)
		return
	editor.plate_button.pressed.emit()
	ok = _check(not editor.refresh_panel().is_empty() and editor.undo() and editor.undo(),"plate curved frame and undo to empty slipway") and ok
	editor._set_mode(4)
	frames.fold.folded=false
	frames.refresh()
	frames.shape.pressed.emit()
	if not _check(editor.hull.get("lofted_shell")==false and editor.hull.frames.size()>4 and
			bench.data.blocks.size()==1 and bench.data.blocks[0].kind=="keel","one keel and editable stations"):
		printerr(editor._status.text)
		tree.quit(1)
		return
	var before: String = editor.current_json()
	ok = _check(not editor.run_probe(0.0).ok and editor.view_choice.selected==0,
		"unplated shape opens in section editor and does not float") and ok
	# В OpenGL-приёмке реально отрисовываем сетку вида «Сечение».
	if DisplayServer.get_name()!="headless":
		await tree.process_frame
		await RenderingServer.frame_post_draw
	editor._set_mode(4)
	ok = _check(bench.stage.is_shell_preview and bench.stage.shell.mesh!=null,
		"preview exists before installing the sheets") and ok
	editor.stringer_button.pressed.emit()
	ok = _check(editor.hull.lofted_stringers and bench.stage.frame_profiles.get_children().filter(func(node): return node is MultiMeshInstance3D).size()==2,
		"longitudinals follow the edited section points") and ok
	editor._edit_plan({"kind":"sheet","frame":1,"row":3,"material":1,"mm":6})
	ok = _check(editor.hull.get("sheets",{}).size()==(editor.hull.frames.size()-1)*10 and editor.undo() and not editor.hull.lofted_shell,"install first panel on open frame and undo") and ok
	editor.plate_button.pressed.emit()
	var first: Dictionary = editor.refresh_panel().duplicate()
	if not _check(not first.is_empty() and editor.hull.lofted_shell and bench.stage.has_steel_shell,
		"continuous shell is now structural and riveted"):
		printerr(editor._status.text," · ",editor.ship.last_error())
		tree.quit(1)
		return
	ok = _check(not _has_deck_triangle(bench.stage.shell.mesh,editor._depth()),
		"installed skin does not cover the open deck in the editor") and ok
	var bow: int = editor.hull.frames.size()-1
	await tree.process_frame
	await tree.process_frame
	var handles = bench.stage.handles
	var whole: String = editor.current_json()
	handles.plating.button_pressed = true
	var panel: PackedVector3Array = handles._sheet_quad(4,7)
	var press_sheet := InputEventMouseButton.new()
	press_sheet.pressed = true
	press_sheet.button_index = MOUSE_BUTTON_LEFT
	press_sheet.position = bench.stage.camera.unproject_position((panel[0]+panel[2])*0.5)
	handles.alloy.select(2)
	press_sheet.pressed = true
	bench.stage._gui_input(press_sheet)
	press_sheet.pressed = false
	bench.stage._gui_input(press_sheet)
	if not _check(editor.hull.get("sheets",{}).size()==1,"pick and remove one panel"):
		printerr(editor._status.text,handles.sheet_hit)
		tree.quit(1)
		return
	var hole: String = editor.current_json()
	handles.alloy.select(1)
	press_sheet.pressed = true
	bench.stage._gui_input(press_sheet)
	press_sheet.pressed = false
	bench.stage._gui_input(press_sheet)
	ok = _check(editor.current_json()!=hole and editor.undo() and editor.current_json()==hole and editor.undo() and editor.current_json()==whole,"replace panel and undo both changes") and ok
	handles.wear.value = 65
	ok = _check(editor.hull.get("steel_wear",0)==65 and editor.undo() and editor.current_json()==whole,"weathering roundtrip and undo") and ok
	press_sheet.pressed = true
	bench.stage._gui_input(press_sheet)
	var move_sheet := InputEventMouseMotion.new()
	move_sheet.button_mask = MOUSE_BUTTON_MASK_LEFT
	panel = handles._sheet_quad(5,8)
	move_sheet.position = bench.stage.camera.unproject_position((panel[0]+panel[2])*0.5)
	bench.stage._gui_input(move_sheet)
	ok = _check(handles.patch.size()==4 and editor.current_json()==whole,"two bays by two strakes preview") and ok
	press_sheet.pressed = false
	press_sheet.position = move_sheet.position
	bench.stage._gui_input(press_sheet)
	ok = _check(editor.hull.get("sheets",{}).size()==4 and editor.undo() and editor.current_json()==whole,"resize area with one undo") and ok
	press_sheet.ctrl_pressed = true
	press_sheet.pressed = true
	handles.split.value = 30
	var x_cut := lerpf(editor.hull.frames[5].station,editor.hull.frames[6].station,0.3)
	bench.stage._gui_input(press_sheet)
	ok = _check(absf(editor.hull.frames[6].station-x_cut)<0.00001 and editor.undo() and editor.current_json()==whole,"cut bay at 30 percent") and ok
	press_sheet.ctrl_pressed = false
	handles.contour.button_pressed = true
	bench.stage._gui_input(press_sheet)
	var cutter = handles.cutter
	cutter._preset("Трапеция")
	cutter.diameter.value = 20
	await tree.process_frame
	var corner := InputEventMouseButton.new()
	corner.button_index = MOUSE_BUTTON_LEFT
	corner.pressed = true
	corner.position = cutter._screen(cutter.points[2])
	cutter._gui_input(corner)
	var drag_corner := InputEventMouseMotion.new()
	drag_corner.button_mask = MOUSE_BUTTON_MASK_LEFT
	drag_corner.position = cutter._screen(Vector2(0.1,0.1))
	cutter._gui_input(drag_corner)
	ok = _check(cutter.dialog.get_ok_button().disabled,"crossed edges cannot be applied") and ok
	drag_corner.position = cutter._screen(Vector2(0.72,0.95))
	cutter._gui_input(drag_corner)
	ok = _check(not cutter.dialog.get_ok_button().disabled and absf(cutter.points[2].x-0.72)<0.001,"drag individual corner on panel") and ok
	cutter.dialog.hide()
	cutter._apply()
	var cut_plan: String = editor.current_json()
	ok = _check(editor.hull.get("outlines",{}).size()==1 and editor.hull.frames.size()==bow+1
		and editor.refresh_panel().displacement_t<first.displacement_t,"trapezoid with opening removes mass without adding frames") and ok
	ok = _check(editor.undo() and editor.current_json()==whole and editor.redo() and editor.current_json()==cut_plan and editor.undo(),"outline undo and redo") and ok
	handles.contour.button_pressed = false
	handles.plating.button_pressed = false
	ok = _drag_section(editor,bow) and ok
	editor.select_frame(bow)
	editor._set_mode(0)
	var original: Dictionary = editor.hull.frames[bow].section[4].duplicate()
	var h: Vector2 = Vector2(original.x+0.2,original.y)
	ok = _check(editor.move_point(bow,4,h),"move bow control point") and ok
	var modified: Dictionary = editor.refresh_panel()
	ok = _check(not modified.is_empty() and absf(first.draft_m-modified.draft_m)>0.00001
		and first.displacement_t!=modified.displacement_t,"shape changes actual draft and mass") and ok
	ok = _check(editor.undo() and editor.redo() and editor.current_json()!=before,
		"undo and redo preserve the shaped project") and ok
	# Быстрое добавление больше не дробит один пролёт на всё более тесные рамки.
	for i in 12:
		ok = editor.add_frame() and ok
	var smallest := INF
	var biggest := 0.0
	for i in range(1,editor.hull.frames.size()):
		var pitch: float = editor.hull.frames[i].station-editor.hull.frames[i-1].station
		smallest=minf(smallest,pitch)
		biggest=maxf(biggest,pitch)
	ok = _check(biggest/smallest<2.1 and bench.frames.preview.mesh==null,
		"repeated insertion distributes stations and hides the second frame preview") and ok
	editor.select_frame(2)
	var guard_before: String = editor.current_json()
	editor._on_station(editor.hull.frames[3].station + 0.1)
	ok = _check(editor.current_json()==guard_before,"manual station cannot jump across neighbouring frames") and ok
	var before_fair: String = editor.current_json()
	var first_station: float = editor.hull.frames[0].station
	var last_station: float = editor.hull.frames[-1].station
	var contours: Array = editor.hull.frames.map(func(f): return f.section)
	editor.fair_frames.pressed.emit()
	var pitch: float = (last_station-first_station)/(editor.hull.frames.size()-1)
	for i in editor.hull.frames.size():
		ok = ok and absf(editor.hull.frames[i].station-(first_station+pitch*i))<1e-8
	ok = _check(editor.hull.frames.map(func(f): return f.section)==contours and
		editor.undo() and editor.current_json()==before_fair and editor.redo(),
		"even spacing preserves contours and can be undone") and ok
	var unpainted: Dictionary = editor.refresh_panel().duplicate()
	bench.palette.color = Color("3c5791")
	bench._paint_hull(0)
	bench.palette.color = Color("924622")
	bench._paint_hull(1)
	var paint: Dictionary = JSON.parse_string(editor.current_json())
	var painted: Dictionary = editor.refresh_panel()
	ok = _check(paint.shell_paint==["3c5791","924622"] and painted==unpainted
		and bench.stage.opaque.get_shader_parameter("custom_paint"),
		"paint is saved and visible but does not affect hydrostatics") and ok
	bench.elevation.value=50
	bench.build_on_deck.pressed.emit()
	ok = _check(bench.stage.plane==bench.stage.deck_cm and bench.stage.plane_only and bench.mode==0,
		"deck snap sets the construction plane") and ok
	# Увеличение плотности применяем через кнопку вида сечений.
	editor._set_mode(0)
	var base_outline: Array = editor.hull.frames[1].section.duplicate(true)
	var edited_count: int = base_outline.size()
	var previous_refine: String = editor.current_json()
	editor.refine_points.pressed.emit()
	editor.refine_points.pressed.emit()
	var refined: Array = editor.hull.frames[1].section
	ok = _check(refined.size()==edited_count*4 and refined[8]==base_outline[2]
		and editor.refine_points.disabled and editor.undo() and editor.undo()
		and editor.current_json()==previous_refine and editor.redo() and editor.redo(),
		"matching control points refine twice without moving old points") and ok
	# Проверяем настоящий новый узел, а не только число элементов в JSON.
	var finer: Dictionary = editor.hull.frames[1].section[7]
	editor.set_snap(0.01)
	ok = _check(editor.move_point(1,7,Vector2(finer.x+0.07,finer.y)),
		"new control point takes a manual edit") and ok
	# Сглаживание работает с настоящим контуром, а не с шейдером.
	var before_fairing: String = editor.current_json()
	var stern_before: Dictionary = editor.hull.frames[0].duplicate(true)
	var nose_before: Dictionary = editor.hull.frames[-1].duplicate(true)
	var inside_before: Dictionary = editor.hull.frames[1].duplicate(true)
	editor.fair_hull.pressed.emit()
	var after_fairing: String = editor.current_json()
	ok = _check(after_fairing!=before_fairing and
		editor.hull.frames[1].section!=inside_before.section and
		editor.hull.frames[1].section[0]==inside_before.section[0] and
		editor.hull.frames[0]==stern_before and editor.hull.frames[-1]==nose_before and
		editor.undo() and editor.current_json()==before_fairing and editor.redo(),
		"fairing changes the real contours, preserves ends and supports undo") and ok
	# Настил сделан обычным блоком рабочего чертежа, а не в подменной сцене.
	var data: Dictionary = bench.data.duplicate(true)
	var floor: Dictionary = data.blocks[0].duplicate(true)
	floor.merge({"id":200,"kind":"block","name":"Испытательный настил","at":[-100,-65,65],
		"size":[200,130,10],"axes":[1,2,3]},true)
	data.blocks.append(floor)
	bench._commit(data)
	var before_row: String=editor.current_json()
	cutter.edit(Vector2i(4,7),handles)
	cutter._preset("Целый")
	for kind in [2,3]:
		cutter._add()
		cutter.fitting.select(kind)
		cutter.shape.select(kind-2)
		cutter.breadth.value=8
		cutter.diameter.value=8
		cutter._update()
		if kind==2:
			cutter._template("Арка")
			ok = _check(cutter._valid() and cutter.profile.size()==15,"arched window") and ok
		else:
			cutter._template("По точкам")
			await tree.process_frame
			var click := InputEventMouseButton.new()
			click.button_index=MOUSE_BUTTON_LEFT
			click.pressed=true
			click.shift_pressed=true
			var path: PackedVector2Array=cutter.ring(cutter.cuts[1])
			click.position=cutter._screen((path[0]+path[1])*0.5)
			cutter._gui_input(click)
			ok = _check(cutter.profile.size()==5,"add vertex on edge") and ok
			var motion := InputEventMouseMotion.new()
			motion.button_mask=MOUSE_BUTTON_MASK_LEFT
			var start: Vector2=cutter.ring(cutter.cuts[1])[1]
			motion.position=cutter._screen(start.lerp(cutter.center,0.01))
			cutter._gui_input(motion)
			ok = _check(cutter.profile[1][1]>-1 and cutter._valid(),"drag custom vertex") and ok
			click.button_index=MOUSE_BUTTON_RIGHT
			cutter._gui_input(click)
			ok = _check(cutter.profile.size()==4,"remove custom vertex") and ok
			cutter._template("Скруглить")
			ok = _check(cutter._valid() and cutter.profile.size()==20,"rounded hatch") and ok
	cutter._select(0)
	cutter.repeat.value=2
	cutter.dialog.hide()
	cutter._apply()
	ok = _check(bench.stage.fittings.leaves.size()==4,"copy arched windows across bays") and ok
	ok = _check(editor.undo() and editor.current_json()==before_row and editor.redo(),"one undo restores row") and ok
	# Нужен настоящий настил для прогулки. Привязка плоскости его не строит.
	var deck_plan := preload("res://scripts/bench/yard_parts.gd")
	editor._edit_plan(deck_plan.deck(0,"Верхняя",editor.hull.frames[0].station,editor.hull.frames[-1].station,editor._depth(),true))
	ok = _check(not editor.hull.get("decks",[]).is_empty(),"walkable deck installed") and ok
	var launched: String = editor.current_json()
	cutter.edit(Vector2i(4,7),handles)
	cutter.repeat.value=1
	cutter._apply()
	await tree.process_frame
	cutter.dialog.hide()
	ok = _check(editor.current_json()==launched and cutter.hint.text.contains("изменённый"),"protect neighbouring outlines") and ok
	editor.find_child("LaunchAndWalk",true,false).pressed.emit()
	if tree.current_scene==editor:
		printerr(editor._status.text)
		tree.quit(1)
		return
	await tree.scene_changed
	var trial = tree.current_scene
	for i in 12:
		await tree.physics_frame
	ok = _check(trial.onboard.active and trial.hull.mesh!=null and
		trial.hull.has_node("LoftMembers") and TrialSession.blueprint==launched and
		trial.hull.material_override.get_shader_parameter("custom_paint"),
		"launch and first person use the edited shell and the actual deck") and ok
	var top: float = trial.hull.mesh.get_aabb().end.y
	ok = _check(not _has_deck_triangle(trial.hull.mesh,top),
		"launched hull also has no fictitious steel floor") and ok
	trial._toggle_pause()
	var water_before: float = trial.ship.flood_volume_m3()
	var breach: int = trial.ship.make_breach(0,0.2,0.34)
	trial.ship.advance_ticks(120)
	ok = _check(breach>=0 and trial.ship.flood_volume_m3()>water_before
		and JSON.parse_string(trial.ship.replay_verify()).ok,"shaped hull leaks through an actual breach") and ok
	var hit: bool = trial.ship.queue_impact(20.0,300.0,Vector3(0,1.5,-2.5),Vector3(0,0,-1),"shell")
	trial._steel_state()
	var dent: Vector4 = trial.skin_steel.get_shader_parameter("dent")
	ok = _check(hit and dent.is_equal_approx(Vector4(0,2.5,1.5,1)),"last impact reaches plating in ship coordinates") and ok
	var mounted: Array = JSON.parse_string(trial.ship.flooding_report()).openings.filter(
		func(o): return o.name in ["Окно 51.0","Люк 51.1","Окно 62.0","Окно 73.0"])
	ok = _check(mounted.size()==4,"custom covers survive launch") and ok
	for opened in [true,false]:
		for o in mounted:
			ok = _check(trial.ship.order_opening(int(o.index),opened,0.0),"operate cover") and ok
		trial.ship.advance_ticks(2)
		trial._update_hud()
		for o in mounted:
			ok = _check(trial.fittings.leaves[o.name].visible!=opened,"visible cover follows order") and ok
	print("ACCEPTANCE SHAPED HULL: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)

func _drag_section(editor, bow: int) -> bool:
	var stage = editor.bench.stage
	var handles = stage.handles
	handles.toggle.button_pressed = true
	var ok := true
	var mid: int = editor.selected_frame
	for fi in [mid,bow,mid]:
		var neighbor: Dictionary = editor.hull.frames[fi-1]
		var boundary: Dictionary = editor.hull.frames[fi-2]
		editor.select_frame(fi)
		handles.focus_station.pressed.emit()
		var before: String = editor.current_json()
		var count: int = editor.undo_stack.size()
		var f: Dictionary = editor.hull.frames[fi]
		var p: Dictionary = f.section[4]
		var click := InputEventMouseButton.new()
		click.button_index = MOUSE_BUTTON_LEFT
		click.pressed = true
		click.position = stage.global_position + handles._project(f,4)
		var motion := InputEventMouseMotion.new()
		motion.button_mask = MOUSE_BUTTON_MASK_LEFT
		motion.position = stage.global_position + stage.camera.unproject_position(Vector3(f.station,p.y,-p.x-0.2))
		get_viewport().push_input(click,true)
		get_viewport().push_input(motion,true)
		ok = _check(handles.index==4 and handles.mirror==7 and editor.current_json()==before,
			"3D preview keeps the blueprint intact") and ok
		var esc := InputEventKey.new()
		esc.keycode = KEY_ESCAPE
		esc.pressed = true
		get_viewport().push_input(esc,true)
		ok = _check(handles.index==-1 and editor.undo_stack.size()==count,"cancel without history") and ok
		get_viewport().push_input(click,true)
		get_viewport().push_input(motion,true)
		click.pressed = false
		click.position = motion.position
		get_viewport().push_input(click,true)
		if editor.undo_stack.size()==count:
			return false
		var section: Array = editor.hull.frames[fi].section
		ok = _check(absf(section[4].x-p.x-0.2)<0.00001 and absf(section[7].x+section[4].x)<0.00001
			and editor.undo_stack.size()==count+1 and editor.bench.data.blocks.size()==1,
			"drag in station plane moves both sides once without placing blocks") and ok
		var moved: Dictionary = editor.hull.frames[fi-1].section[4]
		var expected := 0.1 if handles.influence.value>0 else 0.0
		ok = _check(absf(moved.x-neighbor.section[4].x-expected)<0.00001
			and editor.hull.frames[fi-2]==boundary and absf(editor.hull.frames[fi-1].section[7].x+moved.x)<0.00001,
			"radius respects half distance, symmetry and boundary") and ok
		ok = _check(editor.undo() and editor.current_json()==before,"one undo restores exact hull") and ok
		handles.influence.value = 2*(f.station-neighbor.station)
	editor.select_frame(bow)
	var original: String = editor.current_json()
	var tip: Dictionary = editor.hull.frames[bow]
	handles._insert(1)
	ok = _check(editor.selected_frame==bow+1 and editor.hull.frames[-1].section==tip.section,"extend bow without moving original frames") and ok
	handles.widths[0].value = 50
	handles.widths[2].value = 130
	handles._reshape()
	var end: Array = editor.hull.frames[-1].section
	ok = _check(absf(end[5].x-tip.section[5].x*0.5)<0.00001 and end[1].x>tip.section[1].x,"narrow upper bow and widen foot") and ok
	ok = _check(editor.undo() and editor.undo() and editor.current_json()==original,"restore original ends") and ok
	editor.select_frame(0)
	handles._insert(-1)
	ok = _check(editor.hull.frames.size()==bow+2 and editor.undo(),"extend stern") and ok
	handles._insert(1)
	ok = _check(editor.selected_frame==1 and editor.undo() and editor.current_json()==original,"local insertion") and ok
	for fi in [0,bow]:
		editor.select_frame(fi)
		handles.extrude.button_pressed = true
		handles.focus_station.pressed.emit()
		var base: Dictionary = editor.refresh_panel().duplicate()
		var source: Dictionary = editor.hull.frames[fi]
		var point: Dictionary = source.section[5]
		var dx := -1.5 if fi==0 else 1.5
		var press := InputEventMouseButton.new()
		press.pressed = true
		press.button_index = MOUSE_BUTTON_LEFT
		press.position = stage.global_position+handles._project(source,5)
		var drag := InputEventMouseMotion.new()
		drag.button_mask = MOUSE_BUTTON_MASK_LEFT
		drag.position = stage.global_position+stage.camera.unproject_position(Vector3(source.station+dx,point.y+0.2,-point.x))
		get_viewport().push_input(press,true)
		get_viewport().push_input(drag,true)
		ok = _check(not handles.extension.is_empty() and editor.current_json()==original,"end preview preserves blueprint") and ok
		press.pressed = false
		press.position = drag.position
		get_viewport().push_input(press,true)
		var result: Dictionary = editor.hull.frames[editor.selected_frame]
		var report: Dictionary = editor.refresh_panel()
		ok = _check(absf(result.station-source.station-dx)<0.00001 and absf(result.section[5].y-point.y-0.2)<0.00001 and absf(result.section[5].x-point.x*0.25)<0.00001,"raked end follows longitudinal and vertical drag") and ok
		ok = _check(not report.is_empty() and report.displacement_t!=base.displacement_t and absf(report.draft_m-base.draft_m)>0.00001,"extension affects mass and draft") and ok
		if editor.current_json()!=original:
			ok = _check(editor.undo() and editor.current_json()==original,"undo complete extension") and ok
		handles.extrude.button_pressed = false
	handles.toggle.button_pressed = false
	return ok
