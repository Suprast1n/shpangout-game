extends Node
## Полный путь: верстак → спуск → подъём на верхнюю палубу → закрытая дверь → E.

func _ready() -> void:
	run.call_deferred()

func _expect(condition: bool, label: String) -> bool:
	print("WALK: ",label,": ",condition)
	return condition

func _ticks(n: int) -> void:
	for i in n:
		await get_tree().physics_frame

func _walk(ticks: int) -> void:
	Input.action_press("walk_forward")
	await _ticks(ticks)
	Input.action_release("walk_forward")

func run() -> void:
	var tree := get_tree()
	tree.current_scene = null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor = tree.current_scene
	if not editor.load_preset("Бортовые коридоры"):
		printerr("WALK: could not load test workshop project")
		tree.quit(1)
		return
	var draft: Dictionary = JSON.parse_string(editor.current_json())
	draft.workbench = editor.bench._ints(draft.workbench)
	var bench: Array = draft.workbench.blocks
	for b in bench:
		if b.id == 12:
			b.active = false
	var stair: Dictionary = bench[0].duplicate(true)
	stair.merge({"id":200,"kind":"stairs","name":"Трап игрока","at":[-800,-257,9],
		"size":[400,110,200],"material":"wood"},true)
	var deck: Dictionary = bench[0].duplicate(true)
	deck.merge({"id":201,"kind":"block","name":"Верхняя палуба игрока","at":[-400,-272,200],
		"size":[270,140,9],"material":"wood"},true)
	bench.append(stair)
	bench.append(deck)
	var post: Dictionary = deck.duplicate(true)
	post.merge({"id":202,"name":"Опора палубы","at":[-400,-272,9],"size":[25,10,191]},true)
	bench.append(post)
	editor.load_json(JSON.stringify(draft))
	var launched: String = editor.current_json()
	var custom: Dictionary = JSON.parse_string(launched)
	if not custom.workbench.blocks.any(func(b): return b.id==200):
		printerr("WALK: invalid user project: ",editor._status.text," · ",editor.ship.last_error())
		tree.quit(1)
		return
	editor.find_child("LaunchAndWalk",true,false).pressed.emit()
	if tree.current_scene == editor:
		printerr("WALK: ",editor._status.text)
		tree.quit(1)
		return
	await tree.scene_changed
	var trial = tree.current_scene
	var walker = trial.onboard
	await _ticks(8)
	var ok := _expect(walker.active and walker.view.current and TrialSession.blueprint == launched,
		"launch takes player to the exact workshop hull")
	ok = _expect(walker.actor.position.y > 2.0 and trial.blocks.meshes.has("stairs200"),
		"upper deck is derived from the edited layout") and ok
	await _ticks(14)
	var deck_height: float=walker.actor.position.y
	var jump_key := InputEventKey.new()
	jump_key.keycode=KEY_SPACE
	jump_key.physical_keycode=KEY_SPACE
	jump_key.pressed=true
	trial._unhandled_input(jump_key)
	await _ticks(40)
	ok = _expect(walker.actor.position.y>deck_height+0.55 and not walker.actor.is_on_floor(),
		"Space jumps from the real deck") and ok
	await _ticks(89)
	ok = _expect(absf(walker.actor.position.y-deck_height)<0.11 and walker.actor.is_on_floor(),
		"land on the same deck after jumping") and ok
	Input.action_press("walk_sneak")
	await _ticks(35)
	ok = _expect(walker.crouching and walker.capsule.height<1.50 and walker.view.position.y<1.50,
		"Ctrl visibly crouches and shortens the boarding capsule") and ok
	Input.action_release("walk_sneak")
	await _ticks(32)
	ok = _expect(not walker.crouching and walker.capsule.height>1.72 and walker.view.position.y>1.56,
		"release Ctrl and stand again on the same deck") and ok
	ok = _expect(InputMap.action_get_events("walk_run")[0].physical_keycode==KEY_SHIFT and
		InputMap.action_get_events("walk_sneak")[0].physical_keycode==KEY_CTRL,"Shift runs and Ctrl sneaks") and ok
	walker.actor.position = Vector3(-8.8,2.1,2.02)
	walker.actor.rotation.y = -PI/2.
	await _ticks(20)
	var at_start: Vector3=walker.actor.position
	await _walk(30)
	var stroll_distance: float=walker.actor.position.x-at_start.x
	walker.actor.position=at_start
	Input.action_press("walk_run")
	await _walk(30)
	var run_distance: float=walker.actor.position.x-at_start.x
	Input.action_press("walk_sneak")
	await _ticks(8)
	ok = _expect(stroll_distance>0.3 and run_distance>1.45*stroll_distance and walker.crouching,
		"Shift runs faster on deck and Ctrl overrides Shift") and ok
	Input.action_release("walk_run")
	Input.action_release("walk_sneak")
	# Ведём игрока к лестнице с нижней палубы, не меняя саму физику.
	walker.actor.position = Vector3(-8.8,0.12,2.02)
	walker.actor.rotation.y = -PI/2.
	await _ticks(12)
	await _walk(275)
	ok = _expect(walker.actor.position.x > -3.8 and walker.actor.position.y > 2.0,
		"climb the actual stairs onto the upper deck") and ok

	walker.actor.position = Vector3(-1.3,0.12,2.02)
	walker.actor.rotation.y = -PI/2.
	await _ticks(12)
	await _walk(90)
	ok = _expect(walker.actor.position.x < -0.19 and walker.aimed_opening()==12,
		"closed leaf blocks walking and is selected by the crosshair") and ok
	var use_key := InputEventKey.new()
	use_key.physical_keycode=KEY_E
	use_key.pressed=true
	trial._unhandled_input(use_key)
	await _ticks(30)
	var flood: Dictionary = JSON.parse_string(trial.ship.flooding_report())
	var gate: Array = flood.openings.filter(func(o): return o.component_id==12)
	ok = _expect(not gate.is_empty() and gate[0].open,
		"interaction opens the same door used in flooding simulation") and ok
	await _walk(110)
	ok = _expect(walker.actor.position.x > 0.6,
		"opened leaf leaves the doorway walkable") and ok
	trial.ship.set_wave(0.25,18.0,0.)
	var before: Vector3 = walker.actor.position
	await _ticks(180)
	ok = _expect(walker.actor.position.distance_to(before)<0.12,
		"the vessel carries a standing player during motion") and ok

	var exit := InputEventKey.new()
	exit.keycode=KEY_ESCAPE
	exit.pressed=true
	trial._unhandled_input(exit)
	ok = _expect(not walker.active and trial.get_node("Camera").current and trial.get_node("HUD").visible,
		"orbit and ship controls are restored") and ok
	ok = _expect(JSON.parse_string(trial.ship.replay_verify()).ok,
		"walking does not break the sea simulation replay") and ok
	print("ACCEPTANCE WALK: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
