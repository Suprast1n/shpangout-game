extends Node
## Редактор, сохранение, приказ через консоль и настоящая коллизия крышки.
const SURFACE := preload("res://scripts/deck_surface.gd")
const WALK := preload("res://scripts/onboard_walk.gd")
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("PROFILE HATCH: ",label,": ",value)
	ok=ok and value

func _gates(ship: Node) -> Array:
	var f: Dictionary=JSON.parse_string(ship.flooding_report())
	return f.get("openings",[]).filter(func(o): return o.get("profile_hatch")==0)

func _hit(walk: Node3D, at: Vector3) -> int:
	var ray:=PhysicsRayQueryParameters3D.create(walk.to_global(at+Vector3.UP*0.55),
		walk.to_global(at-Vector3.UP*0.25),WALK.WALK_LAYER)
	var hit:=walk.get_world_3d().direct_space_state.intersect_ray(ray)
	return int(hit.collider.get_meta("opening",0)) if not hit.is_empty() else -1

func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Палубы · проба"):
		tree.quit(1)
		return
	var initial: String=editor.current_json()
	editor.deck_button.pressed.emit()
	var form=editor.deck_panel
	form._pick(0)
	form.hatch_on.button_pressed=true
	form.hatch_fields.x.value=0.05
	form.hatch_fields.y.value=0.025
	form.hatch_fields.l.value=1.1
	form.hatch_fields.w.value=0.95
	form.apply.pressed.emit()
	var saved: String=editor.current_json()
	var upper: Dictionary=editor.hull.decks[0]
	check(saved!=initial and upper.has("hatch") and upper.camber>0., "люк ставится в редакторе и сохраняет профиль")
	if not upper.has("hatch"):
		printerr(editor._status.text)
		tree.quit(1)
		return
	check(editor.undo() and editor.current_json()==initial and editor.redo() and editor.current_json()==saved,
		"у люка обычная отмена действия")
	check(editor.load_json(saved) and editor.current_json()==saved,"чертёж открывается без потери выреза")
	form._pick(0)
	form.hatch_fields.x.value=5.5
	form.apply.pressed.emit()
	check(editor.current_json()==saved,"вырез за кромкой не принимается")

	editor.find_child("LaunchAndWalk",true,false).pressed.emit()
	if tree.current_scene==editor:
		printerr(editor._status.text)
		tree.quit(1)
		return
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var walk=trial.onboard
	for i in 12:
		await tree.physics_frame
	var gate:=_gates(ship)
	check(walk.active and gate.size()>2 and gate.all(func(o): return o.a>=0 and o.b>=0 and not o.open),
		"реальная крышка соединяет верхний и нижний объёмы через группы ячеек")
	if gate.is_empty():
		tree.quit(1)
		return
	var leaf_id:=SURFACE.hatch_id(0)
	var center:=Vector3(0.05,SURFACE.height(upper,0.05,0.025),-0.025)
	var deck_point:=Vector3(-1.1,SURFACE.height(upper,-1.1),0.)
	check(_hit(walk,center)==leaf_id and _hit(walk,deck_point)==0, "закрытая крышка держит контакт отдельно от настила")
	# Реальная команда консоли, состояние меняется по тактам.
	trial._on_opening(int(gate[0].index),"hatch",false)
	ship.advance_ticks(610)
	trial._update_hud()
	for i in 3:
		await tree.physics_frame
	check(_gates(ship).all(func(o): return o.open), "одна команда открывает весь вырез")
	check(_hit(walk,center)==-1 and _hit(walk,deck_point)==0, "выемка действительно свободна для падения, соседний настил остался")
	var replay: String=ship.trial_save()
	var hash: String=ship.state_hash()
	check(ship.load_trial(replay) and ship.state_hash()==hash and JSON.parse_string(ship.replay_verify()).ok,
		"открытый люк сохраняется в испытании и replay")
	trial._on_opening(int(gate[0].index),"hatch",true)
	ship.advance_ticks(610)
	trial._update_hud()
	for i in 3:
		await tree.physics_frame
	check(_gates(ship).all(func(o): return not o.open) and _hit(walk,center)==leaf_id,
		"повторное закрытие возвращает герметичность и контакт")
	print("ACCEPTANCE PROFILE HATCH: ", "PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
