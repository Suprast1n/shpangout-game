extends Node
## Руль без тяги, чистый боковой ветер и полное восстановление испытания.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("MANEUVERING: ",label,": ",value)
	ok=ok and value

func heading(ship: Node3D) -> float:
	var bow := ship.basis.x
	return rad_to_deg(atan2(-bow.z,bow.x))

func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Килевой катер · проба"):
		tree.quit(1)
		return
	editor.handoff_to_simulation()
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var original: String=ship.trial_save()
	check(trial.report.text.contains("Руль:") and trial.report.text.contains("Парусность:"),
		"trial presents the new controls and air-force indicators")
	ship.set_controls(0.0,0.35)
	ship.advance_ticks(120)
	var rest: PackedFloat64Array=ship.rudder_report()
	check(rest.size()==3 and absf(rest[0]-8.0)<0.001 and rest[1]<0.01,
		"rudder moves at 8 deg/s, but no flow means no steering load")
	check(ship.load_trial(original),"restore same starting point")
	ship.set_controls(ship.trial_thrust_limit(),0.0)
	ship.advance_ticks(2100)
	var underway: String=ship.trial_save()
	var course: float=heading(ship)
	ship.set_controls(0.0,0.35)
	ship.advance_ticks(960)
	var starboard: float=heading(ship)
	var load_at_speed: PackedFloat64Array=ship.rudder_report()
	print("MANEUVERING: coasting right turn ",starboard-course,"°, rudder force ",load_at_speed[1]," N")
	check(starboard-course>0.15 and load_at_speed[1]>2.0 and load_at_speed[2]>0.0,
		"water turns the coasting hull to starboard without engine thrust")
	var saved: String=ship.trial_save()
	var tag: String=ship.state_hash()
	check(ship.load_trial(saved) and ship.state_hash()==tag and ship.rudder_report()==load_at_speed
		and JSON.parse_string(ship.replay_verify()).ok,"reload preserves actual rudder position and replay")
	check(ship.load_trial(underway),"same speed and course for port turn")
	ship.set_controls(0.0,-0.35)
	ship.advance_ticks(960)
	check(heading(ship)<course-0.15 and ship.rudder_report()[2]<0.0,
		"the other rudder direction swings the bow to port")
	check(ship.load_trial(original),"same boat at rest for wind-only trial")
	var before: Vector3=ship.position
	trial._set_weather(12.0,90.0,42,true)
	var wind: PackedFloat64Array=ship.windage_report()
	check(wind.size()==5 and wind[1]>1.0 and wind[2]>150.0 and ship.wave_count()==0
		and JSON.parse_string(ship.active_weather()).wind_only,"beam wind adds load without generating waves")
	ship.advance_ticks(960)
	print("MANEUVERING: drift to starboard ",before.z-ship.position.z," m, force ",wind[2]," N")
	check(ship.position.z<before.z-0.18,"wind moves the idle ship leeward")
	var in_wind: String=ship.trial_save()
	var wind_hash: String=ship.state_hash()
	check(ship.load_trial(in_wind) and ship.state_hash()==wind_hash
		and ship.wave_count()==0 and JSON.parse_string(ship.replay_verify()).ok,
		"save and replay restore pure wind")
	trial._set_weather(0.0,90.0,42)
	check(ship.windage_report()[2]<wind[2]*0.1 and ship.wave_count()==0,
		"calm removes ambient wind while the ship retains inertia")
	var legacy_recipe: Dictionary=JSON.parse_string(original).recipe
	check(ship.load_blueprint(legacy_recipe.blueprint_json,legacy_recipe.mass_kg,legacy_recipe.kg),
		"create legacy initial state with its own hash")
	var earlier: String=ship.trial_save().replace("\"breakup\":false",
		"\"breakup\":false,\"hull_resistance\":true,\"wave_drag\":true")
	check(ship.load_trial(earlier) and ship.rudder_report().is_empty() and ship.windage_report().is_empty(),
		"older water trials do not retroactively get a new rudder or wind")
	ship.set_controls(1200.0,0.2)
	ship.advance_ticks(120)
	var legacy_on_water: String=ship.trial_save()
	check(ship.load_trial(legacy_on_water) and JSON.parse_string(ship.replay_verify()).ok,
		"old controls and old state hash survive a moving save")
	print("ACCEPTANCE MANEUVERING: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
