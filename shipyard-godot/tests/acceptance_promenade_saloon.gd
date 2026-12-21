extends Node
## Редактор отделки → чертёж → спуск → открывание двери E и вход в салон.
const Deck := preload("res://scripts/deck_surface.gd")
var ok:=true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("SALOON: ",label,": ",value)
	ok=ok and value


func ticks(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func use_door(trial: Node) -> void:
	var event:=InputEventKey.new()
	event.keycode=KEY_E
	event.physical_keycode=KEY_E
	event.pressed=true
	trial._unhandled_input(event)


func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file(TrialSession.EDITOR)
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Грузовой пароход · 136 м"):
		tree.quit(1)
		return
	editor.deck_button.pressed.emit()
	var panel=editor.deck_panel
	panel._pick(0)
	panel.promenade.button_pressed=true
	panel.glass_from.value=12.
	panel.glass_to.value=60.
	panel.saloon.button_pressed=true
	panel.saloon_side.select(1)
	panel.saloon_at.value=24.
	panel.door_panels.select(2)
	panel.door_handle.select(2)
	panel.door_color.color=Color8(84,123,147)
	panel.apply.pressed.emit()
	var deck: Dictionary=editor.hull.decks[0]
	if not deck.has("saloon"):
		printerr(editor._status.text)
		tree.quit(1)
		return
	var cfg: Dictionary=deck.saloon
	check(float(cfg.panels)==2. and float(cfg.handle)==2. and Color8(int(cfg.color[0]),int(cfg.color[1]),int(cfg.color[2]))==Color8(84,123,147)
		and deck.has("hatch"),"редактор сохраняет цвет, скобу и две филёнки независимо от люка")
	var room=editor.bench.stage.decks.find_child("PromenadeSaloon",true,false)
	if room==null or room.door_face==null:
		tree.quit(1)
		return
	check(room.panels_count==4 and int(room.handle_node.get_meta("style"))==2
		and room.door_face.material_override.albedo_color.is_equal_approx(Color8(84,123,147)),
		"параметры видны на обеих сторонах створки в 3D")
	var saved: String=editor.current_json()
	panel.saloon_at.value=71.
	panel.apply.pressed.emit()
	check(editor.current_json()==saved and editor._status.text.contains("люк"),
		"редактор не ставит салон поверх открываемого люка")
	check(editor.load_json(saved) and editor.current_json()==saved,"отделка держится при повторном открытии")
	editor.deck_panel._pick(0)
	editor.find_child("ProjectMenu",true,false).get_popup().id_pressed.emit(10)
	await tree.scene_changed
	var trial=tree.current_scene
	if not trial.slipway or not trial.onboard:
		tree.quit(1)
		return
	trial.slipway.start.pressed.emit()
	trial.slipway._process(trial.slipway.duration)
	trial.onboard.request_start()
	await ticks(26)
	var walk=trial.onboard
	var door_id:=Deck.SALOON_DOOR_BASE
	if not walk.active or not walk.deck_model.saloon_doors.has(door_id):
		printerr("нет салона или прогулки после спуска")
		tree.quit(1)
		return
	room=walk.deck_model.saloon_doors[door_id]
	var spot: Vector3=room.position
	walk.actor.position=spot+Vector3(0.,0.07,1.08)
	walk.actor.rotation.y=0.0
	walk.view.rotation.x=0.0
	walk.fall_speed=0.
	await ticks(14)
	check(walk.aimed_opening()==door_id and not walk.door_state[door_id].open,
		"закрытая дверь доступна именно для взаимодействия E")
	Input.action_press("walk_forward")
	await ticks(66)
	Input.action_release("walk_forward")
	check(walk.actor.position.z>spot.z+0.19,"закрытая створка блокирует проход")
	use_door(trial)
	await ticks(50)
	check(walk.door_state[door_id].open and absf(room.hinge.rotation.y)>1.4,
		"E поворачивает створку с коллизией, не переключая сцену")
	Input.action_press("walk_forward")
	await ticks(76)
	Input.action_release("walk_forward")
	check(walk.active and walk.actor.is_on_floor() and walk.actor.position.z<spot.z-0.8
		and TrialSession.blueprint==saved,"игрок вошёл в салон на том же сохранённом судне")
	check(not room.can_close(room.to_global(Vector3(0.0,0.06,-0.65))),
		"при закрытии учитывается, стоит ли игрок на пути створки")

	walk.actor.position=spot+Vector3(0.,0.06,-1.34)
	walk.actor.rotation.y=PI
	walk.fall_speed=0.
	await ticks(12)
	# Открытое полотно у левой стойки: смотрим на него изнутри.
	var grab: Vector3=room.hinge.to_global(Vector3(0.61,1.55,0.0))
	var toward: Vector3=walk.to_local(grab)-walk.actor.position
	walk.actor.rotation.y=atan2(-toward.x,-toward.z)
	use_door(trial)
	await ticks(50)
	check(not walk.door_state[door_id].open and absf(room.hinge.rotation.y)<0.02,
		"дверь можно закрыть изнутри")
	print("ACCEPTANCE PROMENADE SALOON: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
