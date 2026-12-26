extends Node
var e
var y
var ok:=true
func _ready():
	call_deferred("exercise")

func check(value:bool,what:String):
	print("SHAFT ",what," ",value)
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

func frame(x:int,offset:int,cased:bool,first:int,last:int):
	press("Шахта…")
	var tool=y.series_tool
	tool.deck.select(first)
	tool.through.select(last)
	tool.choose(first)
	tool.casing.button_pressed=cased
	y.fields.x_cm.value=x
	y.fields.y_cm.value=offset
	y.fields.length_cm.value=420
	y.fields.breadth_cm.value=240
	tool.preview()
	print(tool.info.text)
	return tool

func exercise():
	get_tree().root.size=Vector2i(1280,720)
	e=load("res://scenes/editor.tscn").instantiate()
	add_child(e)
	y=e.yard
	await settle()
	e.load_preset("Пустой стапель")
	await settle()
	y.fields.l.value=64
	y.fields.w.value=12
	y.fields.h.value=10.5
	y.fields.n.value=21
	y._seed()
	await settle()
	e._edit_plan({"kind":"shell_plate"})
	e._edit_plan(y.Parts.deck(0,"Палуба А",-22.,22.,8.))
	e._edit_plan(y.Parts.deck(1,"Палуба C",-22.,22.,2.))
	e._edit_plan(y.Parts.deck(2,"Палуба B",-22.,22.,5.))
	e._edit_plan({"kind":"yard_layout","runs":[[-14.,14.,1.]]})
	await settle()
	y.open_page(1)
	for i in 3:
		y._show_beam_run(true)
		var series=y.series_tool
		series.deck.select(series.deck_ids.find(i))
		if i==1: y.fields.knee_cm.value=0
		series.preview()
		print(series.info.text," ",series.report.get("skipped",[]).slice(0,2))
		check(series.report.get("placed",[]).size()==29,"29 бимсов · "+e.hull.decks[i].name)
		series.apply.pressed.emit()
		await settle()
	var start:String=e.canonical
	y.stage.target=Vector3(0.,5.,0.)
	y.stage.yaw=-0.52
	y.stage.pitch=0.46
	y.stage.extent=21.
	y.stage._camera()
	var tool=frame(0,-205,true,0,1)
	if tool.apply.disabled:
		get_tree().quit(1)
		return
	check(tool.report.placed.size()==42 and tool.hidden.size()==15 and e.canonical==start,"Сразу три палубы, порядок по высоте")
	await snap("shaft-preview")
	tool.apply.pressed.emit()
	await settle()
	var once:String=e.canonical
	check(once!=start and e.hull.parts.size()==4 and e.hull.decks.all(func(d):return d.shafts.size()==1),"Стальная выгородка на всю высоту")
	check(e.undo() and e.canonical==start and e.redo() and e.canonical==once,"Отмена и повтор шахты за один шаг")
	await settle()
	y.open_page(1)
	tool=frame(0,-170,false,1,0)
	check(tool.apply.disabled and e.canonical==once,"Пересечение отклонено целиком")
	press("Назад")
	tool=frame(0,205,false,1,0)
	if tool.apply.disabled:
		get_tree().quit(1)
		return
	tool.overhead.button_pressed=true
	await snap("shaft-pair")
	tool.apply.pressed.emit()
	await settle()
	check(e.hull.decks.all(func(d):return d.shafts.size()==2) and e.hull.parts.size()==4,"Две шахты рядом, одна с выгородкой")
	var middle:Array=e.hull.bindings.filter(func(b):return b.kind=="rail" and b.route.has("outer"))
	check(middle.size()==15,"Пятнадцать бимсов между проёмами")
	y.open_page(1)
	tool=frame(730,0,false,0,0)
	tool.apply.pressed.emit()
	await settle()
	check(e.hull.decks[0].shafts.size()==3 and e.hull.decks[2].shafts.size()==2,"Проём на одной палубе")
	y.open_page(1)
	y.show_layer(2)
	y.stage.yaw=0.62
	y.stage.pitch=0.61
	y.stage.target=Vector3(0.,5.4,0.)
	y.stage.extent=19.
	y.stage._camera()
	await snap("shaft")
	y.stage.yaw=-0.17
	y.stage.pitch=1.27
	y.stage.target=Vector3(0.,7.1,0.)
	y.stage.extent=15.
	y.stage._camera()
	await snap("shaft-top")
	var file:="user://three-decks.json"
	var after:String=e.canonical
	check(e.save_to(file) and e.load_from(file) and e.canonical==after,"Переоткрытие проекта")
	await settle()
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
	for side in [2.05,-2.05]:
		check(probe.call(Vector3(0.,8.6,side),Vector3(0.,1.65,side)).is_empty(),"Сквозной проход через три палубы")
	check(not probe.call(Vector3(0.,8.6,0.),Vector3(0.,7.7,0.)).is_empty(),"Настил между шахтами сохранился")
	check(not probe.call(Vector3(0.,6.,2.05),Vector3(0.,6.,0.)).is_empty(),"Стенка выгородки")
	check(probe.call(Vector3(0.,6.,-2.05),Vector3(0.,6.,0.)).is_empty(),"Свободный боковой проход")
	check(probe.call(Vector3(7.3,8.6,0.),Vector3(7.3,7.7,0.)).is_empty() and not probe.call(Vector3(7.3,5.6,0.),Vector3(7.3,4.7,0.)).is_empty(),"Под одиночным вырезом сохранилась палуба B")
	print("ACCEPTANCE SHAFT ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
