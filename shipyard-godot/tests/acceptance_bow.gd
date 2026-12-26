extends Node
var e
var y
var ok:=true
func _ready():
	call_deferred("exercise")

func check(value:bool,what:String):
	print("BOW ",what," ",value)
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

func exercise():
	e=load("res://scenes/editor.tscn").instantiate()
	add_child(e)
	y=e.yard
	await settle()
	await close_up("before")
	await plan("old-plan")
	var before: String=e.canonical
	var hull: Dictionary=e.hull.duplicate(true)
	var section: Array=e.hull.frames[-1].section
	print("Deck ",section[5].x-section[6].x)
	y._show_bow(true)
	await settle()
	check(hull==e.hull and before==e.canonical,"Предпросмотр")
	y.bow_tool.apply_button.pressed.emit()
	print(e._status.text)
	var upright: String=e.canonical
	check(before!=upright and e.hull.frames[-1].section.all(func(p):return p.x==0.),"Стык бортов на ДП")
	check(hull.frames.slice(0,16)==e.hull.frames.slice(0,16),"Сохранены остальные 16 сечений")
	check(ends_meet(),"Кромки палубы")
	check(e.run_probe(1.).ok,"Спуск с прямым форштевнем")
	await close_up("after")
	await plan("new-plan")
	check(e.undo() and e.canonical==before and e.redo() and e.canonical==upright,"Отмена и повтор")
	await settle()
	var tool=y.bow_tool
	tool.style.select(1)
	tool.style.item_selected.emit(1)
	var down:=InputEventMouseButton.new()
	down.button_index=MOUSE_BUTTON_LEFT
	down.position=tool.grip
	down.pressed=true
	tool._gui_input(down)
	var motion:=InputEventMouseMotion.new()
	motion.position=tool.grip+Vector2(45.,0.)
	motion.button_mask=MOUSE_BUTTON_MASK_LEFT
	tool._gui_input(motion)
	check(y.fields.run.value<3. and e.canonical==upright,"Перетаскивание в профиле")
	y.fields.run.value=1.6
	y.fields.sheer.value=0.45
	y.fields.entry.value=82.
	y._show_bow(false)
	check(e.canonical==upright,"Выход без применения")
	y._show_bow(true)
	tool=y.bow_tool
	tool.style.select(1)
	tool.style.item_selected.emit(1)
	y.fields.run.value=1.6
	y.fields.sheer.value=0.45
	y.fields.entry.value=82.
	await snap("controls")
	tool.apply_button.pressed.emit()
	print(e._status.text)
	var sloped: String=e.canonical
	check(sloped!=upright and is_equal_approx(e.hull.frames[-2].station,22.4),"Вынос")
	check(ends_meet() and is_equal_approx(e.hull.decks[1].edge_z[2],5.05) and e.hull.decks[0]==hull.decks[0],"Подъём палубы")
	check(e.hull.frames[-1].section.all(func(p):return p.x==0. and is_equal_approx(p.y,5.05)),"Сход в вершину")
	y.stage.yaw=0.24
	y.stage.pitch=0.14
	y.stage.target=Vector3(20.8,2.7,0)
	y.stage.extent=12.4
	y.stage._camera()
	await snap("sloped")
	check(e.undo() and e.canonical==upright and e.redo() and e.canonical==sloped,"Откат станций и палубы")
	await settle()
	check(y.fields.entry.value==82.,"Полнота после повторного открытия панели")
	check(e.save_to("user://bow-test.json"),"Сохранение")
	check(e.run_probe(1.).ok,"Спуск")
	y._show_bow(false)
	y._show_stern(true)
	await settle()
	var aft=y.stern_tool
	var old_shape: Array=aft.after.duplicate(true)
	down.position=aft.overhang
	aft._gui_input(down)
	motion.position=down.position+Vector2(-7,0)
	aft._gui_input(motion)
	check(aft.after[1].section[0].y<old_shape[1].section[0].y,"Свес мышью")
	down.position=aft.shoulder
	aft._gui_input(down)
	motion.position=down.position-Vector2(0,7)
	aft._gui_input(motion)
	check(aft.after[1].section[5].x>old_shape[1].section[5].x and e.canonical==sloped,"Скругление мышью")
	await snap("stern-controls")
	aft.apply_button.pressed.emit()
	check(e.canonical!=sloped and e.hull.frames[-1].section[0].y>5.,"Корма с наклонным форштевнем")
	check(e.undo() and e.canonical==sloped,"Отмена правки кормы")
	e.load_preset("Пустой стапель")
	await settle()
	y._seed()
	check(e.hull.frames[-1].section.all(func(p):return p.x==0.),"Острый по умолчанию")
	check(e.load_from("user://bow-test.json") and e.canonical==sloped,"Загрузка")
	await settle()
	y.open_page(0)
	y._show_bow(true)
	tool=y.bow_tool
	tool.style.select(2)
	tool.style.item_selected.emit(2)
	y.fields.entry.value=100.
	y.fields.cut.value=0.36
	tool.apply_button.pressed.emit()
	check(is_equal_approx(e.hull.frames[-1].section[5].x,0.18),"Возврат к плоскому срезу")
	check(e.undo() and e.canonical==sloped,"Отмена среза")
	e._edit_plan({"kind":"shell_refine"})
	e._edit_plan({"kind":"shell_refine"})
	check(e.hull.frames[-1].section.size()==44 and ends_meet(),"Стык после двойного деления")
	print("ACCEPTANCE BOW ","PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)

func ends_meet() -> bool:
	var edge: PackedVector3Array=e.ship.deck_outline(e.canonical,1)
	return edge.size()>=2 and edge[-1].is_equal_approx(edge[-2])

func close_up(title: String):
	y.stage.yaw=0.77
	y.stage.pitch=0.91
	y.stage.target=Vector3(22.8,3.8,0.)
	y.stage.extent=7.8
	y.stage._camera()
	await snap(title)

func plan(title: String):
	y.stage.yaw=0.
	y.stage.pitch=1.48
	y.stage.target=Vector3(23.3,4.6,0.)
	y.stage.extent=4.2
	y.stage._camera()
	await snap(title)
