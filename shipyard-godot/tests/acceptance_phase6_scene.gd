extends Node

func _ready() -> void:
	call_deferred("_exercise")

func _exercise() -> void:
	TrialSession.save_path = "user://acceptance-trial-%d.save" % OS.get_process_id()
	var tree := get_tree()
	tree.root.size = Vector2i(1280, 720)
	tree.root.gui_embed_subwindows = true
	# Keep the test runner alive across real scene changes.
	tree.current_scene = null
	tree.change_scene_to_file("res://scenes/main_menu.tscn")
	await tree.scene_changed
	tree.current_scene.get_node("%Build").pressed.emit()
	await tree.scene_changed
	var editor = tree.current_scene
	var ok: bool = editor.hull.get("frames", []).is_empty() and editor.bench.data.blocks.is_empty() and editor.project_path.is_empty()
	print("P6: new hull opens empty slipway: ",ok)
	var barge_ok: bool = editor.load_preset("Баржа")
	var added_frame: bool = editor.add_frame()
	ok = ok and barge_ok and added_frame
	await tree.process_frame
	await tree.process_frame
	var bench = editor.bench
	var stage = bench.stage
	var base: String = editor.current_json()
	var initial_size: Vector2 = stage.size
	var center := Vector2(initial_size.x*0.52,initial_size.y*0.5)
	var press := InputEventMouseButton.new()
	press.button_index=MOUSE_BUTTON_LEFT
	press.pressed=true
	press.position=center
	stage._gui_input(press)
	press.pressed=false
	stage._gui_input(press)
	var count: int = bench.data.blocks.size()
	print("P6: workbench placed ",count," · ",editor._status.text)
	ok = ok and count==1
	var saved: String = editor.current_json()
	var item: Dictionary = bench.data.blocks[0]
	var point := Vector3(item.at[0]+12.5,item.at[2]+12.5,-item.at[1]-12.5)*0.01
	var motion := InputEventMouseMotion.new()
	motion.button_mask=MOUSE_BUTTON_MASK_RIGHT
	motion.relative=Vector2(80,10)
	stage._gui_input(motion)
	var picked: Dictionary = stage.pick(stage.camera.unproject_position(point))
	ok = ok and picked.id==1
	bench.step.value=5
	ok = ok and bench.data.blocks[0]==item and bench.data.step_cm==5 and stage.model.rebuilt==0
	bench.choose(4)
	bench.palette.color = Color("10aaba")
	bench._action(1,picked,false)
	ok = ok and bench.data.blocks[0].colors.count("10aaba")==1
	bench.choose(6)
	bench._action(1,picked,false)
	bench.copy(false)
	bench.turn(0,false)
	bench._place(Vector3i(100,100,300))
	ok = ok and bench.data.blocks.size()==2
	ok = ok and editor.undo() and bench.data.blocks.size()==1
	ok = ok and editor.redo() and bench.data.blocks.size()==2
	editor.load_json(saved)
	bench.choose(0)
	bench.mirrors[1].button_pressed=true
	bench._place(Vector3i(200,100,100))
	ok = ok and bench.data.blocks.size()==3
	bench.mirrors[1].button_pressed=false
	bench.choose(1)
	bench._action(1,{"id":1,"at":Vector3i(item.at[0],item.at[1],325),"face":5},false)
	ok = ok and bench.data.blocks.size()==2
	ok = ok and editor.load_preset("Север · 3D") and bench.data.blocks.size()==70
	var main_plan: String = editor.current_json()
	bench._detail()
	var small = bench.detail_window.find_child("DetailBench",true,false)
	small._place(Vector3i.ZERO)
	ok = ok and small.data.blocks.size()==1 and small.data.blocks[0].kind=="decor" and small.data.blocks[0].size==[1,1,1]
	small._detail_history(false)
	ok = ok and small.data.blocks.is_empty()
	small._detail_history(true)
	ok = ok and small.data.blocks.size()==1 and editor.current_json()==main_plan
	bench.detail_window.close_requested.emit()
	await tree.process_frame
	var demo = editor.run_probe(0.1)
	ok = ok and demo.ok
	# Цельная стена и вырез 25 × 100 см. Решётка в просвете не меняет сеть.
	editor.load_preset("Баржа")
	bench.choose(0)
	bench.type.select(0)
	bench.dimensions[0].value=25
	bench.dimensions[1].value=600
	bench.dimensions[2].value=300
	bench._place(Vector3i(0,-300,0))
	var sim = editor.ship
	ok = ok and sim.load_design(editor.current_json()) and sim.attach_build() and sim.compartment_count()==2
	bench.choose(1)
	bench.dimensions[1].value=25
	bench.dimensions[2].value=100
	bench._action(1,{"id":1,"at":Vector3i(25,0,0),"face":1},false)
	ok = ok and bench.data.blocks.size()==3
	ok = ok and sim.load_design(editor.current_json()) and sim.attach_build()
	var path_count: int = sim.opening_count()
	var cell_count: int = sim.compartment_count()
	bench.choose(0)
	bench.type.select(1)
	bench.dimensions[0].value=2
	bench.dimensions[2].value=2
	bench._place(Vector3i(0,0,50))
	ok = ok and bench.data.blocks.size()==4 and sim.load_design(editor.current_json()) and sim.attach_build()
	ok = ok and sim.opening_count()==path_count and sim.compartment_count()==cell_count
	var flooded = JSON.parse_string(sim.flooding_report())
	var source := -1
	var receiver := -1
	for cell in flooded.compartments:
		if cell.bounds_m[1]==0:
			if cell.bounds_m[0]<0:
				source=int(cell.index)
			if cell.bounds_m[0]>0:
				receiver=int(cell.index)
	if source<0 or receiver<0:
		printerr("Missing rooms")
		tree.quit(1)
		return
	sim.smoke_test(source)
	sim.make_breach(source, 0.06, 0.)
	sim.advance_ticks(120)
	var wet = JSON.parse_string(sim.flooding_report()).compartments[receiver]
	ok = ok and wet.water_m3>0 and wet.smoke_g>0 and JSON.parse_string(sim.replay_verify()).ok
	print("P6: through decorated cut: ",ok," water m3=",wet.water_m3," smoke g=",wet.smoke_g)
	editor.load_preset("Баржа")
	bench.choose(0)
	for s in bench.dimensions:
		s.value=25
	for kind in ["battery","pump","door"]:
		bench.type.select(bench.TYPES.keys().find(kind))
		bench.enabled.button_pressed = kind=="battery"
		bench._place(Vector3i(bench.data.blocks.size()*50,0,0))
	bench.choose(5)
	for id in [1,2]:
		bench._action(1,{"id":id},false)
	ok = ok and bench.data.links.size()==1
	ok = ok and editor.undo() and bench.data.links.is_empty() and editor.redo() and bench.data.links.size()==1
	ok = ok and sim.load_design(editor.current_json()) and sim.attach_build() and sim.pump_count()==1
	var door_index := -1
	for o in JSON.parse_string(sim.flooding_report()).openings:
		if o.kind=="door":
			door_index=int(o.index)
	if door_index>=0:
		ok = ok and sim.order_opening(door_index,true,0.01)
		sim.advance_ticks(4)
		stage.model.update_joints(JSON.parse_string(sim.flooding_report()).openings)
		ok = ok and not stage.model.joints[3].node.basis.is_equal_approx(Basis.IDENTITY)
	else:
		ok=false
	print("P6: power link and door hinge: ",ok)
	editor.load_json(base)
	print("P6: workbench orbit, grid, face paint, copy, mirror, cut, trial: ",ok)
	editor.view_choice.select(3)
	editor.view_choice.item_selected.emit(3)
	await tree.process_frame
	await tree.process_frame
	var plan = editor.plan
	var blank: String = editor.current_json()
	_drag(plan,"wall",Vector2(-3,-3),Vector2(-3,3))
	var first: String = editor.current_json()
	ok = ok and first != blank and editor.undo() and editor.current_json() == blank
	ok = ok and editor.redo() and editor.current_json() == first
	_drag(plan,"wall",Vector2(3,-3),Vector2(3,3))
	plan.level.value = 3
	_drag(plan,"floor",Vector2(-10,-3),Vector2(10,3))
	var deck: String = editor.current_json()
	_drag(plan,"stairs",Vector2(-4,1),Vector2(-3,2))
	ok = ok and editor.current_json() != deck
	_drag(plan,"stairs",Vector2(-3.5,1.5),Vector2.ZERO,MOUSE_BUTTON_RIGHT)
	ok = ok and editor.current_json() == deck
	plan.level.value = 0
	_drag(plan,"pump",Vector2(-6,0),Vector2(-6,0))
	_drag(plan,"pump",Vector2(0,0),Vector2(0,0))
	var path_plan := "user://acceptance-interior-%d.json" % OS.get_process_id()
	var snapshot: String = editor.current_json()
	ok = ok and editor.hull.get("parts",[]).size() == 5
	ok = ok and editor.save_to(path_plan) and editor.load_from(path_plan) and editor.current_json() == snapshot
	DirAccess.remove_absolute(path_plan)
	print("P6: construction and blueprint roundtrip: ",ok)
	var original: String = editor.current_json()
	editor.handoff_to_simulation()
	await tree.scene_changed
	var trial = tree.current_scene
	ok = ok and trial.ship.has_flooding() and trial.ship.compartment_count() == 3
	ok = ok and TrialSession.blueprint == original
	await tree.physics_frame
	await tree.physics_frame
	trial.pause_button.pressed.emit()
	var tick: int = trial.ship.tick()
	await tree.physics_frame
	await tree.physics_frame
	ok = ok and tick > 0 and tick == trial.ship.tick()
	trial._open_plots_window()
	var window: Window = trial.report_window
	window.close_requested.emit()
	await tree.process_frame
	await tree.process_frame
	ok = ok and not is_instance_valid(window)
	trial._open_blackbox_window()
	ok = ok and trial.report_window.get_node("Scroll/Box").get_child_count() > 0
	trial.report_window.close_requested.emit()
	trial._export_replay()
	var dialog = trial.get_child(-1)
	var path := "user://phase6-test-replay-%d.json" % OS.get_process_id()
	dialog.file_selected.emit(path)
	await tree.process_frame
	await tree.process_frame
	ok = ok and not is_instance_valid(dialog)
	ok = ok and FileAccess.get_file_as_string(path) == trial.ship.replay_log()
	DirAccess.remove_absolute(path)
	ok = ok and JSON.parse_string(trial.ship.replay_verify()).ok
	# Меняем погоду и сохраняем с отложенным приказом, затем загружаем из меню.
	trial.weather_button.pressed.emit()
	var weather = trial.weather_dialog
	weather.weather.select(2)
	weather.weather.item_selected.emit(2)
	weather.direction.get_line_edit().text = "135"
	weather.seed_field.get_line_edit().text = "1729"
	weather.confirmed.emit()
	weather.hide()
	var settings = JSON.parse_string(trial.ship.active_weather())
	ok = ok and settings.get("seed") == "1729" and is_equal_approx(settings.direction, 135.0)
	ok = ok and trial.ship.wave_count() == 32 and settings.height >= 2.5 and settings.height < 4.0
	trial.ship.advance_ticks(120)
	trial._process(0.0)
	var mat: ShaderMaterial = trial.ocean.mesh.material
	ok = ok and mat.get_shader_parameter("wave_count") == 32
	ok = ok and is_equal_approx(mat.get_shader_parameter("sim_time"), trial.ship.simulation_time())
	trial.dcc.show()
	await tree.process_frame
	await tree.process_frame
	var map = trial.flood_plan
	ok = ok and map.cells.size() == 3
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	click.position = map.canvas.size/2
	map.canvas.gui_input.emit(click)
	var leak := InputEventKey.new()
	leak.keycode = KEY_F6
	leak.pressed = true
	trial._toggle_pause()
	trial._unhandled_input(leak)
	trial._toggle_pause()
	ok = ok and map.selected == 1 and trial.ship.opening_count() == 1
	map.smoke_requested.emit(1)
	ok = ok and is_equal_approx(map.cells[1].smoke_g,10.0)
	trial.dcc.hide()
	var ordered: bool = trial.ship.order_pump(1, true, 0.5)
	var before: String = trial.ship.trial_save()
	var frames: String = trial.ship.blackbox_report()
	var waves: String = trial.ship.wave_uniforms_json()
	var saved_tick: int = trial.ship.tick()
	trial.save_button.pressed.emit()
	ok = ok and ordered and FileAccess.file_exists(TrialSession.save_path)
	# Неизвестная версия и битый JSON не должны менять работающий мир.
	var invalid := before.replace('"version":1', '"version":0')
	ok = ok and not trial.ship.load_trial(invalid)
	ok = ok and not trial.ship.load_trial("{") and trial.ship.trial_save() == before
	trial.ship.advance_ticks(120)
	var continued: String = trial.ship.replay_log()
	var future: String = trial.ship.blackbox_report()
	trial._confirm_main_menu()
	trial.get_node("ReturnToMenu").confirmed.emit()
	await tree.scene_changed
	ok = ok and not tree.current_scene.get_node("%Resume").disabled
	tree.current_scene.get_node("%Resume").pressed.emit()
	await tree.scene_changed
	trial = tree.current_scene
	await tree.physics_frame
	ok = ok and not trial.ship.can_process() and trial.ship.tick() == saved_tick
	ok = ok and TrialSession.blueprint == original and trial.ship.trial_save() == before
	ok = ok and trial.ship.blackbox_report() == frames and trial.ship.wave_uniforms_json() == waves
	trial.ship.advance_ticks(120)
	ok = ok and trial.ship.replay_log() == continued and trial.ship.blackbox_report() == future
	ok = ok and JSON.parse_string(trial.ship.replay_verify()).ok
	trial._set_weather(0.0, 0.0, 0)
	ok = ok and trial.ship.wave_count() == 0
	# Обрезанный файл не должен менять сцену.
	var damaged := FileAccess.open(TrialSession.save_path, FileAccess.WRITE)
	damaged.store_string("incomplete")
	damaged.close()
	ok = ok and TrialSession.resume_trial() == ERR_FILE_CORRUPT
	DirAccess.remove_absolute(TrialSession.save_path)
	print("P6: save/resume, storm, pending pump, 120 future ticks: ", ok)
	var resumed_tick: int = trial.ship.tick()
	trial.pause_button.pressed.emit()
	await tree.physics_frame
	await tree.physics_frame
	ok = ok and trial.ship.tick() > resumed_tick
	tree.reload_current_scene()
	await tree.scene_changed
	ok = ok and TrialSession.blueprint == original and tree.current_scene.ship.tick() == 0
	print("P6: blueprint=%s initial=%s" % [original.sha256_text(), tree.current_scene.ship.state_hash()])
	var key := InputEventKey.new()
	key.pressed = true
	key.keycode = KEY_F11
	tree.current_scene._unhandled_input(key)
	await tree.scene_changed
	ok = ok and tree.current_scene.current_json() == original
	tree.current_scene._confirm_main_menu()
	tree.current_scene.get_child(-1).confirmed.emit()
	await tree.scene_changed
	ok = ok and TrialSession.blueprint.is_empty()
	tree.current_scene.get_node("%Sandbox").pressed.emit()
	await tree.scene_changed
	ok = ok and absf(tree.current_scene.ship.draft() - 1.0) < 1e-6
	trial = tree.current_scene
	trial._toggle_pause()
	trial._set_weather(8, 90, 12)
	var breach_id: int = trial.ship.make_breach(1,0.06,0.15)
	trial.ship.advance_ticks(1200)
	trial.inside.button.button_pressed=true
	trial._update_hud()
	var wet_motion = JSON.parse_string(trial.ship.flooding_report())
	var section_data = trial.inside.section.cell
	ok = ok and breach_id>=0 and trial.inside.section.visible and wet_motion.total_water_m3>0
	ok = ok and absf(wet_motion.slosh_roll_knm)>1e-7 and section_data.transverse_z_m.size()==4
	ok = ok and not is_equal_approx(section_data.transverse_z_m[0],section_data.transverse_z_m[2])
	var resume_hash: String = trial.ship.state_hash()
	var resume_report: String = trial.ship.flooding_report()
	trial.save_button.pressed.emit()
	var sandbox: String = trial.ship.trial_save()
	trial._confirm_main_menu()
	trial.get_node("ReturnToMenu").confirmed.emit()
	await tree.scene_changed
	tree.current_scene.get_node("%Resume").pressed.emit()
	await tree.scene_changed
	trial = tree.current_scene
	ok = ok and TrialSession.mode == "sandbox" and TrialSession.blueprint.is_empty()
	ok = ok and trial.ship.trial_save() == sandbox and not trial.ship.can_process()
	ok = ok and trial.ship.state_hash()==resume_hash and trial.ship.flooding_report()==resume_report
	ok = ok and JSON.parse_string(trial.ship.replay_verify()).ok
	print("P6: sloshing, transverse section and storm resume: ",ok)
	trial.inside.button.button_pressed=true
	ok = ok and trial.hull.material_override==trial.inside.shell_material
	trial._load_weak_demo()
	ok = ok and not trial.inside.visible and trial.inside.button.disabled
	ok = ok and trial.hull.material_override==trial.inside.original
	trial.ship.advance_ticks(12)
	trial.save_button.pressed.emit()
	var broken: String = trial.ship.trial_save()
	trial._confirm_main_menu()
	trial.get_node("ReturnToMenu").confirmed.emit()
	await tree.scene_changed
	tree.current_scene.get_node("%Resume").pressed.emit()
	await tree.scene_changed
	trial = tree.current_scene
	ok = ok and trial.ship.is_broken() and trial._debris_built and not trial.hull.visible
	ok = ok and trial.ship.trial_save() == broken and TrialSession.mode == "demo"
	DirAccess.remove_absolute(TrialSession.save_path)
	print("P6: sandbox and breakup restore: ", ok)
	tree.current_scene._confirm_main_menu()
	tree.current_scene.get_node("ReturnToMenu").confirmed.emit()
	await tree.scene_changed
	tree.current_scene.get_node("%Build").pressed.emit()
	await tree.scene_changed
	editor = tree.current_scene
	var tools_ok: bool = await _exercise_tools(editor)
	print("P6: drone, stretch, keel, frame series, long pontoon: ",tools_ok)
	ok = ok and tools_ok
	var framing_ok: bool = _exercise_framing(editor)
	print("P6: empty dock, framing and pillar contact: ",framing_ok)
	ok = ok and framing_ok
	if framing_ok:
		var pontoon: String = editor.current_json()
		editor.handoff_to_simulation()
		await tree.scene_changed
		trial = tree.current_scene
		trial._toggle_pause()
		ok = ok and trial.hull.mesh==null and trial.blocks.meshes.has("profile6")
		ok = ok and trial.ship.compartment_count()>1
		trial.inside.button.button_pressed=true
		ok = ok and trial.inside.visible and trial.inside.mesh==null
		trial.ship.set_wave(0.1,12.0,0.0)
		trial.ship.advance_ticks(120)
		var verify = JSON.parse_string(trial.ship.replay_verify())
		ok = ok and verify.ok and verify.ticks_compared>=120
		trial._unhandled_input(key)
		await tree.scene_changed
		ok = ok and tree.current_scene.current_json()==pontoon
		print("P6: pontoon launch, replay and F11: ",ok)
		editor=tree.current_scene
		if not editor.load_preset("Три отсека"):
			tree.quit(1)
			return
		editor.handoff_to_simulation()
		await tree.scene_changed
		trial=tree.current_scene
		trial._toggle_pause()
		trial.dcc.show()
		var view=trial.flood_plan
		view.selected=0
		view.section.button_pressed=true
		view.leak.pressed.emit()
		var start_tick: int = trial.ship.tick()
		view.skip_requested.emit(1)
		# Перемотка теперь разбита по времени кадра. Проверяем точное число
		# тиков после завершения, а не производительность конкретного раннера.
		for frame in 240:
			await tree.process_frame
			if trial.skip_ticks == 0:
				break
		ok = ok and trial.skip_ticks==0 and not trial.ship.can_process()
		ok = ok and trial.ship.tick()==start_tick+120 and view.boxes.has(0) and view.cells.size()==5
		var water=JSON.parse_string(trial.ship.flooding_report())
		ok = ok and water.total_water_m3>0.04 and water.total_water_m3<0.06
		for c in water.compartments:
			if c.bounds_m[0]>=-3.02:
				ok = ok and c.water_m3==0.0
		ok = ok and JSON.parse_string(trial.ship.replay_verify()).ok
		print("P6: one breach, profile, paused fast forward and dry neighbours: ",ok)
		var inside = trial.inside
		var camera = trial.get_node("Camera")
		var sea = trial.ocean.mesh.material
		var before_view: String = trial.ship.state_hash()
		var inspect_key := InputEventKey.new()
		inspect_key.keycode=KEY_V
		inspect_key.pressed=true
		trial._unhandled_input(inspect_key)
		ok = ok and inside.visible and inside.mesh!=null and inside.gauge.visible
		ok = ok and not inside.water.get_shader_parameter("surface_only")
		ok = ok and camera.projection==Camera3D.PROJECTION_ORTHOGONAL
		ok = ok and sea.get_shader_parameter("inspecting") and trial.dcc.visible
		var shells := []
		for batch in trial.blocks.meshes:
			if str(batch).begins_with("shell"):
				shells.append(trial.blocks.meshes[batch])
		ok = ok and inside.shell_ids.has(2) and not shells.is_empty()
		ok = ok and shells.all(func(m): return m.material_override==inside.painted)
		ok = ok and is_equal_approx(trial.ship.flood_volume_m3(),water.total_water_m3)
		ok = ok and is_equal_approx(inside.painted.get_shader_parameter("opacity"),0.2)
		ok = ok and not inside.shell_ids.has(6) and not inside.shell_ids.has(7)
		var water_mesh = inside.mesh
		inside.refresh()
		ok = ok and inside.mesh==water_mesh and trial.ship.state_hash()==before_view
		trial.ship.advance_ticks(120)
		trial._update_hud()
		ok = ok and inside.mesh!=null and inside.mesh!=water_mesh
		before_view=trial.ship.state_hash()
		inside.button.button_pressed=false
		ok = ok and inside.visible and inside.mesh!=null and not inside.gauge.visible
		ok = ok and inside.water.get_shader_parameter("surface_only") and not sea.get_shader_parameter("inspecting")
		ok = ok and camera.projection==Camera3D.PROJECTION_PERSPECTIVE
		ok = ok and shells.all(func(m): return m.material_override==trial.blocks.material)
		ok = ok and trial.ship.state_hash()==before_view and JSON.parse_string(trial.ship.replay_verify()).ok
		print("P6: dry and flooded inspection, pause, shell, camera and replay: ",ok)
		trial._unhandled_input(key)
		await tree.scene_changed
		editor=tree.current_scene
		if not editor.load_preset("Бортовые коридоры"):
			tree.quit(1)
			return
		editor.handoff_to_simulation()
		await tree.scene_changed
		trial=tree.current_scene
		trial._toggle_pause()
		var corridor=trial.flood_plan
		corridor.selected=6
		corridor.area.value=2000
		corridor.leak.pressed.emit()
		trial.inside.button.button_pressed=true
		var openings_now=JSON.parse_string(trial.ship.flooding_report()).openings
		var doors=openings_now.filter(func(o):return o.kind=="door")
		ok = ok and doors.size()==3 and doors[0].component_id==12 and doors[0].open
		ok = ok and is_equal_approx(openings_now.back().area_m2,0.2)
		trial._open_rows[0].button.pressed.emit()
		trial.ship.advance_ticks(599)
		ok = ok and JSON.parse_string(trial.ship.flooding_report()).openings[int(doors[0].index)].open
		trial.ship.advance_ticks(121)
		trial._update_hud()
		var after_close=JSON.parse_string(trial.ship.flooding_report())
		ok = ok and not after_close.openings[int(doors[0].index)].open
		var balance=trial.inside.balance
		ok = ok and balance.visible and balance.volumes[0]>3 and balance.volumes[1]==0
		ok = ok and balance.gaps[0]>0 and trial.inside.section.heel<0
		ok = ok and JSON.parse_string(trial.ship.replay_verify()).ok
		print("P6: port leak, side volumes, delayed door and replay: ",ok)
		var reference_flow: float = absf(after_close.openings[int(doors[0].index)].flow_m3s)
		var tested: Array[float] = []
		for cabin in [true, false]:
			trial._unhandled_input(key)
			await tree.scene_changed
			editor = tree.current_scene
			if not editor.load_preset("Бортовые коридоры"):
				tree.quit(1)
				return
			var workbench_ui = editor.bench
			var part: Dictionary = workbench_ui._find(12)
			workbench_ui.ids = [12]
			workbench_ui._pick_properties(part)
			workbench_ui.stock_menu.select(1 if cabin else 0)
			workbench_ui.door_gap.value = 60 if not cabin else 0
			workbench_ui.enabled.button_pressed = false
			workbench_ui.apply_properties()
			var door_design: Dictionary = JSON.parse_string(editor.current_json())
			var door = door_design.workbench.blocks.filter(func(b): return b.id==12)[0]
			ok = ok and not door.active and door.material==("wood" if cabin else "steel")
			ok = ok and int(door.get("door_gap_mm",0))==(0 if cabin else 60)
			editor.handoff_to_simulation()
			await tree.scene_changed
			trial = tree.current_scene
			trial._toggle_pause()
			corridor = trial.flood_plan
			corridor.selected = 6
			corridor.area.value = 2000
			corridor.leak.pressed.emit()
			trial.ship.advance_ticks(720)
			trial._update_hud()
			var status: Array = JSON.parse_string(trial.ship.flooding_report()).openings.filter(
				func(o): return o.component_id==12
			)
			ok = ok and not status.is_empty() and not status[0].open
			ok = ok and status[0].door_status==("cabin" if cabin else "obstructed")
			ok = ok and trial._open_rows[0].state.text.contains("щелями" if cabin else "60 мм")
			tested.append(absf(status[0].flow_m3s))
			ok = ok and JSON.parse_string(trial.ship.replay_verify()).ok
		ok = ok and reference_flow<1e-12 and tested[0]>0. and tested[1]>tested[0]
		print("P6: cabin seepage and obstructed steel door: ",ok)
	print("ACCEPTANCE PHASE 6: ", "PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)

func _drag(plan, tool: String, a: Vector2, b: Vector2, button := MOUSE_BUTTON_LEFT) -> void:
	plan._choose(tool)
	for down in [true, false]:
		var click := InputEventMouseButton.new()
		click.button_index = button
		click.pressed = down
		click.position = plan.screen(a if down else b)
		plan.canvas.gui_input.emit(click)

func _exercise_framing(editor) -> bool:
	var bench = editor.bench
	var sim = editor.ship
	if not editor.load_preset("Пустой стапель"):
		return false
	var empty: String = editor.current_json()
	var ok: bool = editor.hull.frames.is_empty() and not sim.load_design(empty)
	for k in 3:
		bench.dimensions[k].value = [800,300,20][k]
		bench.origin[k].value = [-400,-150,0][k]
	bench.position_button.pressed.emit()
	var raft: String = editor.current_json()
	ok = ok and raft!=empty and sim.load_design(raft) and sim.attach_build() and not sim.has_flooding()
	ok = ok and editor.undo() and editor.current_json()==empty and editor.redo() and editor.current_json()==raft
	bench._select_type(bench.TYPES.keys().find("girder"))
	bench.gauge.value = 9
	bench._place(Vector3i(-200,-10,20))
	ok = ok and bench._find(2).get("gauge_mm")==9
	ok = ok and bench.stage.model.cache.get("profile2",[]).size()==3
	if not editor.load_preset("Понтон · набор"):
		return false
	var built: String = editor.current_json()
	bench.choose(6)
	bench._action(1,{"id":6},false)
	var supported = JSON.parse_string(sim.member_report(built,6,10000.0))
	ok = ok and bench.report.visible and bench.gauge.value==8 and supported.support_count==1
	ok = ok and is_equal_approx(supported.span_m,3.0) and supported.deflection_mm<0.61
	bench.gauge.value=12
	bench.gauge_button.pressed.emit()
	var heavier = JSON.parse_string(sim.member_report(editor.current_json(),6,10000.0))
	ok = ok and heavier.mass_kg>supported.mass_kg and heavier.deflection_mm<supported.deflection_mm
	ok = ok and editor.undo() and editor.current_json()==built and bench.gauge.value==8
	var stage = bench.stage
	stage.xray=true
	bench._update()
	var through: Dictionary = stage.pick(stage.camera.unproject_position(Vector3(0,0.5,0)))
	ok = ok and through.id==7
	stage.xray=false
	bench._action(1,{"id":7},false)
	ok = ok and bench.stage.model.cache.get("profile7",[]).size()==4
	bench.dimensions[2].value-=1
	bench.position_button.pressed.emit()
	var gap = JSON.parse_string(sim.member_report(editor.current_json(),6,10000.0))
	ok = ok and gap.support_count==0 and is_equal_approx(gap.deflection_mm,16.0*supported.deflection_mm)
	ok = ok and editor.undo() and editor.current_json()==built
	bench.erase()
	var free = JSON.parse_string(sim.member_report(editor.current_json(),6,10000.0))
	ok = ok and free.support_count==0 and is_equal_approx(free.stress_mpa,4.0*supported.stress_mpa)
	ok = ok and editor.undo() and editor.current_json()==built
	return ok

func _stretch(stage, a: Vector3, b: Vector3, square := false) -> void:
	var mouse := InputEventMouseButton.new()
	mouse.button_index=MOUSE_BUTTON_LEFT
	mouse.shift_pressed=square
	mouse.pressed=true
	mouse.position=stage.camera.unproject_position(a)
	stage._gui_input(mouse)
	var move := InputEventMouseMotion.new()
	move.shift_pressed=square
	move.button_mask=MOUSE_BUTTON_MASK_LEFT
	move.position=stage.camera.unproject_position(b)
	stage._gui_input(move)
	mouse.position=move.position
	mouse.pressed=false
	stage._gui_input(mouse)

func _exercise_tools(editor) -> bool:
	var b=editor.bench
	var stage=b.stage
	if not editor.load_preset("Пустой стапель"):
		return false
	await get_tree().process_frame
	await get_tree().process_frame
	b._fit()
	var blank: String=editor.current_json()
	var camera_mode := b.find_child("CameraMode",true,false) as OptionButton
	var ok: bool=stage.orbit and camera_mode.get_item_text(camera_mode.selected)=="Орбита"
	print("P6: workbench opens in orbit: ",ok)
	camera_mode.select(0)
	camera_mode.item_selected.emit(0)
	ok=ok and not stage.orbit and stage.camera.projection==Camera3D.PROJECTION_PERSPECTIVE
	var eye: Vector3=stage.camera.position
	var focus: Vector3=stage.target
	var zoom := InputEventMouseButton.new()
	zoom.position=stage.size*0.5
	zoom.button_index=MOUSE_BUTTON_WHEEL_UP
	zoom.pressed=true
	stage._gui_input(zoom)
	ok = ok and stage.camera.position.distance_to(focus)<eye.distance_to(focus)
	var look:=InputEventMouseMotion.new()
	look.relative=Vector2(12,-5)
	look.button_mask=MOUSE_BUTTON_MASK_RIGHT
	eye=stage.camera.position
	stage._gui_input(look)
	ok = ok and eye.is_equal_approx(stage.camera.position)
	_stretch(stage,Vector3(0.1,0,-0.1),Vector3(-0.9,0,-0.6),true)
	if b.data.blocks.is_empty():
		return false
	var plate: Dictionary=b.data.blocks[0]
	print("P6: rectangle ",plate.at," ",plate.size)
	ok = ok and plate.at==[-100,0,0] and plate.size==[125,125,25]
	ok = ok and editor.undo() and editor.current_json()==blank
	if not ok:
		return false
	b._select_type(b.TYPES.keys().find("keel"))
	_stretch(stage,Vector3(-2.4,0,-0.1),Vector3(2.35,0,-0.1))
	if b.data.blocks.is_empty():
		return false
	var keel: Dictionary=b.data.blocks[0]
	ok = ok and keel.kind=="keel" and keel.size==[500,20,30]
	var bare: String=editor.current_json()
	b._select_type(b.TYPES.keys().find("beam"))
	_stretch(stage,Vector3(0.1,0,-1.1),Vector3(0.6,0,-2.1))
	ok = ok and b.data.blocks.size()==2 and b.data.blocks[1].size==[20,125,30]
	ok = ok and editor.undo() and editor.current_json()==bare
	b.groups["Каркас и шпангоуты"].folded=false
	await get_tree().process_frame
	await get_tree().process_frame
	ok = ok and b.frames.preview.mesh!=null
	b.frames.build.pressed.emit()
	print("P6: keel ",keel.size," and frame pieces ",b.data.blocks.size())
	ok = ok and b.data.blocks.size()==17 and b.data.blocks[0]==keel
	var assembled: String=editor.current_json()
	b.groups["Каркас и шпангоуты"].folded=false
	b.frames.single.button_pressed=true
	b.frames.fields.offset.value=75
	b.frames.deck.button_pressed=false
	b.frames.build.pressed.emit()
	ok = ok and b.data.blocks.size()==20 and editor.undo() and editor.current_json()==assembled
	b.frames.single.button_pressed=false
	b.frames.deck.button_pressed=true
	ok = ok and editor.undo() and editor.current_json()==bare and editor.redo() and editor.current_json()==assembled
	ok = ok and editor.load_preset("Понтон · 36,24 м") and editor.ship.load_design(editor.current_json()) and editor.ship.attach_build()
	return ok
