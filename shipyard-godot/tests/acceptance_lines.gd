extends Node
var e
var y
var ok:=true
func _ready():
	call_deferred("exercise")

func check(value:bool,what:String):
	print("LINES ",what," ",value)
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

func drag_handle(tool, i: int, shift:Vector2):
	var down:=InputEventMouseButton.new()
	down.button_index=MOUSE_BUTTON_LEFT
	down.position=tool.handle_at(i)
	down.pressed=true
	tool._gui_input(down)
	var motion:=InputEventMouseMotion.new()
	motion.position=down.position+shift
	motion.button_mask=MOUSE_BUTTON_MASK_LEFT
	tool._gui_input(motion)
	down.pressed=false
	tool._gui_input(down)

func exercise():
	get_tree().root.size=Vector2i(1280,720)
	e=load("res://scenes/editor.tscn").instantiate()
	add_child(e)
	y=e.yard
	await settle()
	var start: String=e.canonical
	var h: Dictionary=e.hull.duplicate(true)
	var old_mesh: AABB=y.stage.shell.mesh.get_aabb()
	y._show_lines(true)
	await settle()
	var tool=y.curve_tool
	tool._example()
	tool.preview()
	check(e.canonical==start and e.hull==h and tool.showing,"Предпросмотр")
	tool.compare.button_down.emit()
	check(not tool.showing and y.stage.shell.mesh.get_aabb()==old_mesh,"До")
	await snap("before")
	tool.compare.button_up.emit()
	check(tool.showing and y.stage.shell.mesh.get_aabb()!=old_mesh,"После")
	tool._metrics()
	print(y.b.status.text)
	await snap("sheer")
	var intended: String=tool.draft
	tool.apply_button.pressed.emit()
	await settle()
	check(e.canonical!=start and e.canonical==intended,"Правка совпала с примеркой")
	check(e.hull.decks[0]==h.decks[0] and e.hull.decks[1].profile.size()==17,"Второе дно и верхний настил")
	check(e.hull.workbench==h.workbench and e.hull.rib_runs==h.rib_runs,"Механизмы и набор")
	check(e.undo() and e.canonical==start and e.redo() and e.canonical==intended,"Отмена и повтор")
	await settle()
	y._show_lines(true)
	await settle()
	tool=y.curve_tool
	tool.mode.select(1)
	tool.mode.item_selected.emit(1)
	y.fields.from.value=5
	y.fields.to.value=13
	drag_handle(tool,0,Vector2(0,-16))
	check(tool.handles[0][1]==0.,"Граница закреплена")
	drag_handle(tool,1,Vector2(-45,-28))
	check(tool.handles[1][0]<0.33 and tool.handles[1][1]>0. and tool.showing,"Перетаскивание по X и Y")
	await snap("width")
	var old: Dictionary=e.hull.duplicate(true)
	tool.apply_button.pressed.emit()
	await settle()
	check(old.frames.slice(0,5)==e.hull.frames.slice(0,5) and old.frames.slice(12)==e.hull.frames.slice(12),"Вне участка без изменений")
	check(e.hull.frames[8].section[5].x>old.frames[8].section[5].x,"Мидель шире")
	for k in [2,3]:
		y._show_lines(true)
		await settle()
		tool=y.curve_tool
		tool.mode.select(k)
		tool.mode.item_selected.emit(k)
		tool._example()
		tool.preview()
		var base: String=e.canonical
		check(tool.showing and not tool.apply_button.disabled,"Проверка "+tool.TITLES[k])
		if k==2:
			y._show_lines(false)
			check(e.canonical==base and not y.curve_edit,"Выход без применения")
			y._show_lines(true)
			await settle()
			tool=y.curve_tool
			tool.mode.select(k)
			tool.mode.item_selected.emit(k)
			tool._example()
			tool.preview()
		old=e.hull.duplicate(true)
		tool.apply_button.pressed.emit()
		await settle()
		check((old.frames[8].section[5]==e.hull.frames[8].section[5])==(k==3),"Влияние на кромку")
		check((old.frames[8].section[2]==e.hull.frames[8].section[2])==(k==2),"Влияние на скулу")
	var end: String=e.canonical
	check(e.save_to("user://lines-test.json") and e.run_probe(1.).ok,"Сохранение и спуск")
	e.load_preset("Пустой стапель")
	await settle()
	y._seed()
	await settle()
	y.open_page(0)
	y._show_lines(true)
	await settle()
	tool=y.curve_tool
	tool._example()
	tool.preview()
	tool.apply_button.pressed.emit()
	await settle()
	check(e.hull.frames[-1].section.all(func(p):return p.x==0.) and e.hull.frames[-1].section[5].y>5.,"Острый нос на каркасе")
	check(e.load_from("user://lines-test.json") and end==e.canonical,"Загрузка")
	await settle()
	y._show_lines(true)
	await settle()
	tool=y.curve_tool
	tool._example()
	tool.preview()
	e._set_mode(0)
	check(not y.curve_edit and e.canonical==end,"Переход к сечению закрывает примерку")
	e._set_mode(4)
	e.load_preset("Пустой стапель")
	await settle()
	y.fields.l.value=270.
	y.fields.w.value=28.
	y.fields.h.value=18.
	y.fields.n.value=128.
	y._seed()
	await settle()
	e._edit_plan(y.Parts.deck(0,"Верхняя палуба",-135.,135.,18.,true))
	check(e.hull.frames.size()==128 and e.hull.get("decks",[]).size()==1,"Стапель на 270 м")
	await settle()
	y.open_page(0)
	y._show_lines(true)
	await settle()
	tool=y.curve_tool
	tool._example()
	tool.preview()
	print(tool.message.text)
	tool.apply_button.pressed.emit()
	await settle()
	check(e.hull.get("decks",[{}])[0].get("profile",[]).size()==129,"128 станций и опора на миделе")
	check(e.save_to("user://lines-long-test.json") and e.load_from("user://lines-long-test.json"),"Чтение длинного профиля")
	print("ACCEPTANCE LINES ","PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)
