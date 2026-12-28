extends Node
## Редактор → залитая палуба → одна и та же проба с включённым и выключенным стоком.
const DESIGN := "res://tests/fixtures/deck_scupper.json"
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("DECK SCUPPER: ",label,": ",value)
	ok=ok and value

func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_json(FileAccess.get_file_as_string(DESIGN)):
		tree.quit(1)
		return
	var before: String=editor.current_json()
	var toggle: CheckButton=editor.find_child("DeckScuppers",true,false)
	check(not toggle.button_pressed,"старый чертёж открывается без добавочных отверстий")
	toggle.button_pressed=true
	var after: String=editor.current_json()
	check(JSON.parse_string(after).get("deck_scuppers",false),"переключатель записан в чертёж")
	check(editor.undo() and not toggle.button_pressed and editor.current_json()==before
		and editor.redo() and toggle.button_pressed and editor.current_json()==after,
		"переключатель поддерживает отмену и повтор")
	check(editor.load_json(after) and toggle.button_pressed,"настройка переживает повторное открытие чертежа")
	editor.handoff_to_simulation()
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var graph: Dictionary=JSON.parse_string(ship.flooding_report())
	var slots: Array=graph.openings.filter(func(o): return o.kind=="scupper")
	check(not slots.is_empty() and slots.all(func(o): return o.a>=0 and o.b==-1 and not o.operable),
		"створки отводят воду только из настила за борт")
	var results: Array[Vector3]=[]
	for on in [true,false]:
		# В обоих рейсах включаем одинаковую качку и повреждение обшивки.
		check(ship.load_trial_design(after if on else before) and ship.attach_build()
			and ship.set_coupled_water(true), "одинаковые условия старта")
		ship.set_wave(3.2,30.0,-TAU*3.6/30.0)
		ship.advance_ticks(15)
		var wet: float=ship.deck_water_m3()
		var liters:=0.0
		# Мгновенное выключение гребня под катером вызывает удар днищем.
		# Уводим гребень за секунду, проверяем отсутствие пробоины.
		for i in 240:
			if i < 120:
				ship.set_wave(3.2*(119-i)/120.0,30.0,-TAU*3.6/30.0)
			ship.advance_ticks(1)
			liters+=ship.deck_scupper_lps()/120.0
		var remains: float=ship.deck_water_m3()
		check(JSON.parse_string(ship.slamming_report()).breach_count==0, "обшивка цела")
		results.append(Vector3(wet,remains,liters))
		check(wet>0.02 and absf(ship.flood_volume_m3()-remains)<0.00001,"палуба намокла, под закрытым люком сухо")
		if on:
			var hash_on_water: String=ship.state_hash()
			var saved: String=ship.trial_save()
			check(ship.load_trial(saved) and ship.state_hash()==hash_on_water and JSON.parse_string(ship.replay_verify()).ok,
				"сток воспроизводится после сохранения")
	print("DECK SCUPPER: после гребня %.3f / %.3f м³; остаток %.3f / %.3f м³; сток %.3f л" % [
		results[0].x,results[1].x,results[0].y,results[1].y,results[0].z])
	check(absf(results[0].x-results[1].x)<1e-7 and results[0].z>0.5 and results[1].z<0.00001 and results[0].y<results[1].y,
		"по тому же гребню шпигаты уменьшают оставшийся объём на палубе")
	print("ACCEPTANCE DECK SCUPPER: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
