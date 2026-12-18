extends Node
## Рубка от открытого набора до отделки и подъём по трапу после спуска.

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
	var tool=b.house
	var z: int=b.stage.plane
	var bare: String=e.current_json()
	tool.fold.folded=false
	await tree.process_frame
	tool.fields["Ширина палубы"].value=530
	tool.fields["Длина палубы"].value=780
	tool.fields["Длина рубки"].value=540
	tool.fields["Ширина рубки"].value=280
	tool.fields["Окон на борт"].value=4
	var ok := _expect(tool.preview.visible and bare==e.current_json(),"non-destructive preview")
	tool._build()
	var frame: String=e.current_json()
	ok = _expect(b.data.blocks.any(func(p):return p.kind=="pillar") and
		not b.data.blocks.any(func(p):return p.kind=="window"),"open structural frame") and ok
	tool.fold.folded=false
	await tree.process_frame
	tool._build()
	var clad: String=e.current_json()
	ok = _expect(b.data.blocks.any(func(p):return p.kind=="window") and e.undo() and
		e.current_json()==frame and e.redo() and e.current_json()==clad,"independent shell and undo") and ok
	tool.fold.folded=false
	await tree.process_frame
	tool._build()
	ok = _expect(b.data.blocks.any(func(p):return p.kind=="decor"),"removable wood panels") and ok
	tool.fold.folded=false
	await tree.process_frame
	tool._strip()
	ok = _expect(e.current_json()==clad,"strip panels without changing structure") and ok
	tool.fold.folded=false
	await tree.process_frame
	tool._raise()
	tool.fields["Скос в носу"].value=30
	tool.fields["Длина рубки"].value=380
	tool.fields["Окон на борт"].value=3
	tool.stairs.button_pressed=true
	tool._build()
	tool.fold.folded=false
	await tree.process_frame
	tool.roof.button_pressed=true
	tool._build()
	ok = _expect(b.data.blocks.any(func(p):return p.name=="Крыша") and
		b.data.blocks.any(func(p):return p.kind=="stairs"),"upper wheelhouse with stairwell") and ok
	var launched: String=e.current_json()
	e.find_child("LaunchAndWalk",true,false).pressed.emit()
	if tree.current_scene==e:
		printerr(e._status.text)
		tree.quit(1)
		return
	await tree.scene_changed
	var walker=tree.current_scene.onboard
	var net: Dictionary=JSON.parse_string(tree.current_scene.ship.flooding_report())
	ok = _expect(net.compartments.any(func(c):return c.bounds_m[2]>=3.0) and
		net.openings.any(func(o):return o.name=="Лестница"),"upper deck drains via stairwell") and ok
	await _ticks(10)
	ok = _expect(walker.active and TrialSession.blueprint==launched,"launch exact design") and ok
	walker.actor.position=Vector3(-2.2,z*0.01+0.12,2.1)
	walker.actor.rotation.y=-PI/2
	await _ticks(12)
	await _walk(205)
	ok = _expect(walker.actor.position.y>z*0.01+2.42 and walker.actor.position.x>1.55,
		"walk through the opening to the upper gallery") and ok
	print("ACCEPTANCE DECKHOUSE: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
