extends Node
## Сцена из меню проекта, реальные силы и сохранение прохода с повтором.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("PASSING: ",label,": ",value)
	ok=ok and value

func sample(ship: Node, mode: int) -> Vector4:
	if not ship.set_passing_trial(mode):
		return Vector4.ZERO
	var low := 0.0
	var high := 0.0
	var yaw := 0.0
	var drift := 0.0
	for i in 23:
		ship.advance_ticks(100)
		var data: PackedFloat64Array=ship.passing_report()
		if data.is_empty():
			break
		low=minf(low,data[9])
		high=maxf(high,data[9])
		yaw=maxf(yaw,absf(data[10]))
		drift=maxf(drift,absf(ship.position.z))
	return Vector4(low,high,yaw,drift)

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
	var menu: MenuButton=trial.find_child("PassingMenu",true,false)
	check(menu!=null and menu.visible,"new trial exposes the passing menu")
	menu.get_popup().id_pressed.emit(1)
	trial.passing.update()
	check(trial.passing.vessel!=null and trial.passing.vessel.visible,
		"menu spawns the visible control vessel")
	var pos: Vector3=trial.passing.vessel.position
	ship.advance_ticks(120)
	trial.passing.update()
	check(trial.passing.vessel.position.x>pos.x+2.0,
		"the neighbor advances only with simulation ticks")
	var saved: String=ship.trial_save()
	var restored: Node=ClassDB.instantiate("ShipSim")
	add_child(restored)
	restored.process_mode=Node.PROCESS_MODE_DISABLED
	check(restored.load_trial(saved) and restored.passing_report()==ship.passing_report()
		and JSON.parse_string(restored.replay_verify()).ok,"save and replay reproduce the same interaction")
	menu.get_popup().id_pressed.emit(0)
	check(not trial.passing.vessel.visible and ship.passing_report().is_empty(),"stop clears the trial")
	check(restored.load_trial(original),"reload baseline")
	var near:=sample(restored,1)
	restored.load_trial(original)
	var far:=sample(restored,2)
	restored.load_trial(original)
	var shallow:=sample(restored,3)
	print("PASSING: near/far/shallow (repulse, suction N; yaw N·m; drift m) ",near," / ",far," / ",shallow)
	check(near.x<-10. and near.y>40. and near.z>30. and near.w>0.08,
		"bow cushion, suction, yaw and actual drift all register")
	# На мелководье судно сильнее отходит от носовой подушки, поэтому
	# максимум последующего притяжения не обязан расти при свободном сносе.
	check(far.y<near.y*0.6 and absf(shallow.x)>absf(near.x)*1.25 and shallow.w>near.w,
		"distance weakens suction; shoaling increases the peak load and actual drift")
	# Начальный хеш из явного legacy-загрузчика. Новая геометрия хода
	# в старом рецепте не меняла этот хеш до первого тика.
	var legacy_recipe: Dictionary=JSON.parse_string(original).recipe
	check(restored.load_blueprint(legacy_recipe.blueprint_json,legacy_recipe.mass_kg,legacy_recipe.kg),
		"create old-style trial without advancing physics")
	var earlier: String=restored.trial_save().replace("\"breakup\":false","\"breakup\":false,\"hull_resistance\":true")
	check(restored.load_trial(earlier),"trial saved before wave resistance stays loadable")
	restored.set_controls(restored.trial_thrust_limit(),0.0)
	restored.set_directed_spectrum("jonswap",8.0,50000.0,47,180.0)
	restored.advance_ticks(100)
	check(restored.wave_drag_n()==0.0,"old hull-resistance trials do not retroactively get wave drag")
	check(restored.load_trial(original),"load the same boat for wave trial")
	var thrust: float=restored.trial_thrust_limit()
	restored.set_controls(thrust,0.0)
	check(restored.set_directed_spectrum("jonswap",8.0,50000.0,47,180.0),"head sea generated")
	restored.advance_ticks(1900)
	var head_force: float=restored.wave_drag_n()
	var head_speed: float=restored.resistance_report()[0]
	var wave_saved: String=restored.trial_save()
	var wave_hash: String=restored.state_hash()
	check(restored.load_trial(wave_saved) and restored.state_hash()==wave_hash
		and absf(restored.wave_drag_n()-head_force)<0.0001,"wave drag survives save and replay")
	restored.load_trial(original)
	restored.set_controls(thrust,0.0)
	check(restored.set_directed_spectrum("jonswap",8.0,50000.0,47,0.0),"following sea generated")
	restored.advance_ticks(1900)
	var follow_force: float=restored.wave_drag_n()
	var follow_speed: float=restored.resistance_report()[0]
	print("PASSING: head/following drag N ",head_force," / ",follow_force,
		"; speed m/s ",head_speed," / ",follow_speed)
	check(head_force>5.0 and follow_force<head_force*0.10 and head_speed<follow_speed,
		"short head waves slow the boat more than following waves")
	print("ACCEPTANCE PASSING: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
