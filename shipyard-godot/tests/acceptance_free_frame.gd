extends Node
## Полный путь от кликов по стапелю до проверки контакта со скошенным листом.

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
	tree.root.size=Vector2i(1280,720)
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var e=tree.current_scene
	var b=e.bench
	e.load_preset("Пустой стапель")
	b.frames.fold.folded=false
	b.frames.refresh()
	b.frames.shape.pressed.emit()
	e._set_mode(4)
	e.stringer_button.pressed.emit()
	e.plate_button.pressed.emit()
	b.build_on_deck.pressed.emit()
	var s=b.stage
	var tool=b.house
	tool.fold.folded=false
	await tree.process_frame
	tool.layer.select(3)
	tool.fields["Длина палубы"].value=1100 # Свободная площадка и проход за пределами рубки.
	tool.rails.button_pressed=false
	# Кнопка прежней панели скрыта. Ставим сгенерированный настил в тот же чертёж.
	if not _expect(tool._generate().is_empty(), "generate deck"):
		tree.quit(1)
		return
	var deck_data: Dictionary = b.data.duplicate(true)
	b.Select.paste(deck_data, {"blocks":tool.parts, "links":[]}, Vector3i(b.Select.bounds(tool.parts).position))
	b._commit(deck_data)
	b.ids.clear()
	b._update()
	e.yard.open_page(4) # Инструмент каркаса доступен на странице «Надстройка».
	var manual=b.manual
	manual.fold.folded=false
	await tree.process_frame
	var z: float=(s.plane+8)*0.01
	s.yaw=0.1
	s.pitch=1.46
	s.target=Vector3(0,z,0)
	s.extent=11
	s._camera()
	s.visible_grid=false
	s.update_grid()
	var points := [Vector2(-2.5,-0.75),Vector2(-2.5,-1.75),Vector2(1.5,-1.75),
		Vector2(2.5,-0.75),Vector2(2.5,0.75),Vector2(1.5,1.75),Vector2(-2.5,1.75),Vector2(-2.5,0.75)]
	for p in points:
		_click(s,p,z)
	var posts: Array=b.data.blocks.filter(func(p):return p.kind=="pillar")
	var ok := _expect(posts.size()==8 and posts.all(func(p):return p.at[2]==roundi(z*100)),"snap eight posts to real deck")
	manual.mode.select(1)
	manual.reset()
	for p in points+[points[0]]:
		_click(s,p,z+1.2)
	ok = _expect(s.spans.layout.size()==8,"close polygon with eight beams") and ok
	manual.mode.select(2)
	manual.reset()
	for p in points:
		_click(s,p,z+1.2)
	ok = _expect(s.spans.layout.size()==15,"leave entry open under aft beam") and ok
	if not ok:
		print(manual.info.text,e._status.text,posts.map(func(p):return p.at))
		tree.quit(1)
		return
	var built: String=e.current_json()
	manual.mode.select(4)
	manual.reset()
	_click(s,points[3],z+1.2)
	_click(s,points[2],z+1.2)
	ok = _expect(s.spans.layout.size()==14 and e.undo() and e.current_json()==built,"remove one diagonal sheet and undo") and ok
	manual.mode.select(5)
	manual.reset()
	var old_length: float=s.spans.layout[2].size[0]
	_click(s,points[3],z+1.2)
	_click(s,Vector2(2.75,-0.75),z)
	ok = _expect(s.spans.layout.size()==15 and s.spans.layout[2].size[0]>old_length and
		e.undo() and e.current_json()==built,"reshape connected spans and undo") and ok
	var fragment: Dictionary=b.Select.extract(b.data,[posts[2].id,posts[3].id])
	var copied: Dictionary=b.data.duplicate(true)
	var ids: Array=b.Select.paste(copied,fragment,Vector3i(0,0,800))
	ok = _expect(copied.spans.size()==17 and copied.spans.back().a in ids and copied.spans.back().b in ids,"remap span on copy") and ok
	b.Select.remove(copied,[ids[0]])
	ok = _expect(copied.spans.size()==15,"remove dependent spans with post") and ok
	# Flare the front while keeping the rear doorway vertical.
	manual.mode.select(6)
	manual.reset()
	for i in [3,4,5]:
		_click(s,points[i],z+1.2)
		var delta := Vector2(0.5,0) if i!=5 else Vector2(0,0.5)
		_click(s,points[i]+delta,z+2.4)
	ok = _expect(b.data.blocks.filter(func(p):return p.has("tip")).size()==3,"edit post tips") and ok
	var flared: String=e.current_json()
	ok = _expect(e.undo() and e.redo() and e.current_json()==flared,"restore flared wall") and ok
	manual.mode.select(2)
	manual.reset()
	_click(s,points[7],z+1.2)
	_click(s,points[0],z+1.2)
	manual.mode.select(7)
	manual.reset()
	manual.lining.select(2)
	manual.finish.select(1)
	manual._finish_changed(1)
	manual.opening_width.value=950
	var before: String=e.current_json()
	_click(s,points[1],z+1.2)
	_click(s,points[2],z+1.2)
	ok = _expect(before==e.current_json(),"oversize cut leaves sheet intact") and ok
	manual.reset()
	for i in range(1,6):
		manual.opening_width.value=265 if i in [1,5] else 100
		for j in [i,i+1]:
			var p: Vector2=points[j]
			if j in [3,4]:
				p.x+=0.25
			if j==5:
				p.y+=0.25
			_click(s,p,z+1.2)
		manual.reset()
	manual.finish.select(2)
	manual._finish_changed(2)
	manual.opening_width.value=100
	_click(s,points[7],z+1.2)
	_click(s,points[0],z+1.2)
	manual.reset()
	ok = _expect(s.spans.leaves.size()==6,"five glazed openings and one door") and ok
	if not ok:
		print(e._status.text,manual.info.text,s.spans.leaves.keys())
		tree.quit(1)
		return
	built=e.current_json()
	e.find_child("LaunchAndWalk",true,false).pressed.emit()
	if tree.current_scene==e:
		printerr(e._status.text)
		tree.quit(1)
		return
	await tree.scene_changed
	var walker=tree.current_scene.onboard
	var net: Dictionary=JSON.parse_string(tree.current_scene.ship.flooding_report())
	ok = _expect(net.openings.filter(func(o):return o.kind=="window" and o.has("span_index")).size()==5 and
		net.openings.any(func(o):return o.kind=="door" and o.has("span_index")),"six hydraulic leaves") and ok
	if not tree.current_scene.ship.can_process():
		tree.current_scene._toggle_pause()
	await _ticks(10)
	ok = _expect(walker.active and TrialSession.blueprint==built and walker.span_layout.size()==16,"launch with exact layout") and ok
	walker.actor.position=Vector3(-3,z+0.03,0)
	walker.actor.rotation.y=-PI/2
	await _ticks(12)
	await _walk(20)
	var door_id: int=walker.aimed_opening()
	ok = _expect(door_id < -1 and walker.actor.position.x< -2.72,"closed door blocks entry") and ok
	walker.interact()
	await _ticks(4)
	tree.current_scene._update_hud()
	net = JSON.parse_string(tree.current_scene.ship.flooding_report())
	ok = _expect(net.openings.any(func(o):return int(o.get("span_index",-1)) == -door_id-2 and o.open),"E opens hydraulic door_id") and ok
	await _walk(68)
	ok = _expect(walker.actor.position.x>-2,"open door and walk into cabin") and ok
	walker.actor.position=Vector3(-0.5,z+0.03,0.4)
	walker.actor.rotation.y=PI
	await _ticks(10)
	var pane_id: int=walker.aimed_opening()
	if pane_id>=-1:
		printerr("No window in front of player")
		tree.quit(1)
		return
	var pane: Node3D=walker.span_model.leaves[pane_id].pivot
	walker.interact()
	await _ticks(3)
	tree.current_scene._update_hud()
	net = JSON.parse_string(tree.current_scene.ship.flooding_report())
	ok = _expect(net.openings.any(func(o):return int(o.get("span_index",-1)) == -pane_id-2 and o.open),"E opens hydraulic pane_id") and ok
	ok = _expect(pane_id!=door_id and not pane.basis.is_equal_approx(Basis.IDENTITY),
		"open window from inside the cabin") and ok
	walker.actor.position=Vector3(1.0,z+0.03,0.25)
	walker.actor.rotation.y=-3*PI/4
	await _ticks(12)
	await _walk(92)
	var foot: Vector3=walker.actor.position
	ok = _expect(foot.x+foot.z<3.3 and foot.x+foot.z>2.8,"stop against diagonal plate") and ok
	print("ACCEPTANCE FREE FRAME: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)

func _click(s, p: Vector2, height: float) -> void:
	var click := InputEventMouseButton.new()
	click.button_index=MOUSE_BUTTON_LEFT
	click.pressed=true
	click.position=s.camera.unproject_position(Vector3(p.x,height,-p.y))
	s._gui_input(click)
