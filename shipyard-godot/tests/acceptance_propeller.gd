extends Node
## Полный запуск из редактора: винт, реверс, струя и сохранённый повтор.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("PROPELLER: ",label,": ",value)
	ok=ok and value

func speed_x(ship: Node) -> float:
	var state: Dictionary=JSON.parse_string(ship.state_report())
	return state.velocity[0]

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
	var rest: PackedFloat64Array=ship.propeller_report()
	check(rest.size()==10 and absf(rest[0])<0.001 and rest[1]==0.0
		and trial.report.text.contains("Нейтраль"),"new trial opens with the shaft stopped")
	var nominal: float=ship.trial_thrust_limit()
	ship.set_controls(nominal,0.35)
	ship.advance_ticks(180)
	var low: PackedFloat64Array=ship.propeller_report()
	var rudder: PackedFloat64Array=ship.rudder_report()
	trial._sync_prop_foam()
	print("PROPELLER: early ahead ",low[0]," RPM, ",low[1]," N, tabulated jet ",low[2],
		" m/s, boat ",speed_x(ship)," m/s, rudder ",rudder[1]," N")
	check(low[0]>0.0 and low[1]<nominal*0.5 and low[2]>0.4 and absf(speed_x(ship))<0.2
		and rudder[1]>2.0 and trial.ocean.mesh.material.get_shader_parameter("prop_strength")>0.02,
		"wash loads the rudder and foams the water before the hull has much speed")
	ship.set_controls(nominal,0.0)
	ship.advance_ticks(2000)
	var fast: PackedFloat64Array=ship.propeller_report()
	var forward_speed:=speed_x(ship)
	check(fast[0]>low[0]*2.0 and fast[1]>low[1] and forward_speed>0.5,
		"shaft and ship accelerate progressively")
	ship.set_controls(-0.5*nominal,0.0)
	ship.advance_ticks(120)
	var braking: PackedFloat64Array=ship.propeller_report()
	check(braking[0]>0.0 and braking[0]<fast[0] and speed_x(ship)>0.0,
		"reverse brakes the shaft before spinning it backwards")
	ship.advance_ticks(180)
	var neutral: PackedFloat64Array=ship.propeller_report()
	check(absf(neutral[0])<0.05 and speed_x(ship)>0.0,
		"shaft passes through neutral while the hull still moves ahead")
	ship.advance_ticks(480)
	var reverse: PackedFloat64Array=ship.propeller_report()
	var slowing:=speed_x(ship)
	print("PROPELLER: reverse shaft ",reverse[0]," RPM, hull ",slowing," instead of ",forward_speed," m/s")
	check(reverse[0]<0.0 and reverse[1]<0.0 and reverse[2]==0.0 and slowing<forward_speed,
		"reverse thrust brakes the ship without projecting an aft jet onto the rudder")
	var at_reverse: String=ship.trial_save()
	var tag: String=ship.state_hash()
	check(ship.load_trial(at_reverse) and ship.state_hash()==tag and ship.propeller_report()==reverse
		and JSON.parse_string(ship.replay_verify()).ok,"reload preserves RPM, thrust and replay")
	ship.advance_ticks(5400)
	print("PROPELLER: after sustained reverse the hull moves at ",speed_x(ship)," m/s")
	check(speed_x(ship)<-0.1,"continued reverse eventually makes sternway")
	ship.set_controls(0.0,0.0)
	ship.advance_ticks(420)
	check(absf(ship.propeller_report()[0])<0.001 and speed_x(ship)<-0.05,
		"neutral stops the propeller but not the moving hull")

	var legacy_recipe: Dictionary=JSON.parse_string(original).recipe
	check(ship.load_blueprint(legacy_recipe.blueprint_json,legacy_recipe.mass_kg,legacy_recipe.kg),
		"legacy blueprint still starts without a shaft")
	check(ship.propeller_report().is_empty() and ship.load_trial(ship.trial_save()),
		"old saves and their direct-thrust model survive")
	print("ACCEPTANCE PROPELLER: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
