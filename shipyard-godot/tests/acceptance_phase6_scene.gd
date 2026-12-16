extends Node

func _ready() -> void:
	call_deferred("_exercise")

func _exercise() -> void:
	TrialSession.save_path = "user://acceptance-trial.save"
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
	var ok: bool = editor.add_frame()
	var interior: Button = editor.find_child("Interior",true,false)
	interior.button_pressed = true
	interior.pressed.emit()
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
	var path_plan := "user://acceptance-interior.json"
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
	var path := "user://phase6-test-replay.json"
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
	trial.ship.advance_ticks(12)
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
	trial._load_weak_demo()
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
