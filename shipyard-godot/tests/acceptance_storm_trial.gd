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
	ship.advance_ticks(1200)
	var hit:=report(ship)
	print("STORM TRIAL: report ",JSON.stringify(hit))
	var last: Dictionary=hit.latest if hit.get("latest") is Dictionary else {}
	var strongest: Dictionary=hit.strongest if hit.get("strongest") is Dictionary else {}
	check(hit.get("count",0)>0 and last.get("station_m",0.0)>0.0 and last.get("closing_m_s",0.0)>0.65
		and strongest.get("closing_m_s",0.0)>=last.get("closing_m_s",0.0)
		and hit.loads_enabled and hit.load.peak_force_kn>0 and hit.breach_count==0,
		"normal plating takes a real load but does not open a leak")
	trial._update_hud()
	check(hit.bow_hits==2 and hit.stern_hits==2 and hit.count==4
		and hit.stern_force_kn>hit.bow_force_kn and hit.bow_force_kn>0
		and strongest.station_m<0 and hit.bow.wet_s==0 and hit.stern.wet_s==0,
		"два независимых удара каждой оконечностью, самый сильный в корме")
	check(trial.report.text.contains("Самый сильный") and trial.report.text.contains("Корма · ударов 2"),
		"отчёт показывает обе оконечности")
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
	# Same loft, thinner plating. Use the same normal launch path and weather.
	editor=tree.current_scene
	var thin := before
	var design: Dictionary=JSON.parse_string(before)
	for i in range(design.frames.size()):
		thin=editor.ship.edit_blueprint(thin,JSON.stringify({"kind":"frame_params","frame":i,"plate":0.003}))
		if thin.is_empty():
			push_error(editor.ship.last_error())
			tree.quit(1)
			return
	check(TrialSession.launch(thin,false,-1,false,false,true)==OK,"thin editor design launches")
	await tree.scene_changed
	trial=tree.current_scene
	ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	ship.set_controls(0.65*ship.trial_thrust_limit(),0.0)
	ship.advance_ticks(1200)
	var torn:=report(ship)
	print("STORM TRIAL: thin report ",JSON.stringify(torn)," ; ",ship.last_error()," ; ",TrialSession.notice)
	var flood: Dictionary=JSON.parse_string(ship.flooding_report())
	var leak: Dictionary=torn.last_breach if torn.get("last_breach") is Dictionary else {}
	var breaches: Array=flood.openings.filter(func(o): return o.kind=="breach" and o.name.begins_with("Слемминг"))
	check(torn.breach_count==2 and breaches.size()==2 and leak.area_m2>0.0
		and breaches[0].name.contains("X +") and breaches[1].name.contains("X -")
		and breaches[0].b!=breaches[1].b and ship.causal_chain().contains("Слемминг пробил днище"),
		"у тонкой обшивки отдельные пробоины в носу и корме")
	print("STORM TRIAL: water after 10 s %.4f m³" % flood.get("total_water_m3",0.0))
	check(flood.get("total_water_m3",0.0)>0.0,"flooding solver takes in water through the slam breach")
	var torn_save: String=ship.trial_save()
	check(ship.load_trial(torn_save) and report(ship)==torn and JSON.parse_string(ship.replay_verify()).ok,
		"the breach and its report survive deterministic replay")
	print("ACCEPTANCE STORM TRIAL: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
