extends Node
## Редактор → стапель → прогулка на ходу → продолжение рейса без второго спуска.
const SAVE := "user://acceptance_free_sail.save"
var ok := true


func _ready() -> void:
	run.call_deferred()


func check(value: bool, label: String) -> void:
	print("FREE SAIL: ",label,": ",value)
	ok=ok and value


func key(scene: Node, code: Key) -> void:
	var event := InputEventKey.new()
	event.keycode=code
	event.physical_keycode=code
	event.pressed=true
	scene._unhandled_input(event)


func run() -> void:
	var tree := get_tree()
	tree.current_scene=null
	TrialSession.save_path=SAVE
	tree.change_scene_to_file(TrialSession.EDITOR)
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Палубы · проба"):
		tree.quit(1)
		return
	var design: String=editor.current_json()
	editor.find_child("ProjectMenu",true,false).get_popup().id_pressed.emit(10)
	if tree.current_scene==editor:
		printerr(editor._status.text)
		tree.quit(1)
		return
	await tree.scene_changed
	var trial=tree.current_scene
	if not trial.free_sail or not trial.slipway:
		tree.quit(1)
		return
	check(TrialSession.blueprint==design and not trial.ship.can_process(),"own hull waits on the slipway")
	check(trial.harbor==null and trial.bar_trial==null and trial.ship.port_trial_report()=="{}",
		"no scored route or harbor boundaries from the port trial")
	var slip=trial.slipway
	var berth: Vector3=trial.free_sail.quay
	var coast: float=slip.coast_x
	check(is_finite(slip.walk.ground(Vector2(berth.x+0.6,berth.z))),"quay is attached to the walkable shore")
	slip.start.pressed.emit()
	slip._process(slip.duration)
	check(trial.ship.can_process() and slip.phase==2,"ordinary stern-first launch hands the hull to ShipSim")
	var start: Vector3=trial.hull.global_position
	trial.free_sail.details.set_pressed_no_signal(true)
	trial._update_hud()
	check(trial.state_label.visible and trial.report.text.contains("Осадка"),"extra instruments are optional")
	trial.free_sail.details.set_pressed_no_signal(false)
	trial._update_hud()
	check(not trial.state_label.visible and not trial.report.text.contains("Осадка"),"compact display is separate")
	key(trial,KEY_DOWN)
	key(trial,KEY_DOWN)
	trial._physics_process(0.0)
	trial.ship.advance_ticks(1200)
	check(trial.hull.global_position.x<start.x-0.10,"real astern propulsion moves away from shore")
	trial.walk_button.pressed.emit()
	for i in 12:
		await tree.physics_frame
	check(trial.onboard.active and trial.onboard.view.current and trial.free_sail.selected==0,
		"walk on the same hull without losing the ordered thrust")
	var moved: Vector3=trial.hull.global_position
	trial._physics_process(0.0)
	for i in 6:
		trial.ship.advance_ticks(1200)
		await tree.process_frame
	check(trial.hull.global_position.x<moved.x-5.0 and trial.free_sail.open_water,
		"the vessel keeps sailing with the player on board")
	key(trial,KEY_END)
	check(trial.free_sail.order()==0.0,"End stops propulsion while on deck")
	trial.onboard.stop()
	key(trial,KEY_P)
	var pos: Vector3=trial.hull.global_position
	var hash_before: String=trial.ship.state_hash()
	check(JSON.parse_string(trial.ship.replay_verify()).ok,"free sailing controls are replayable")
	check(TrialSession.save_trial(trial.ship)==OK,"save actual free sailing position")
	check(TrialSession.resume_trial()==OK,"resume the saved voyage")
	await tree.scene_changed
	trial=tree.current_scene
	check(trial.free_sail!=null and trial.slipway.phase==2 and not trial.ship.can_process(),
		"reload paused and afloat, not back on the launch ramp")
	if trial.free_sail:
		check(trial.ship.state_hash()==hash_before and trial.hull.global_position.is_equal_approx(pos)
			and trial.free_sail.quay.is_equal_approx(berth) and is_equal_approx(trial.slipway.coast_x,coast),
			"position, exact physics state and original shore survive reload")
		var water: MeshInstance3D=trial.ocean
		var far := Vector3(pos.x-3000.0,0,pos.z+2000.0)
		trial.free_sail.follow_ocean(water,far)
		check(absf(water.position.x-far.x)<water.mesh.size.x*0.15 and
			absf(water.position.z-far.z)<water.mesh.size.y*0.15,"the water surface follows a distant position")
	key(trial,KEY_F11)
	await tree.scene_changed
	check(tree.current_scene.scene_file_path==TrialSession.EDITOR,"F11 returns to the editor")
	DirAccess.remove_absolute(SAVE)
	print("ACCEPTANCE FREE SAIL: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
