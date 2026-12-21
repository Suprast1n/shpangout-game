extends Node
## Полный интерфейс у угольной стенки; исходные условия подаются в ядро
## на локальной позиции, чтобы не прокручивать весь путь от верфи.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("COAL MOORING: ",label,": ",value)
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
	check(trial.ship.has_strait() and trial.coal_moorings!=null
		and trial.ship.coal_mooring_report()=="{}"
		and not trial.ship.set_coal_mooring(0,true),"при выходе с верфи швартовов Угольной гавани нет в меню")
	var ship: Node3D=ClassDB.instantiate("ShipSim")
	add_child(ship)
	ship.process_mode=Node.PROCESS_MODE_DISABLED
	if not ship.load_trial_design(TrialSession.blueprint):
		printerr(ship.last_error())
		tree.quit(1)
		return
	var initial:=ship.position
	var edge:=initial.z+11.4
	var x:=initial.x
	var spec: Dictionary={
		"berths":[[x+2800.,edge],[x,edge]],
		"shores":[[[x+1320.,-570.],[x+1740.,-570.],[x+1740.,-165.],[x+1320.,-165.]],
			[[x-160.,edge],[x+160.,edge],[x+160.,edge+70.],[x-160.,edge+70.]]],
		"bank":{"center":[x+1420.,0.],"half":[430.,132.],"apron":[72.,51.],
			"channel":[32.,30.,35.],"depths":[44.,4.65,8.5]},
	}
	var configured: bool=ship.set_free_quay(PackedVector2Array([Vector2(400,-400),Vector2(400,400)])) 		and ship.set_strait(JSON.stringify(spec)) and ship.set_wind_only(18.,70.)
	check(configured,"корабль на стопе у угольной стенки, контрольный ветер")
	if not configured:
		tree.quit(1)
		return
	var column:=VBoxContainer.new()
	add_child(column)
	var view:=preload("res://scripts/cape_moorings.gd").new()
	add_child(view)
	view.setup(ship,column,true)
	var start: String=ship.trial_save()
	ship.advance_ticks(4200)
	var drifting:=Vector2(ship.position.x-initial.x,ship.position.z-initial.z).length()
	check(drifting>0.20,"незакреплённое судно сносит ветром")
	check(ship.load_trial(start),"исходная позиция восстановлена")
	ship.process_mode=Node.PROCESS_MODE_INHERIT
	view.refresh(true)
	var bow: Button=column.find_child("CoalBowLine",true,false)
	var stern: Button=column.find_child("CoalSternLine",true,false)
	check(not bow.disabled and not stern.disabled,"доступны два швартова Угольной гавани")
	bow.pressed.emit()
	stern.pressed.emit()
	check(ship.position==initial and view.get_node("CoalBowRope").visible
		and view.get_node("CoalSternRope").visible,"видимые тросы не перемещают корпус при подаче")
	ship.process_mode=Node.PROCESS_MODE_DISABLED
	ship.advance_ticks(4200)
	var held:=Vector2(ship.position.x-initial.x,ship.position.z-initial.z).length()
	var info: Dictionary=JSON.parse_string(ship.coal_mooring_report())
	if not info.has("lines"):
		tree.quit(1)
		return
	var tension: float=maxf(float(info.lines[0].tension),float(info.lines[1].tension))
	print("COAL MOORING: снос %.3f → %.3f м; натяжение %.2f кН"%[drifting,held,tension/1000.])
	check(held<drifting*0.68 and tension>0.1,"натянутые тросы действительно удерживают судно под краном")
	var saved: String=ship.trial_save()
	var hash_on_water: String=ship.state_hash()
	check(ship.load_trial(saved) and ship.state_hash()==hash_on_water and
		JSON.parse_string(ship.coal_mooring_report())==info and JSON.parse_string(ship.replay_verify()).ok,
		"точки крепления и натяжение совпадают после загрузки и повтора")
	ship.process_mode=Node.PROCESS_MODE_INHERIT
	bow.pressed.emit()
	stern.pressed.emit()
	var released:=ship.position
	var cast_off: Dictionary=JSON.parse_string(ship.coal_mooring_report())
	check(not view.get_node("CoalSternRope").visible and
		not cast_off.is_empty() and cast_off.lines[1].rest==null,"отдача размыкает обе связи")
	ship.process_mode=Node.PROCESS_MODE_DISABLED
	ship.advance_ticks(4200)
	check(Vector2(ship.position.x-released.x,ship.position.z-released.z).length()>0.20,
		"после отхода судно снова реагирует на ветер")
	print("ACCEPTANCE COAL MOORING: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
