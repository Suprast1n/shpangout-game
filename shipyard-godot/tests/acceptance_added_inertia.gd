extends Node
## Полный запуск из редактора, сравнение без изменения мира и replay.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("ADDED INERTIA: ",label,": ",value)
	ok=ok and value

func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Лайнер · 270 м"):
		tree.quit(1)
		return
	editor.handoff_to_simulation()
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var info: PackedFloat64Array=ship.added_inertia_report()
	check(info.size()==6 and info[0]>100000.0 and info[1]>1000000.0,
		"liner has nonzero geometry-derived lateral mass and yaw inertia")
	check(info[3]<info[2]*0.98 and info[5]<info[4]*0.98,
		"equal lateral push and turning moment accelerate the same liner less")
	print("ADDED INERTIA: side ",info[2]," → ",info[3]," m/s²; yaw ",
		rad_to_deg(info[4])," → ",rad_to_deg(info[5])," deg/s²")
	var motion: PackedFloat64Array=ship.seakeeping_report()
	check(motion.size()==4 and motion[0]>0 and motion[1]>0 and motion[2]>0 and motion[3]>0,
		"liner has three stable modes and vertical added mass")
	var initial_hash: String=ship.state_hash()
	var before_tick: int=ship.tick()
	var initial_hydro: String=ship.hydro_report()
	var button: Button=trial.find_child("AddedInertiaButton",true,false)
	check(button!=null,"comparison is available from the active water trial")
	if button:
		button.pressed.emit()
		var dialog: AcceptDialog=trial.find_child("AddedInertiaDialog",true,false)
		check(dialog!=null and dialog.visible and dialog.dialog_text.contains("Боковой толчок")
			and dialog.dialog_text.contains("Бортовая   %.2f с" % motion[1]),
			"comparison presents two responses in the game UI")
		if dialog:
			dialog.hide()
	check(ship.tick()==before_tick and ship.state_hash()==initial_hash
		and ship.hydro_report()==initial_hydro,"comparison does not step the live world or change flotation")
	check(ship.set_wind_only(12.0,90.0),"side wind drives a repeatable lateral test")
	ship.advance_ticks(720)
	check(ship.position.z < -0.02,"the heavier lateral response still allows real wind drift")
	var saved: String=ship.trial_save()
	var tag: String=ship.state_hash()
	check(ship.load_trial(saved) and ship.state_hash()==tag
		and ship.added_inertia_report()==info and ship.seakeeping_report()==motion
		and JSON.parse_string(ship.replay_verify()).ok,
		"inertia trial survives save and replay with the same coefficients")
	var old_recipe: Dictionary=JSON.parse_string(saved).recipe
	check(ship.load_blueprint(old_recipe.blueprint_json,old_recipe.mass_kg,old_recipe.kg)
		and ship.added_inertia_report().is_empty() and ship.seakeeping_report().is_empty()
		and ship.load_trial(ship.trial_save()),
		"legacy trial remains available without the new effect")
	print("ACCEPTANCE ADDED INERTIA: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
