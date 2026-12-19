extends Node
## Та же портовая проба и тот же корабль, без двигателя и без ветра.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("PORT CURRENT: ",label,": ",value)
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
	check(harbor.current_menu.selected==0 and dock.current_setting==[0.,0.],
		"порт без течения по умолчанию")
	var start: String=ship.trial_save()
	ship.advance_ticks(1920)
	var still:=report(ship)
	check(absf(still.along-dock.along)<0.002 and still.speed<0.003,"в неподвижной воде катер не сносит")
	check(ship.load_trial(start),"повтор с того же старта")
	harbor.current_menu.select(3)
	harbor.current_menu.item_selected.emit(3)
	harbor.map_button.button_pressed=true
	var live:=report(ship)
	var v := Vector2(live.current_setting[0],live.current_setting[1])
	check(v.is_equal_approx(Vector2(0.45,-0.65)) and live.through_water>live.speed
		and harbor.current_arrows.visible and harbor.current_arrows.get_child_count()>=9,
		"прижимное течение видно на плане и действует на стоящее судно")
	check(absf(ship.port_current_at(dock.berth_x,dock.shore_z).y)<1e-6,
		"поперечное течение обращается в ноль на стенке")
	ship.advance_ticks(1920)
	var moving:=report(ship)
	print("PORT CURRENT: зазор %.3f → %.3f м; снос вдоль %.3f м; ход %.3f м/с" % [
		still.gap,moving.gap,moving.along-still.along,moving.speed])
	check(moving.gap<still.gap-0.09 and moving.along>still.along+0.08 and moving.speed>0.02
		and absf(ship.propeller_report()[0])<0.001,"течение прижимает и сносит катер при нуле оборотов")
	var saved: String=ship.trial_save()
	var hash_on_water: String=ship.state_hash()
	check(ship.load_trial(saved) and ship.state_hash()==hash_on_water and report(ship)==moving
		and JSON.parse_string(ship.replay_verify()).ok,"течение, движение и карта связаны с записанной пробой")
	harbor.current_menu.select(0)
	harbor.current_menu.item_selected.emit(0)
	ship.advance_ticks(1)
	var set_off:=report(ship)
	check(set_off.current_here==[0.,0.] and not harbor.current_arrows.visible and set_off.speed>0.02,
		"снятие течения не останавливает корпус мгновенно")
	print("ACCEPTANCE PORT CURRENT: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
