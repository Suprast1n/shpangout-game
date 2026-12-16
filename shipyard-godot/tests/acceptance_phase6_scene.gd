extends Node

func _ready() -> void:
	call_deferred("_exercise")

func _exercise() -> void:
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
	trial.pause_button.pressed.emit()
	await tree.physics_frame
	await tree.physics_frame
	ok = ok and trial.ship.tick() > tick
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
	tree.current_scene._confirm_main_menu()
	tree.current_scene.get_node("ReturnToMenu").confirmed.emit()
	await tree.scene_changed
	print("ACCEPTANCE PHASE 6: ", "PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
