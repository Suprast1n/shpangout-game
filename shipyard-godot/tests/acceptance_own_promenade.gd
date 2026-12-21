extends Node
## Редактор → сохранённый корпус → настоящий спуск → прогулка через границу остекления.
const Deck := preload("res://scripts/deck_surface.gd")
const Walk := preload("res://scripts/onboard_walk.gd")
var ok:=true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("OWN PROMENADE: ",label,": ",value)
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
	var before: String=editor.current_json()
	editor.deck_button.pressed.emit()
	var panel=editor.deck_panel
	panel._pick(0)
	panel.promenade.button_pressed=true
	panel.glass_from.value=18.
	panel.glass_to.value=43.
	panel.wood_finish.button_pressed=true
	panel.apply.pressed.emit()
	var data: Dictionary=editor.hull.decks[0]
	var angles: Array=data.get("promenade",[])
	check(angles.size()==2 and is_equal_approx(float(angles[0]),18.) and is_equal_approx(float(angles[1]),43.)
		and data.follow_hull and data.has("hatch"),
		"редактор записывает границы, не заменяя форму палубы и люк")
	var gallery=editor.bench.stage.decks.find_child("DeckPromenade",true,false)
	if gallery==null:
		printerr(editor._status.text)
		tree.quit(1)
		return
	check(gallery.open_bays>0 and gallery.glazed_bays>0 and not gallery.contacts.is_empty(),
		"модель в 3D содержит открытые и остеклённые пролёты")
	var glass: MeshInstance3D=gallery.get_node_or_null("PromenadeGlazing")
	var ends: PackedVector3Array=editor.bench.stage.decks.outlines[0]
	var x0:=lerpf(data.x[0],data.x[1],0.18)
	var x1:=lerpf(data.x[0],data.x[1],0.43)
	if glass==null:
		tree.quit(1)
		return
	var box:=glass.mesh.get_aabb()
	check(absf(box.position.x-x0)<0.02 and absf(box.end.x-x1)<0.02
		and ends[2].y!=ends[ends.size()-2].y,
		"остекление ровно в заданных границах, кромка имеет седловатость")
	var first_window: Vector3=gallery._window[0][0]
	var edge_at_first: Vector3=gallery._inset(gallery._pair(ends,first_window.x),0)
	check(absf(first_window.z-edge_at_first.z)<0.001 and
		absf(first_window.y-edge_at_first.y-(gallery.RAIL+0.035))<0.001,
		"стекло стоит на фактической кромке, а не на прямой по ширине корпуса")

	var saved: String=editor.current_json()
	check(editor.undo() and editor.current_json()==before,"Ctrl+Z не меняет остальной чертёж")
	check(editor.redo() and editor.current_json()==saved and editor.load_json(saved)
		and editor.current_json()==saved,"redo и повторное открытие сохраняют променад")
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
	for i in 24:
		await tree.physics_frame
	var walk=trial.onboard
	var surface=walk.deck_model
	check(walk.active and trial.slipway.phase==2 and TrialSession.blueprint==saved
		and surface.find_child("DeckPromenade",true,false)!=null,"тот же променад на своём судне после спуска")
	if not walk.active:
		tree.quit(1)
		return
	var start:=x1-1.6
	var z: float=-surface.span_at(0,start,data.width).x-0.82
	var y:=Deck.height(data,start,-z)
	walk.actor.position=Vector3(start,y+0.07,z)
	walk.actor.rotation.y=-PI/2.
	walk.fall_speed=0.
	Input.action_press("walk_forward")
	for i in 240:
		await tree.physics_frame
		if walk.actor.position.x>x1+2.:
			break
	Input.action_release("walk_forward")
	check(walk.active and walk.actor.is_on_floor() and walk.actor.position.x>x1+0.5,
		"пешком перешли из остеклённого участка в открытый на том же корпусе")
	var px:=x1-1.0
	var edge: float=-surface.span_at(0,px,data.width).x
	var height:=Deck.edge_height(data,px)+1.55
	var ray:=PhysicsRayQueryParameters3D.create(walk.to_global(Vector3(px,height,edge-0.45)),
		walk.to_global(Vector3(px,height,edge+0.70)),Walk.WALK_LAYER)
	var glazed_hit: Dictionary=walk.get_world_3d().direct_space_state.intersect_ray(ray)
	check(not glazed_hit.is_empty(),"прозрачное стекло физически удерживает игрока от падения")
	print("ACCEPTANCE OWN PROMENADE: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
