extends Node
## Сравнение двух заходов на одном корпусе и при одинаковом течении.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("PORT MOORING: ",label,": ",value)
	ok=ok and value

func report(ship: Node) -> Dictionary:
	return JSON.parse_string(ship.port_trial_report())

func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Килевой катер · проба"):
		tree.quit(1)
		return
	var menu: MenuButton=editor.find_child("ProjectMenu",true,false)
	menu.get_popup().id_pressed.emit(5)
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var dock:=report(ship)
	var harbor=trial.harbor
	var bow: Button=trial.find_child("BowMooring",true,false)
	var stern: Button=trial.find_child("SternMooring",true,false)
	check(dock.moorings[0].rest==null and dock.moorings[1].rest==null and not bow.disabled
		and not stern.disabled,"у причала доступны два свободных швартова")
	var start: String=ship.trial_save()
	harbor.current_menu.item_selected.emit(1)
	ship.advance_ticks(2880)
	var drifting:=report(ship)
	check(drifting.along>dock.along+0.3,"незакреплённое судно сносит вдоль причала")
	check(ship.load_trial(start),"проба начинается с того же положения")
	harbor.current_menu.item_selected.emit(1)
	bow.pressed.emit()
	check(report(ship).moorings[0].rest!=null and report(ship).moorings[1].rest==null,
		"кнопка закрепляет только носовой швартов")
	stern.pressed.emit()
	var attached:=report(ship)
	check(attached.along==dock.along and attached.speed==dock.speed
		and attached.moorings[0].tension==0. and attached.moorings[1].tension==0.
		and harbor.get_node("BowRope").visible and harbor.get_node("SternRope").visible,
		"оба троса видны, есть слабина, корпус не телепортируется")
	ship.advance_ticks(2880)
	var secured:=report(ship)
	harbor.update_port(secured)
	print("PORT MOORING: снос %.3f → %.3f м; нагрузка %.3f / %.3f кН" % [
		drifting.along-dock.along,secured.along-dock.along,
		secured.moorings[0].tension/1000.,secured.moorings[1].tension/1000.])
	check(absf(secured.along-dock.along)<absf(drifting.along-dock.along)*0.45
		and secured.moorings[1].tension>0.1 and secured.speed<drifting.speed,
		"реальное натяжение кормового троса ограничивает снос")
	var saved: String=ship.trial_save()
	var hash_on_water: String=ship.state_hash()
	check(ship.load_trial(saved) and ship.state_hash()==hash_on_water and report(ship)==secured
		and JSON.parse_string(ship.replay_verify()).ok,"оба швартова переживают запись и повтор")
	stern.pressed.emit()
	bow.pressed.emit()
	var cast_off:=report(ship)
	check(cast_off.moorings[0].rest==null and cast_off.moorings[1].rest==null
		and not harbor.get_node("SternRope").visible and cast_off.speed==secured.speed,
		"оба швартова отданы без скачка скорости")
	ship.advance_ticks(2400)
	check(report(ship).along>cast_off.along+0.23,"после отдачи снова появляется снос")
	print("ACCEPTANCE PORT MOORING: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
