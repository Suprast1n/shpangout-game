extends Node
var e
var y
var ok:=true
func _ready():
	call_deferred("exercise")

func check(value:bool,what:String):
	print("CAMBER ",what," ",value)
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

func focus():
	var tool=y.binding_tool
	tool.look_at_beam(y.b._find(17))
	await settle()

func path() -> Dictionary:
	return y.stage.model.beams.get("17",{})

func exercise():
	get_tree().root.size=Vector2i(1280,720)
	e=load("res://scenes/editor.tscn").instantiate()
	add_child(e)
	y=e.yard
	await settle()
	y.open_page(1)
	y._show_bindings(true)
	await settle()
	var tool=y.binding_tool
	tool.suggest()
	tool.apply.pressed.emit()
	await settle()
	await focus()
	await snap("straight")
	var straight:String=e.canonical
	tool=y.binding_tool
	var menu:OptionButton=tool.controls[17]
	var option:=menu.item_count-1
	menu.select(option)
	menu.item_selected.emit(option)
	tool.knees[17].value=60
	print(tool.message.text)
	check(not tool.apply.disabled and menu.get_item_text(option).begins_with("По погиби"),"По погиби и две кницы")
	tool.apply.pressed.emit()
	await settle()
	check(not path().is_empty() and not path().knees.is_empty(),"Геометрия из Rust")
	if not ok:
		get_tree().quit(1)
		return
	var flat:String=e.canonical
	check(e.undo() and e.canonical==straight and e.redo() and e.canonical==flat,"Один шаг истории")
	await settle()
	var panel=y.binding_tool
	check(panel.knees[17].value==60 and not panel.rows[0].deck_button.disabled,"Повторное открытие опор")
	panel.rows[0].deck_button.pressed.emit()
	await settle()
	e.deck_panel.fields.camber.value=0.16
	e.deck_panel._apply()
	await settle()
	print(e._status.text)
	check(is_equal_approx(e.hull.decks[1].camber,0.16),"Задана погибь 16 см")
	e._set_mode(4)
	y.open_page(1)
	y._show_bindings(true)
	await settle()
	await focus()
	await snap("arch")
	var q:=path()
	var mid:Array=q.top[q.top.size()/2]
	print("TOP ",mid," LENGTH ",q.length," MASS ",q.mass," ELEVATION ",mid[1]-q.top[0][1])
	check(absf(mid[1]-4.751)<0.0001 and q.length>7.08,"Центр под настилом с учётом толщины")
	var model=y.stage.model
	check(model.meshes.has("arch17") and not model.meshes.has("profile17"),"Одна модель бимса")
	var mesh:Mesh=model.meshes["arch17"].mesh
	check(mesh.get_aabb().size.y>0.95,"Кницы и дуга в меше")
	for face in [Vector3(q.center[0],mid[1]-0.05,0.),Vector3(q.center[0],4.12,3.39)]:
		var hit:Dictionary=y.stage.pick(y.stage.camera.unproject_position(face),true)
		print(hit)
		check(hit.get("id",-1)==17,"Выбор на реальной поверхности")
	if OS.get_environment("YARD_FRAMES")!="":
		y.stage.target=Vector3(9.005,4.27,3.04)
		y.stage.yaw=-1.24
		y.stage.pitch=-0.26
		y.stage.extent=2.2
		y.stage._camera()
		await snap("knee")
		y.show_layer(0)
		y.stage.yaw=-1.98
		y.stage._camera()
		await snap("underdeck")
	check(not y.stage.frame_profiles.lines.any(func(seg): return absf(seg[0][0]-9.)<0.0001 and seg[0][2]>=4.6 and seg[1][2]>=4.6),"Нет второй перемычки поверх бимса")
	y.binding_tool.focus_member(17)
	check(y.highlight.mesh.get_aabb().size.y>0.95,"Подсветка включает кницы")
	var saved:String=e.canonical
	var file:="user://camber-ladoga.json"
	check(e.save_to(file) and e.run_probe(1.).ok,"Сохранение и спуск")
	y.binding_tool.knees[17].value=0
	y.binding_tool.apply.pressed.emit()
	await settle()
	check(path().knees.is_empty() and path().mass<q.mass,"Снятие книц")
	print("KNEE MASS ",q.mass-path().mass)
	check(e.load_from(file) and path()==q,"Восстановление формы из проекта")
	await settle()
	var width:Dictionary={"kind":"lines","range":[0,16],"line":"breadth","handles":[[0.,12.],[0.33,12.],[0.66,12.],[1.,12.]]}
	e._edit_plan(width)
	await settle()
	check(path().length>q.length and path().knees[0][0][0]<q.knees[0][0][0],"Кницы перемещаются с бортом")
	check(e.undo() and path()==q,"Отмена растяжения")
	var tree=get_tree()
	tree.current_scene=null
	e.queue_free()
	check(TrialSession.launch(saved,true,1)==OK,"Запуск прогулки")
	await tree.scene_changed
	for i in 12: await tree.physics_frame
	var walker=tree.current_scene.onboard
	check(walker.active and walker.drawing.beams.get("17",{})==q,"Профиль на спущенном судне")
	var from:Vector3=walker.to_global(Vector3(8.7,4.12,3.39))
	var to:Vector3=walker.to_global(Vector3(9.3,4.12,3.39))
	var ray:=PhysicsRayQueryParameters3D.create(from,to,walker.WALK_LAYER)
	var contact:Dictionary=walker.get_world_3d().direct_space_state.intersect_ray(ray)
	check(not contact.is_empty() and absf(walker.to_local(contact.position).x-q.center[0])<0.005,"Коллизия по поверхности кницы")
	print("ACCEPTANCE CAMBER ","PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)
