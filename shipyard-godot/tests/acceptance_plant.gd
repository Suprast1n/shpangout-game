extends Node
var e
var y
var ok:=true
func _ready():
	call_deferred("exercise")

func check(value:bool,what:String):
	print("PLANT ",what," ",value)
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

func look(target:Vector3,yaw:float,pitch:float,extent:float):
	y.stage.yaw=yaw
	y.stage.pitch=pitch
	y.stage.target=target
	y.stage.extent=extent
	y.stage._camera()

func exercise():
	get_tree().root.size=Vector2i(1280,720)
	e=load("res://scenes/editor.tscn").instantiate()
	add_child(e)
	y=e.yard
	await settle()
	var path:=ProjectSettings.globalize_path("res://").path_join("../docs/examples/three-decks.json").simplify_path()
	if not e.load_from(path):
		print(e._status.text)
		get_tree().quit(1)
		return
	await settle()
	e._edit_plan({"kind":"shaft","deck":0,"through":2,"casing":true,"x_cm":-800,"y_cm":0,"length_cm":220,"breadth_cm":180,"width_cm":16,"height_cm":30,"gauge_mm":8,"lip_cm":0})
	await settle()
	check(e.hull.decks[2].shafts.size()==3,"Шахта над сплошным настилом")
	y.open_page(5)
	var before:String=e.canonical
	press("Котельная и фундаменты…")
	var p=y.plant_tool
	if p==null or p.apply.disabled:
		if p: print(p.info.text)
		get_tree().quit(1)
		return
	print(p.info.text)
	check(p.proposed.size()==10 and y.fields.X.value==-8. and p.deck.selected==1 and p.report.cg[1]==0.,"Автовыбор двух проёмов и нижней опоры")
	for i in [1,2,0]:
		p.mode.select(i)
		p.mode.item_selected.emit(i)
		if i==1: y.fields.height.value=2.3
		p.preview()
		check(not p.apply.disabled and p.proposed.size()==(6 if i>0 else 10) and before==e.canonical,"Примерка основания · "+p.mode.get_item_text(i))
	y.fields.X.value=-4.
	p.preview()
	print(p.info.text)
	check(p.apply.disabled and before==e.canonical,"Запрет прохода сквозь настил")
	y.fields.X.value=-8.
	y.fields.port.value=40.
	y.fields.starboard.value=90.
	p.preview()
	print(p.info.text)
	check(not p.apply.disabled and p.report.cg[1]>0. and before==e.canonical,"Уголь смещает ЦТ к правому борту")
	look(Vector3(-8.,3.35,0.),-1.10,0.53,9.3)
	await snap("plant")
	p.isolate.button_pressed=false
	y.show_layer(2)
	look(Vector3(-8.,7.,0.),-0.8,0.29,18.)
	await snap("plant-route")
	p.apply.pressed.emit()
	await settle()
	var after:String=e.canonical
	check(before!=after and e.undo() and e.canonical==before and e.redo() and e.canonical==after,"Монтаж, отмена и повтор всего комплекта")
	await settle()
	y.open_page(5)
	var coal=y.b.data.blocks.filter(func(b):return b.kind=="bunker")
	check(coal.size()==2,"Два отдельных бункера")
	if coal.size()!=2:
		get_tree().quit(1)
		return
	y._inspect(int(coal[0].id))
	y.fields.coal.value=90
	press("Применить")
	await settle()
	check(y.b._find(int(coal[0].id)).coal_pct==90 and e.undo() and e.canonical==after,"Редактирование и отмена загрузки одного бункера")
	await settle()
	check(e.save_to("user://boiler-room.json") and e.load_from("user://boiler-room.json") and e.canonical==after,"Сохранение и повторное открытие")
	await settle()
	y.open_page(5)
	y.refit.button_pressed=true
	y.refit.pressed.emit()
	check(y.stage.blocks.size()==10 and not y.stage.decks.visible,"Показ только котельной после открытия")
	y.show_layer(0)
	check(not y.refit.button_pressed and y.stage.decks.visible,"Возврат к полному корпусу")
	look(Vector3(-4.,8.,0.),-0.55,0.36,42.)
	await snap("plant-outside")
	var tree=get_tree()
	tree.current_scene=null
	e.queue_free()
	check(TrialSession.launch(after,true,0)==OK,"Спуск")
	await tree.scene_changed
	for i in 12: await tree.physics_frame
	var walker=tree.current_scene.onboard
	var probe:=func(a:Vector3,b:Vector3)->Dictionary:
		var ray:=PhysicsRayQueryParameters3D.create(walker.to_global(a),walker.to_global(b),walker.WALK_LAYER)
		return walker.get_world_3d().direct_space_state.intersect_ray(ray)
	check(not probe.call(Vector3(-11.,3.,0.),Vector3(-8.,3.,0.)).is_empty(),"Котёл в прогулке")
	check(not probe.call(Vector3(-8.,6.,0.78),Vector3(-8.,6.,0.)).is_empty(),"Дымоход в прогулке")
	check(probe.call(Vector3(-11.,3.,1.65),Vector3(-6.,3.,1.65)).is_empty(),"Боковой проход")
	print("ACCEPTANCE PLANT ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
