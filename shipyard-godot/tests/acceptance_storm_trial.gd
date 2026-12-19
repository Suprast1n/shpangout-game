extends Node
## Start the actual editor design in head seas, then save/replay its impact report.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("STORM TRIAL: ", label, ": ", value)
	ok=ok and value

func report(ship: Node) -> Dictionary:
	return JSON.parse_string(ship.slamming_report())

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
	check(menu!=null and menu.get_popup().get_item_index(6)>=0,"storm trial in Project menu")
	menu.get_popup().id_pressed.emit(6)
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var weather: Dictionary=JSON.parse_string(ship.active_weather())
	check(TrialSession.blueprint==before and report(ship).get("count",-1)==0
		and absf(weather.get("direction",0.0)-180.0)<0.001,"real design starts with head seas and no recorded impacts")
	ship.set_controls(0.65*ship.trial_thrust_limit(),0.0)
	ship.advance_ticks(7200)
	var hit:=report(ship)
	print("STORM TRIAL: report ",JSON.stringify(hit))
	var last: Dictionary=hit.latest if hit.get("latest") is Dictionary else {}
	var strongest: Dictionary=hit.strongest if hit.get("strongest") is Dictionary else {}
	check(hit.get("count",0)>0 and last.get("station_m",0.0)>0.0 and last.get("closing_m_s",0.0)>0.65
		and strongest.get("closing_m_s",0.0)>=last.get("closing_m_s",0.0)
		and ship.last_impact_report()=="{}","wave-driven bottom re-entry is measured without damage")
	trial._update_hud()
	check(trial.report.text.contains("Самый сильный"),"visible report includes the strongest hit")
	var saved: String=ship.trial_save()
	var hash_on_water: String=ship.state_hash()
	check(ship.load_trial(saved) and ship.state_hash()==hash_on_water and report(ship)==hit
		and JSON.parse_string(ship.replay_verify()).ok,"save/replay reconstructs the diagnostic")
	ship.clear_wave_field()
	ship.set_calm()
	ship.advance_ticks(2400)
	check(report(ship)==hit,"no new slams once switching to calm")
	var key:=InputEventKey.new()
	key.keycode=KEY_F11
	key.physical_keycode=KEY_F11
	key.pressed=true
	trial._unhandled_input(key)
	await tree.scene_changed
	check(tree.current_scene.current_json()==before,"F11 returns to the unaltered project")
	print("ACCEPTANCE STORM TRIAL: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
