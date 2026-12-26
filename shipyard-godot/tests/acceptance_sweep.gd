extends Node
var e
var y
var ok:=true
func _ready():
	call_deferred("exercise")

func check(value:bool,what:String):
	print("SWEEP ",what," ",value)
	ok=ok and value

func settle():
	for i in 4: await get_tree().process_frame

func snap(name_: String):
	await settle()
	var path:=OS.get_environment("YARD_FRAMES")
	if path!="":
		await RenderingServer.frame_post_draw
		y.stage.viewport.get_texture().get_image().save_png(path.path_join(name_+".png"))
		get_viewport().get_texture().get_image().save_png(path.path_join(name_+"-ui.png"))

func press(title:String):
	var button=y.form.find_children("*","Button",true,false).filter(func(btn):return btn.text==title)
	check(button.size()==1 and not button[0].disabled,title)
	if not button.is_empty(): button[0].pressed.emit()

func along(kind:int,a:int,z:int):
	press("Продольный набор…")
	var tool=y.series_tool
	tool.mode.select(kind)
	tool._mode(kind)
	y.fields.first.value=a
	y.fields.last.value=z
	tool.preview()
	print(tool.info.text," ",tool.report.get("skipped",[]).slice(0,6))
	return tool

func exercise():
	get_tree().root.size=Vector2i(1280,720)
	e=load("res://scenes/editor.tscn").instantiate()
	add_child(e)
	y=e.yard
	await settle()
	e._edit_plan(y.Parts.deck(2,"Твиндек",4.,17.,3.4))
	await settle()
	y.open_page(1)
	var tool=along(3,44,64)
	if tool.apply.disabled:
		get_tree().quit(1)
		return
	check(tool.report.paths.size()==2,"Пара по обводам")
	var id:int=tool.report.placed[0].id
	var path:Dictionary=tool.report.paths[str(id)]
	check(path.horizontal and path.length>tool.report.placed[0].size[0]*0.01 and path.top[0][1]>path.top.back()[1]+0.5,"Длина и сужение к носу")
	y.stage.yaw=-0.52
	y.stage.pitch=0.56
	y.stage.target=Vector3(13.,2.2,0.)
	y.stage.extent=19.
	y.stage._camera()
	await snap("sweep-preview")
	tool.apply.pressed.emit()
	await settle()
	var model=y.stage.model
	var mesh=model.meshes["arch%d"%id].mesh
	var pt:Array=path.top[2]
	var hit:Dictionary=y.LongRun.Grid.DeckBeam.pick(mesh,Vector3(pt[0],4.,-pt[1]),Vector3.DOWN)
	check(not hit.is_empty() and mesh.get_aabb().size.z>0.6,"Выбор на изгибе по граням")
	y._inspect(id)
	check(y.fields.has("rail_z"),"Высота в инспекторе")
	y.fields.rail_z.value=204
	press("Применить")
	await settle()
	check(y.b._find(id).at[2]==204 and e.undo(),"Правка стрингера и отмена")
	await settle()
	y.open_page(1)
	y._show_beam_run(true)
	tool=y.series_tool
	tool.deck.select(tool.deck_ids.find(2))
	y.fields.first.value=44
	y.fields.last.value=57
	tool.preview()
	print(tool.info.text)
	check(tool.report.get("placed",[]).size()>8,"Бимсы твиндека")
	tool.apply.pressed.emit()
	await settle()
	var before:String=e.canonical
	y.stage.target=Vector3(10.,3.2,0.)
	y.stage.extent=10.
	y.stage.yaw=0.48
	y.stage.pitch=0.72
	y.stage._camera()
	await snap("sweep-before")
	press("Обрамить люк…")
	tool=y.series_tool
	y.fields.x_cm.value=1000
	y.fields.y_cm.value=20
	tool.preview()
	print(tool.info.text)
	if tool.apply.disabled:
		get_tree().quit(1)
		return
	var count:int=tool.hidden.size()
	check(count>=3 and e.canonical==before and tool.report.placed.size()==count*2+4,"Примерка полубимсов и обвязки")
	var initial:Vector3=y.stage.target
	tool.overhead.button_pressed=true
	check(not y.stage.frame_profiles.visible and e.canonical==before,"Вид сверху без верхнего набора")
	await snap("sweep-hatch")
	var node=tool.hidden[0]
	press("Назад")
	check(node.visible and e.canonical==before and y.stage.frame_profiles.visible and y.stage.target==initial,"Отказ от подрезки и возврат вида")
	press("Обрамить люк…")
	tool=y.series_tool
	y.fields.x_cm.value=1000
	y.fields.y_cm.value=20
	tool.preview()
	tool.apply.pressed.emit()
	await settle()
	print(e._status.text)
	var after:String=e.canonical
	check(before!=after and e.undo() and e.canonical==before and e.redo() and e.canonical==after,"Отмена и повтор за один шаг")
	await settle()
	var halves:=0
	var rims:=0
	for link in e.hull.bindings:
		if link.kind!="rail": continue
		if link.route.type=="rim": rims+=1
		if link.route.type!="half": continue
		halves+=1
		var b:Dictionary=y.b._find(int(link.id))
		var q:Dictionary=y.stage.model.beams[str(int(link.id))]
		check((b.at[1]>=136 if link.route.right else b.at[1]+b.size[1]<=-96) and not q.knees.is_empty(),"Свободный просвет и кница №%d"%link.id)
	check(halves==count*2 and rims==4,"Четыре стороны, нет целых бимсов в вырезе")
	await snap("sweep")
	y.stage.yaw=-0.61
	y.stage.pitch=0.25
	y.stage.target=Vector3(11.,2.65,0.)
	y.stage.extent=12.
	y.stage._camera()
	await snap("sweep-joint")
	var file:="user://ladoga-hatch.json"
	check(e.save_to(file) and e.load_from(file) and e.canonical==after,"Запись и чтение")
	await settle()
	check(e.run_probe(1.).ok,"Спуск")
	var tree=get_tree()
	tree.current_scene=null
	e.queue_free()
	check(TrialSession.launch(after,true,1)==OK,"Прогулка по сохранённому проекту")
	await tree.scene_changed
	for i in 12: await tree.physics_frame
	var trial=tree.current_scene
	var walker=trial.onboard
	if trial.ship.can_process(): trial._toggle_pause()
	var probe:=func(a:Vector3,b:Vector3)->Dictionary:
		var ray:=PhysicsRayQueryParameters3D.create(walker.to_global(a),walker.to_global(b),walker.WALK_LAYER)
		return walker.get_world_3d().direct_space_state.intersect_ray(ray)
	var on_curve:Dictionary=probe.call(Vector3(pt[0],2.8,-pt[1]),Vector3(pt[0],2.1,-pt[1]))
	check(not on_curve.is_empty() and absf(walker.to_local(on_curve.position).y-2.54)<0.005,"Коллизия на полке гнутого стрингера")
	var a:=Vector3(10.5,3.8,-0.2)
	var b:=Vector3(10.5,2.7,-0.2)
	check(not probe.call(a,b).is_empty(),"Закрытая крышка")
	var state:Dictionary=JSON.parse_string(trial.ship.flooding_report())
	var gates:Array=state.get("openings",[]).filter(func(o):return o.get("profile_hatch")==2)
	check(not gates.is_empty(),"Люк твиндека в расчёте затопления")
	if not gates.is_empty():
		trial._on_opening(int(gates[0].index),"hatch",false)
		trial.ship.advance_ticks(610)
		trial._update_hud()
	await tree.physics_frame
	await tree.physics_frame
	check(probe.call(a,b).is_empty(),"Открытый люк свободен и в прогулке")
	print("ACCEPTANCE SWEEP ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
