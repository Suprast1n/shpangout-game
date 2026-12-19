extends Node
## Полный вход через редактор: свой корпус, карта, продвижение физики и replay.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("PORT TRIAL: ",label,": ",value)
	ok=ok and value

func report(ship: Node) -> Dictionary:
	return JSON.parse_string(ship.port_trial_report())

func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Килевой катер · проба"):
		tree.quit(1)
		return
	var before: String=editor.current_json()
	var menu: MenuButton=editor.find_child("ProjectMenu",true,false)
	check(menu!=null and menu.get_popup().get_item_index(5)>=0,"port trial is available in Project menu")
	menu.get_popup().id_pressed.emit(5)
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var dock:=report(ship)
	var harbor: Node3D=trial.get_node_or_null("HarborTrial")
	check(harbor!=null and dock.get("stage",-1)==0 and dock.gap>0.45
		and dock.gap<dock.dock_gap and TrialSession.blueprint==before,
		"the actual editor hull starts alongside with safe clearance")
	if not harbor:
		tree.quit(1)
		return
	check(harbor.get_child_count()>20 and trial.report.text.contains("Отход от причала"),
		"quays, fenders, buoys and first instruction are present")
	harbor.map_button.button_pressed=true
	check(harbor.map.current and trial.get_viewport().get_camera_3d()==harbor.map,
		"port plan actually switches to the basin overhead camera")
	harbor.map_button.button_pressed=false
	check(trial.get_node("Camera").current,"leave plan and recover orbit camera")
	ship.set_controls(ship.trial_thrust_limit(),-0.35)
	# A sustained real maneuver from the test helm, no teleport.
	ship.advance_ticks(6000)
	var outbound:=report(ship)
	print("PORT TRIAL: after departure, stage ",outbound.stage,", gap ",outbound.gap,
		" m, along berth ",outbound.along," m, speed ",outbound.speed," m/s")
	check(outbound.stage>=1 and outbound.gap>dock.gap and outbound.speed>0.1,
		"the actual propeller and rudder take the hull away from the berth")
	var saved: String=ship.trial_save()
	var hash_on_water: String=ship.state_hash()
	check(ship.load_trial(saved) and ship.state_hash()==hash_on_water and report(ship)==outbound
		and JSON.parse_string(ship.replay_verify()).ok,"resuming the port preserves progress, position and contact counters")
	var key:=InputEventKey.new()
	key.keycode=KEY_F11
	key.physical_keycode=KEY_F11
	key.pressed=true
	trial._unhandled_input(key)
	await tree.scene_changed
	var reopened=tree.current_scene
	check(reopened.current_json()==before,"F11 returns to the same unaltered project")
	print("ACCEPTANCE PORT TRIAL: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
