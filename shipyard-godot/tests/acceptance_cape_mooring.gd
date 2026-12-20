extends Node
## Район включается при выходе с верфи. У стенки проверяем тот же HUD
## и модель на локальной копии причала, не ускоряя время рейса.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("CAPE MOORING: ",label,": ",value)
	ok=ok and value


func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file(TrialSession.EDITOR)
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Грузовой пароход · 136 м"):
		tree.quit(1)
		return
	editor.find_child("ProjectMenu",true,false).get_popup().id_pressed.emit(10)
	await tree.scene_changed
	var trial=tree.current_scene
	check(trial.ship.has_cape_berth() and trial.cape_moorings!=null
		and trial.ship.cape_mooring_report()=="{}"
		and not trial.ship.set_cape_mooring(0,true),"в свободном рейсе причал создан; у верфи трос недоступен")

	var ship: Node3D=ClassDB.instantiate("ShipSim")
	add_child(ship)
	ship.process_mode=Node.PROCESS_MODE_DISABLED
	if not ship.load_trial_design(TrialSession.blueprint):
		printerr(ship.last_error())
		tree.quit(1)
		return
	var initial:=ship.position
	var edge:=initial.z+11.4
	check(ship.set_free_quay(PackedVector2Array([Vector2(400,-400),Vector2(400,400)])) and
		ship.set_cape_berth(Vector2(initial.x,edge))
		and ship.set_coastal_land(JSON.stringify([[[initial.x-160.,edge],[initial.x+160.,edge],[initial.x+160.,edge+70.],[initial.x-160.,edge+70.]]]))
		and ship.set_coastal_current(JSON.stringify({"center":[initial.x,initial.z],
			"reach":[540.,130.],"peak":[1.15,-0.85]})), "стационарная стенка и усиленный контрольный поток")
	var column:=VBoxContainer.new()
	add_child(column)
	var view:=preload("res://scripts/cape_moorings.gd").new()
	add_child(view)
	view.setup(ship,column)
	var start: String=ship.trial_save()
	ship.advance_ticks(3600)
	var drifting:=Vector2(ship.position.x-initial.x,ship.position.z-initial.z).length()
	check(drifting>0.15,"на стопе течение сносит незакреплённое судно")
	check(ship.load_trial(start),"начальная поза восстановлена")
	ship.process_mode=Node.PROCESS_MODE_INHERIT
	view.refresh(true)
	var bow: Button=column.find_child("CapeBowLine",true,false)
	var stern: Button=column.find_child("CapeSternLine",true,false)
	check(not bow.disabled and not stern.disabled,"у стенки доступны обе кнопки швартовки")
	bow.pressed.emit()
	stern.pressed.emit()
	check(ship.position==initial and view.get_node("CapeBowRope").visible
		and view.get_node("CapeSternRope").visible,"видны два троса без перемещения корпуса")
	ship.process_mode=Node.PROCESS_MODE_DISABLED
	ship.advance_ticks(3600)
	var held:=Vector2(ship.position.x-initial.x,ship.position.z-initial.z).length()
	var info: Dictionary=JSON.parse_string(ship.cape_mooring_report())
	if not info.has("lines"):
		printerr("У причала не найдены тросы")
		tree.quit(1)
		return
	print("CAPE MOORING: drift %.3f → %.3f m; stern %.2f kN"%[drifting,held,info.lines[1].tension/1000.])
	check(absf(held)<absf(drifting)*0.54 and info.lines[1].tension>0.1,
		"натяжение кормового троса уменьшило снос")
	var saved: String=ship.trial_save()
	var hash_on_water: String=ship.state_hash()
	check(ship.load_trial(saved) and ship.state_hash()==hash_on_water and
		JSON.parse_string(ship.cape_mooring_report())==info and JSON.parse_string(ship.replay_verify()).ok,
		"тросы, точки крепления и натяжение сохраняются")
	ship.process_mode=Node.PROCESS_MODE_INHERIT
	bow.pressed.emit()
	stern.pressed.emit()
	var released:=ship.position
	var cast_off: Dictionary=JSON.parse_string(ship.cape_mooring_report())
	check(not view.get_node("CapeSternRope").visible and
		(cast_off.is_empty() or cast_off.lines[1].rest==null),"отдача убирает тросы")
	ship.process_mode=Node.PROCESS_MODE_DISABLED
	ship.advance_ticks(3600)
	check(Vector2(ship.position.x-released.x,ship.position.z-released.z).length()>0.15,"после отдачи снова появляется снос")
	print("ACCEPTANCE CAPE MOORING: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
