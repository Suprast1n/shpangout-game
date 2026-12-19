extends Node
## A real editor hull goes through the marked channel with normal propulsion.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("BAR TRIAL: ",label,": ",value)
	ok=ok and value

func bar(ship: Node) -> Dictionary:
	return JSON.parse_string(ship.bar_trial_report())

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
	check(menu!=null and menu.get_popup().get_item_index(7)>=0,"bar trial is on the Project menu")
	menu.get_popup().id_pressed.emit(7)
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var initial:=bar(ship)
	if initial.is_empty():
		push_error(TrialSession.notice)
		tree.quit(1)
		return
	var scenery: Node3D=trial.get_node_or_null("BarTrial")
	var graph: Control=trial.find_child("BarDepthProfile",true,false)
	check(initial.stage==0 and initial.gap>1.0 and scenery.get_child_count()==6
		and graph!=null and initial.bed[24]<initial.bed[0] and TrialSession.blueprint==before,
		"actual hull, six buoys and a depth profile showing the raised seabed")
	ship.set_controls(0.9*ship.trial_thrust_limit(),0.0)
	for i in 12:
		ship.advance_ticks(900)
		if int(bar(ship).stage)==2:
			break
	var crossed:=bar(ship)
	print("BAR TRIAL: minimum %.4f m, X %.3f m, %d touches in %.2f s" % [
		crossed.minimum,crossed.minimum_x,crossed.contacts,crossed.elapsed])
	check(crossed.stage==2 and crossed.contacts==0 and crossed.minimum>0.0
		and crossed.minimum<initial.gap*0.5 and crossed.minimum_x>crossed.entry
		and crossed.minimum_x<crossed.exit,"normal propulsion takes the whole vessel over the bar without touching")
	trial._update_hud()
	check(trial.report.text.contains("Бар пройден без касаний") and ship.causal_chain().contains("Бар пройден"),
		"completion and minimum clearance are visible in HUD and the recorder")
	var save: String=ship.trial_save()
	var hash_on_water: String=ship.state_hash()
	check(ship.load_trial(save) and ship.state_hash()==hash_on_water and bar(ship)==crossed
		and JSON.parse_string(ship.replay_verify()).ok,"save/replay preserves route and clearance statistics")
	var key:=InputEventKey.new()
	key.keycode=KEY_F11
	key.physical_keycode=KEY_F11
	key.pressed=true
	trial._unhandled_input(key)
	await tree.scene_changed
	check(tree.current_scene.current_json()==before,"F11 returns to the unchanged project")
	print("ACCEPTANCE BAR TRIAL: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
