extends Node
## Следуем за настоящими коллизиями: верхний настил выше профилированного,
## а декор над одним из мест не даёт высадиться под ним.
const Walk := preload("res://scripts/onboard_walk.gd")


func _ready() -> void:
	exercise.call_deferred()


func _ticks(count: int) -> void:
	for i in count:
		await get_tree().physics_frame


func exercise() -> void:
	var vessel:=Node3D.new()
	add_child(vessel)
	vessel.position=Vector3(24.0,12.0,17.0)
	vessel.rotation_degrees=Vector3(0.0,33.0,7.0)
	var camera:=Camera3D.new()
	add_child(camera)
	camera.make_current()
	var walk:=Walk.new()
	vessel.add_child(walk)
	var lower:=BoxMesh.new()
	lower.size=Vector3(26.0,0.12,12.0)
	var parts: Array=[
		{"id":1,"kind":"block","at":[-1200,-560,249],"size":[2400,1120,11]},
		{"id":2,"kind":"decor","at":[-165,-245,530],"size":[330,490,20]},
		# Самая высокая деталь помещает стоящего игрока внутри, но
		# закрыта с четырёх сторон. Прежняя посадка выбирала её.
		{"id":3,"kind":"block","at":[-230,-230,690],"size":[460,460,10]},
		{"id":4,"kind":"decor","at":[-230,-230,700],"size":[10,460,240]},
		{"id":5,"kind":"decor","at":[220,-230,700],"size":[10,460,240]},
		{"id":6,"kind":"decor","at":[-220,-230,700],"size":[440,10,240]},
		{"id":7,"kind":"decor","at":[-220,220,700],"size":[440,10,240]},
	]
	walk.setup(vessel,camera,Node3D.new(),parts,null,[{"x":[-13.0,13.0],"width":12.0,"edge_z":[0.06,0.06,0.06],"camber":0.0}],[lower])
	walk.request_start()
	await _ticks(28)
	var landed:=walk.active and walk.view.current and walk.actor.is_on_floor()
	var upper_y:=walk.actor.position.y
	var upper_x:=walk.actor.position.x
	Input.action_press("walk_forward")
	await _ticks(18)
	Input.action_release("walk_forward")
	var can_walk:=absf(walk.actor.position.x-upper_x)>0.3
	var above:=landed and absf(upper_y-2.60)<0.12 and absf(upper_x)>1.65 and can_walk
	print("BOARDING upper outside obstacle: ",above," · pos ",upper_x," / ",upper_y)
	walk.stop()
	walk.preferred_deck=0
	walk.request_start(true)
	await _ticks(28)
	var explicit:=walk.active and walk.actor.is_on_floor() and absf(walk.actor.position.y-0.06)<0.10
	print("BOARDING selected low deck remains intentional: ",explicit)
	walk.stop()
	walk.drawing.free()
	vessel.queue_free()
	await _ticks(2)
	var cage:=Node3D.new()
	add_child(cage)
	var no_escape:=Walk.new()
	cage.add_child(no_escape)
	no_escape.setup(cage,camera,Node3D.new(),parts.slice(2),null)
	var notices: Array[String]=[]
	no_escape.notice.connect(func(message: String): notices.append(message))
	no_escape.request_start()
	await _ticks(8)
	var declined:=not no_escape.active and camera.current and not notices.is_empty()
	print("BOARDING no safe deck keeps exterior camera: ",declined)
	no_escape.drawing.free()
	cage.queue_free()
	camera.queue_free()
	await _ticks(2)
	var game_ok:=await _actual_f_boarding("Грузовой пароход · 136 м",0,28.0)
	var two_deck_ok:=await _actual_f_boarding("Палубы · проба",1,0.0)
	get_tree().quit(0 if above and explicit and declined and game_ok and two_deck_ok else 1)


func _actual_f_boarding(preset: String, selected_low: int, clear_x: float) -> bool:
	var tree:=get_tree()
	if tree.current_scene==self:
		tree.current_scene=null
	tree.change_scene_to_file(TrialSession.EDITOR)
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset(preset):
		return false
	editor.deck_panel._pick(selected_low)
	var top: float=editor.hull.decks[0].edge_z[1]
	editor.find_child("ProjectMenu",true,false).get_popup().id_pressed.emit(10)
	await tree.scene_changed
	var trial=tree.current_scene
	if not trial.slipway:
		return false
	trial.slipway.start.pressed.emit()
	trial.slipway._process(trial.slipway.duration)
	var key:=InputEventKey.new()
	key.physical_keycode=KEY_F
	key.keycode=KEY_F
	key.pressed=true
	trial._unhandled_input(key)
	await _ticks(28)
	var walk: Node3D=trial.onboard
	var before: Vector3=walk.actor.position
	Input.action_press("walk_forward")
	await _ticks(20)
	Input.action_release("walk_forward")
	var result: bool=walk.active and walk.view.current and walk.actor.is_on_floor() and absf(before.x)>=clear_x and before.y>=top-0.35 and walk.actor.position.distance_to(before)>0.45
	print("BOARDING F ignores editor selection on ",preset,": ",result," · ",before," (top ",top,")")
	trial.onboard.stop()
	return result
