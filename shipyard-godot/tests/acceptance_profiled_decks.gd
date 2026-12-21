extends Node
## Полный путь: профиль двух палуб → ходьба по одному и тому же судну.
func _ready() -> void:
	get_tree().create_timer(45.,true).timeout.connect(func():
		printerr("DECKS: сценарий не завершился")
		get_tree().quit(1))
	run.call_deferred()

func _expect(condition: bool,label: String) -> bool:
	print("DECKS: ",label,": ",condition)
	return condition

func _ticks(n: int) -> void:
	for i in n:
		await get_tree().physics_frame

func run() -> void:
	var tree := get_tree()
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor = tree.current_scene
	if not editor.load_preset("Килевой катер · проба"):
		tree.quit(1)
		return
	var model: Dictionary = editor.bench.data.duplicate(true)
	model.blocks=model.blocks.filter(func(b):return b.kind=="keel")
	editor.bench._commit(model)
	editor.deck_button.pressed.emit()
	var panel = editor.deck_panel
	var upper := {"name":"Верхняя с седловатостью","x":[-3.8,3.8],"width":2.0,
		"edge_z":[2.69,2.67,2.95],"camber":0.11,"thickness":0.025}
	var lower := {"name":"Нижняя ровная","x":[-3.4,3.4],"width":1.2,
		"edge_z":[0.72,0.72,0.72],"camber":0.0,"thickness":0.025}
	panel._new_form()
	panel._values(upper)
	panel.apply.pressed.emit()
	panel._new_form()
	panel._values(lower)
	panel.apply.pressed.emit()
	if not _expect(editor.hull.get("decks",[]).size()==2,"create upper and lower in the editor"):
		printerr(editor._status.text)
		tree.quit(1)
		return
	var ok := _expect(editor.view_choice.selected==1 and editor.deck_panel.visible,
		"longitudinal deck editor opens in the profile view")
	# Редактируем именно ручку в «Боке», а не только числовое поле.
	panel._pick(0)
	var lower_before: Array = editor.hull.decks[1].edge_z.duplicate()
	await tree.process_frame
	editor._view._fit(editor.hull.frames)
	var h: Vector2 = editor._view._to_screen(Vector2(upper.x[1],upper.edge_z[2]))
	editor._view._press(h,editor.hull.frames)
	ok = _expect(editor._view._deck_handle==2,"pick the bow handle on the profile") and ok
	editor._view.deck_height_dragged.emit(0,2,2.97)
	editor._view._deck_handle=-1
	ok = _expect(is_equal_approx(editor.hull.decks[0].edge_z[2],2.97) and editor.hull.decks[1].edge_z==lower_before,
		"moving bow height leaves lower deck untouched") and ok
	var rule := preload("res://scripts/deck_surface.gd")
	var bow_x: float = editor.hull.decks[0].x[1]
	var end_height: float = rule.edge_height(editor.hull.decks[0],bow_x)
	ok = _expect(end_height-rule.edge_height(editor.hull.decks[0],bow_x-0.05)>0.003,
		"the smooth bow reaches the end with a nonzero slope") and ok
	panel.straight.button_pressed=true
	var d: Dictionary = editor.hull.decks[0]
	var before_insert: float=rule.edge_height(d,bow_x-0.23)
	panel.add_point.pressed.emit()
	d=editor.hull.decks[0]
	if not d.has("profile"):
		printerr("DECKS: no profile added: ",editor._status.text, " · ",panel.add_point.disabled," · ",panel.applying_new)
		tree.quit(1)
		return
	ok = _expect(d.profile.size()==4 and is_equal_approx(rule.edge_height(d,bow_x-0.23),before_insert),
		"add a fourth control point without flattening the straight bow") and ok
	var new_z: float = d.profile[1][1]
	editor._view.deck_height_dragged.emit(0,1,new_z+0.01)
	d=editor.hull.decks[0]
	ok = _expect(d.profile[1][1]>new_z and
		is_equal_approx(rule.edge_height(d,bow_x)-rule.edge_height(d,bow_x-0.5),
			rule.edge_height(d,bow_x-0.5)-rule.edge_height(d,bow_x-1.0)),
		"the added control moves and the bow still has constant slope") and ok
	editor._set_mode(0)
	editor._view._fit(editor.hull.frames)
	var f: Dictionary = editor.hull.frames[editor.selected_frame]
	var center_h := preload("res://scripts/deck_surface.gd").height(editor.hull.decks[0],f.station)
	editor._view._press(editor._view._to_screen(Vector2(0.,center_h)),editor.hull.frames)
	ok = _expect(editor._view._deck_handle==preload("res://scripts/deck_surface.gd").CAMBER_HANDLE,"pick the transverse crown of the selected deck") and ok
	editor._view.deck_height_dragged.emit(0,rule.CAMBER_HANDLE,center_h+0.02)
	editor._view._deck_handle=-1
	ok = _expect(is_equal_approx(editor.hull.decks[0].camber,0.13),"transverse camber has its own handle") and ok
	var saved: String = editor.current_json()
	ok = ok and editor.load_json(saved) and editor.current_json()==saved

	for idx in [0,1]:
		editor.deck_panel._pick(idx)
		editor.find_child("LaunchAndWalk",true,false).pressed.emit()
		if tree.current_scene==editor:
			printerr(editor._status.text)
			tree.quit(1)
			return
		await tree.scene_changed
		var trial = tree.current_scene
		await _ticks(20)
		var walk = trial.onboard
		ok = _expect(walk.active and walk.preferred_deck==idx and TrialSession.blueprint==saved,
			"chosen deck spawns on the same saved hull") and ok
		if not walk.active:
			printerr(walk.last_message)
			tree.quit(1)
			return
		var from: Vector3 = walk.actor.position
		Input.action_press("walk_forward")
		await _ticks(69)
		Input.action_release("walk_forward")
		await _ticks(8)
		var at: Vector3 = walk.actor.position
		var climbed := (at.y-from.y)>0.10 if idx==0 else absf(at.y-from.y)<0.035
		print("deck movement ",idx," x ",from.x," → ",at.x," rise=",at.y-from.y)
		ok = _expect(walk.active and walk.actor.is_on_floor() and at.x>from.x+1.0 and climbed,
			"walk rises on upper deck and stays level on lower deck") and ok
		ok = _expect(JSON.parse_string(trial.ship.replay_verify()).ok,
			"profiled floor survives trial replay") and ok
		if idx==0:
			walk.stop()
			var key := InputEventKey.new()
			key.keycode=KEY_F11
			key.pressed=true
			trial._unhandled_input(key)
			await tree.scene_changed
			editor=tree.current_scene
	print("ACCEPTANCE PROFILED DECKS: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
