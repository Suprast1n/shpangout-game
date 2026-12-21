extends Node
## Full storm bar route, then real repair versus no repair on the same thin hull.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("STORM BAR: ",label,": ",value)
	ok=ok and value

func bar(ship: Node) -> Dictionary:
	return JSON.parse_string(ship.bar_trial_report())

func storm(ship: Node) -> Dictionary:
	return JSON.parse_string(ship.slamming_report())

func flood(ship: Node) -> Dictionary:
	return JSON.parse_string(ship.flooding_report())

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
	check(menu!=null and menu.get_popup().get_item_index(8)>=0,"storm bar in Project menu")
	menu.get_popup().id_pressed.emit(8)
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var weather: Dictionary=JSON.parse_string(ship.active_weather())
	var review: Button=trial.find_child("StormBarReview",true,false)
	check(TrialSession.blueprint==before and not bar(ship).is_empty()
		and storm(ship).get("loads_enabled",false) and weather.get("wind",0.0)>=24.0 and weather.get("direction",-1.0)==0.0 and review!=null,
		"the chosen ship starts with the bank, following storm seas, impact loads and review")
	if review==null:
		tree.quit(1)
		return
	ship.set_controls(0.9*ship.trial_thrust_limit(),0.0)
	for i in 12:
		ship.advance_ticks(900)
		if int(bar(ship).get("stage",-1))==2:
			break
	var crossed:=bar(ship)
	print("STORM BAR: normal hull — stage %d, %.2f s, %d contacts, %d slams" % [
		crossed.stage,crossed.elapsed,crossed.contacts,storm(ship).count])
	check(crossed.stage==2 and storm(ship).count>0 and storm(ship).breach_count==0
		and ship.causal_chain().contains("Бар пройден"),"sturdy hull crosses the actual bank despite slamming")
	review.pressed.emit()
	check(trial.report_window.get_node("Scroll/Box/StormBarOverview").text.contains("Бар пройден"),
		"review button opens the actual summary and causal report")
	trial.report_window.queue_free()
	var key:=InputEventKey.new()
	key.keycode=KEY_F11
	key.physical_keycode=KEY_F11
	key.pressed=true
	trial._unhandled_input(key)
	await tree.scene_changed
	editor=tree.current_scene
	check(editor.current_json()==before,"return to unchanged editor design")
	var thin := before
	var design: Dictionary=JSON.parse_string(before)
	for i in range(design.frames.size()):
		thin=editor.ship.edit_blueprint(thin,JSON.stringify({"kind":"frame_params","frame":i,"plate":0.003}))
		if thin.is_empty():
			push_error(editor.ship.last_error())
			tree.quit(1)
			return
	check(TrialSession.launch(thin,false,-1,false,true,true)==OK,"thin editor design launches")
	await tree.scene_changed
	trial=tree.current_scene
	ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	ship.set_controls(0.9*ship.trial_thrust_limit(),0.0)
	for i in 40:
		ship.advance_ticks(120)
		if storm(ship).breach_count>0 and flood(ship).total_water_m3>0.0:
			break
	var first:=flood(ship)
	check(first.total_water_m3>0.0 and storm(ship).breach_count>0,
		"wave damage produces flooding without scripting a breach")
	var fork: String=ship.trial_save()
	var opening_index: int=-1
	trial._update_hud()
	var displayed: Array=first.openings.filter(func(o): return o.kind not in ["passage","gunwale"])
	for i in displayed.size():
		if str(displayed[i].name).begins_with("Слемминг ·"):
			var patch: Button=trial._open_rows[i]["patch"]
			if patch:
				opening_index=int(displayed[i].index)
				patch.pressed.emit()
				break
	check(opening_index>=0,"can order the existing patch from the damage-control UI")
	if opening_index<0:
		tree.quit(1)
		return
	# The normal delayed order must not instantly alter the aperture.
	check(is_equal_approx(float(flood(ship).openings[opening_index].patch_factor),1.0),
		"the order is delayed, not an instant heal")
	ship.advance_ticks(8640)
	var treated:=flood(ship)
	var treated_water: float=treated.total_water_m3
	var treated_report: String=trial._storm_bar_overview()
	var repaired_chain: String=ship.causal_chain()
	check(is_equal_approx(float(treated.openings[opening_index].patch_factor),0.3)
		and repaired_chain.contains("Слемминг пробил днище")
		and repaired_chain.contains("Пластырь: «Слемминг"),"recorder links slamming, breakthrough and delayed repair")
	var saved: String=ship.trial_save()
	var after_hash: String=ship.state_hash()
	check(ship.load_trial(saved) and ship.state_hash()==after_hash and trial._storm_bar_overview()==treated_report
		and JSON.parse_string(ship.replay_verify()).ok,"save/replay preserves the combined scenario and repair")
	check(ship.load_trial(fork),"same state before repair is reloadable")
	ship.advance_ticks(8640)
	var untreated_water: float=flood(ship).total_water_m3
	print("STORM BAR: %.4f m³ with repair versus %.4f m³ without" % [treated_water,untreated_water])
	check(treated_water+0.001<untreated_water,"the existing repair reduces actual flooding in otherwise identical runs")
	print("ACCEPTANCE STORM BAR: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
