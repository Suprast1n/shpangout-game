extends Node
## Полный запуск из редактора и восстановление нового и старого испытаний.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("HULL RESISTANCE: ",label,": ",value)
	ok=ok and value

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
	var rest: PackedFloat64Array=ship.resistance_report()
	check(rest.size()==3 and rest[0]<0.02 and rest[1]<2.0 and rest[2]>10.0,
		"launch enables the new model; resting hull has wetted area but nearly zero drag")
	check(trial.report.text.contains("Сопротивление:") and trial.report.text.contains("Смоченная обшивка:"),
		"приборы показывают текущее сопротивление и площадь")
	ship.set_controls(ship.trial_thrust_limit(),0.0)
	ship.advance_ticks(2400)
	var underway: PackedFloat64Array=ship.resistance_report()
	check(underway.size()==3 and underway[0]>0.75 and underway[1]>40.0,
		"thrust moves the hull and builds measurable water resistance")
	ship.set_controls(0.0,0.0)
	ship.advance_ticks(1400)
	var coasting: PackedFloat64Array=ship.resistance_report()
	print("HULL RESISTANCE: speed %.3f → %.3f m/s; resistance %.1f N" % [
		underway[0],coasting[0],underway[1]])
	check(coasting[0]>0.2 and coasting[0]<underway[0]*0.94 and coasting[1]<underway[1],
		"coasting loses speed without an instant stop")
	var save_text: String=ship.trial_save()
	var hash_on_water: String=ship.state_hash()
	var inspector: Node=ClassDB.instantiate("ShipSim")
	add_child(inspector)
	inspector.process_mode=Node.PROCESS_MODE_DISABLED
	check(inspector.load_trial(save_text) and inspector.state_hash()==hash_on_water and
		inspector.resistance_report()==coasting and JSON.parse_string(inspector.replay_verify()).ok,
		"saved trial restores the same model and replays every tick")
	var old_hull:=FileAccess.get_file_as_string("res://blueprints/barge.json")
	check(inspector.load_blueprint(old_hull,123000.0,1.5),"legacy load still succeeds")
	inspector.set_controls(20000.0,0.0)
	inspector.advance_ticks(240)
	var legacy: String=inspector.trial_save()
	var legacy_hash: String=inspector.state_hash()
	check(not JSON.parse_string(legacy).recipe.has("hull_resistance"),"legacy recipe omits the new flag")
	check(inspector.load_trial(legacy) and inspector.state_hash()==legacy_hash and
		inspector.resistance_report().is_empty(),"old saves still use their original motion model")
	check(not inspector.dynamic_resistance(),"старое испытание не меняет модель")
	var ladoga:=FileAccess.get_file_as_string("res://blueprints/bilge_main.json")
	check(inspector.load_trial_design(ladoga) and inspector.attach_build()
		and inspector.set_coupled_water(true) and inspector.dynamic_resistance(),
		"в новом рейсе Ладоги включён пересчёт подводной части")
	# Снимаем флаг до первого тика, сохраняя точность чисел и хешей в JSON.
	var fixed_recipe: String=inspector.trial_save().replace('"dynamic_resistance":true,','')
	var dry: PackedFloat64Array=inspector.resistance_report()
	var draft: float=inspector.draft()
	check(inspector.make_breach(14,0.12,0.77)>=0,"пробоина 1200 см²")
	inspector.advance_ticks(3600)
	var wet: PackedFloat64Array=inspector.resistance_report()
	print("Ладога, 30 с: %.3f м³, осадка %.4f → %.4f м, площадь %.3f → %.3f м²" % [
		inspector.flood_volume_m3(),draft,inspector.draft(),dry[2],wet[2]])
	check(inspector.flood_volume_m3()>2.0 and inspector.draft()>draft and wet[2]>dry[2]+0.1,
		"по мере затопления смоченная площадь растёт")
	var flooded: String=inspector.trial_save()
	var flooded_hash: String=inspector.state_hash()
	check(inspector.load_trial(flooded) and inspector.dynamic_resistance()
		and inspector.state_hash()==flooded_hash and inspector.resistance_report()==wet
		and JSON.parse_string(inspector.replay_verify()).ok,
		"после загрузки совпадают хеш, сопротивление, площадь и повтор")
	check(inspector.load_trial(fixed_recipe) and not inspector.dynamic_resistance(),
		"рецепт до пересчёта площадей сохраняет исходную модель")
	var initial_area: float=inspector.resistance_report()[2]
	check(inspector.make_breach(14,0.12,0.77)>=0,"та же пробоина на старой модели")
	inspector.advance_ticks(1200)
	check(inspector.draft()>draft and inspector.resistance_report()[2]==initial_area,
		"в старом рейсе площадь остаётся исходной при изменении осадки")
	print("ACCEPTANCE HULL RESISTANCE: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
