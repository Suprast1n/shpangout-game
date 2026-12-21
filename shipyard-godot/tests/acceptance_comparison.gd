extends Node
## Полный сценарий из меню, оба состояния одного чертежа, результат UI и replay.

func _ready() -> void:
	exercise.call_deferred()

func _test(condition: bool, label: String) -> bool:
	print("COMPARE: ",label,": ",condition)
	return condition

func _finish(panel: VBoxContainer) -> bool:
	panel.finish.pressed.emit()
	for i in 200:
		await get_tree().process_frame
		if panel.done:
			return true
		if not panel.valid:
			return false
	return false

func exercise() -> void:
	var tree := get_tree()
	tree.current_scene = null
	tree.change_scene_to_file(TrialSession.MENU)
	await tree.scene_changed
	var menu := tree.current_scene
	menu.get_node("%Compare").pressed.emit()
	if tree.current_scene == menu:
		tree.quit(1)
		return
	await tree.scene_changed
	var trial = tree.current_scene
	if not "comparison" in trial or not trial.comparison:
		printerr("COMPARE: missing panel · scene ",trial.scene_file_path," · mode ",TrialSession.mode," · notice ",TrialSession.notice," · ship ",trial.get_node("Ship").last_error() if trial.has_node("Ship") else "none")
		tree.quit(1)
		return
	var model_a: Dictionary = JSON.parse_string(TrialSession.blueprint)
	var a: VBoxContainer = trial.comparison
	var ok := _test(a.valid and not TrialSession.comparison_jammed and not trial.ship.can_process(),
		"fixed comparison loads via the main menu")
	trial.walk_button.pressed.emit()
	for i in 8:
		await tree.physics_frame
	ok = _test(trial.onboard.active and trial.onboard.actor.position.y > 2.0 and trial.inside.visible and not trial.inside.button.button_pressed,
		"walk on the common top deck while clock is paused") and ok
	trial.onboard.stop()
	a.play.pressed.emit()
	for i in 12:
		await tree.physics_frame
	a.play.pressed.emit()
	var paused_at: int = a.clock
	for i in 4:
		await tree.physics_frame
	ok = _test(paused_at > 0 and a.clock==paused_at and trial.ship.tick()==paused_at,
		"live controls advance and pause the same simulation") and ok
	ok = _test(await _finish(a),"intact run completes at fixed horizon") and ok
	var a_data: Dictionary = a.result.duplicate()
	ok = _test(not a_data.is_empty() and a.clock==a.END_TICK and a_data.first<0,
		"intact closure keeps the forward passage below the threshold") and ok
	ok = _test(JSON.parse_string(trial.ship.replay_verify()).ok,"intact replay") and ok
	a.other.pressed.emit()
	if tree.current_scene == trial:
		tree.quit(1)
		return
	await tree.scene_changed
	trial = tree.current_scene
	var b: VBoxContainer = trial.comparison
	var model_b: Dictionary = JSON.parse_string(TrialSession.blueprint)
	for p in model_b.workbench.blocks:
		if p.id==b.DOOR_ID:
			ok = _test(p.get("door_gap_mm")==b.GAP_MM,"obstruction changes only selected door") and ok
			p.erase("door_gap_mm")
	ok = _test(model_a==model_b and TrialSession.comparison_jammed and b.valid,
		"same blueprint and damage script for both variants") and ok
	ok = _test(await _finish(b),"obstructed run completes at fixed horizon") and ok
	var b_data: Dictionary = b.result
	if not a_data.is_empty() and not b_data.is_empty():
		ok = _test(b_data.ahead > a_data.ahead+0.1 and b_data.first>=5 and b_data.hash != a_data.hash,
			"leaking door changes forward flooding and recorded final state") and ok
		print("COMPARE: advance threshold %d s, water %.3f → %.3f m3, heel %.3f → %.3f°" %
			[b_data.first,a_data.ahead,b_data.ahead,a_data.heel,b_data.heel])
	else:
		ok = false
	ok = _test(b.outcome.text.contains("А ·") and b.outcome.text.contains("Б ·") and b.outcome.text.contains("щель"),
		"result panel shows both outcomes and explains the difference") and ok
	ok = _test(JSON.parse_string(trial.ship.replay_verify()).ok,"obstructed replay") and ok
	ok = _test(_open_door_profile(),"continuous water at all six open door slices") and ok
	print("ACCEPTANCE COMPARISON: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)

# Контроль без приказа закрытия. Геометрия, место и площадь пробоины те же.
func _open_door_profile() -> bool:
	var scene := preload("res://scripts/door_comparison.gd")
	var ship = ClassDB.instantiate("ShipSim")
	var ready_ok: bool = ship.load_design(scene.blueprint_for(false)) and ship.attach_build() and ship.attach_structure("[]")
	if not ready_ok:
		ship.free()
		return false
	var report: Dictionary = JSON.parse_string(ship.flooding_report())
	var source := -1
	var p := scene.LEAK_POINT
	for c in report.compartments:
		var b: Array = c.bounds_m
		if b[0]<=p.x and p.x<b[3] and b[1]<=p.y and p.y<b[4] and b[2]<=p.z and p.z<b[5]:
			source = int(c.index)
			break
	if source<0 or ship.make_breach(source,scene.LEAK_AREA,p.z)<0:
		ship.free()
		return false
	ship.advance_ticks(20*scene.HZ)
	report = JSON.parse_string(ship.flooding_report())
	var slices := 0
	var ok := report.get("current_sway_kn") != null and is_finite(float(report.current_sway_kn))
	for o in report.openings:
		if o.component_id != scene.DOOR_ID:
			continue
		var a: Dictionary = report.compartments[int(o.a)]
		var b: Dictionary = report.compartments[int(o.b)]
		if a.bounds_m[0]<b.bounds_m[0]:
			var tmp := a
			a = b
			b = tmp
		ok = ok and a.current_m_s[0]>0 and b.current_m_s[0]>0
		var left: Array = b.channel_profile
		var right: Array = a.channel_profile
		ok = ok and o.open and left.size()>=3 and right.size()>=3 and absf(left.back()[1]-right.front()[1])<1e-8
		slices += 1
	var hash_before: String = ship.state_hash()
	ok = ok and slices==6 and ship.flood_mesh()!=null and ship.state_hash()==hash_before
	ship.free()
	return ok
