extends Node
var e
var y
var ok:=true
func _ready():
	call_deferred("exercise")

func check(value:bool,what:String):
	print("LONG RUN ",what," ",value)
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
	var deck:Dictionary=e.hull.decks[1].duplicate(true)
	deck.camber=0.16
	e._edit_plan({"kind":"deck_set","index":1,"deck":deck})
	await settle()
	y.open_page(1)
	y._show_beam_run(true)
	y.fields.first.value=20
	y.fields.last.value=55
	y.fields.strong_every.value=3
	y.series_tool.preview()
	y.series_tool.apply.pressed.emit()
	await settle()
	var base:String=e.canonical
	var tool=along(0,20,55)
	check(not tool.apply.disabled and e.canonical==base,"Примерка пары рядов")
	if tool.apply.disabled:
		get_tree().quit(1)
		return
	var placed:Array=tool.report.placed
	var count:int=placed.size()
	var id:int=placed[0].id
	var post:int=placed[1].id
	check(tool.report.posts>0 and placed[1].kind=="pillar" and not tool.report.skipped.is_empty(),"Опоры и пропуски у механизмов")
	y.stage.yaw=-0.72
	y.stage.pitch=0.47
	y.stage.target=Vector3(-6,2.4,0)
	y.stage.extent=22.
	y.stage._camera()
	await snap("preview")
	tool.apply.pressed.emit()
	await settle()
	var built:String=e.canonical
	print(e._status.text)
	check(built!=base and e.undo() and e.canonical==base and e.redo() and e.canonical==built,"Установка, отмена и повтор")
	await settle()
	tool=along(0,20,55)
	check(tool.apply.disabled and e.canonical==built,"Без повторного наложения")
	y._show_beam_run(false)
	y._inspect(post)
	await settle()
	press("К карлингсу №%d"%id)
	check(y.active_id==id and y.fields.has("rail_height"),"Переход от стойки к пролёту")
	var old:Dictionary=y.b._find(post).duplicate(true)
	y.fields.rail_height.value=29
	press("Применить")
	await settle()
	var p:Dictionary=y.b._find(post)
	check(p.size[2]==old.size[2]-5 and p.at[2]+p.size[2]==y.b._find(id).at[2],"Верх стойки следует за карлингсом")
	y.stage.target=Vector3(-11.4,4.,-1.42)
	y.stage.extent=3.0
	y.stage.pitch=-0.42
	y.stage.yaw=0.55
	y.stage._camera()
	await snap("joint")
	press("К набору")
	y._show_bindings(true)
	await settle()
	check(y.binding_tool.rails.size()==count and y.binding_tool.apply.disabled and y.binding_tool.rows[0].deck_button.disabled==false,"Сохранение связей в старой панели")
	y.binding_tool.knees[34].value=42
	check(not y.binding_tool.apply.disabled,"Можно изменить кницы после добавления карлингсов")
	y.binding_tool.apply.pressed.emit()
	await settle()
	check(e.hull.bindings.size()==35+count and e.undo(),"Правка книц сохранила продольный набор")
	await settle()
	y._show_bindings(false)
	tool=along(1,25,47)
	check(tool.report.placed.size()==2,"Два бортовых стрингера")
	tool.apply.pressed.emit()
	await settle()
	tool=along(2,25,47)
	check(tool.apply.disabled and "№18" in tool.info.text,"Показан конфликт с гребным валом")
	y.fields.first.value=30
	tool.preview()
	check(tool.report.placed.size()==1 and tool.report.placed[0].at[2]==32,"Центральный кильсон лежит на киле")
	tool.apply.pressed.emit()
	await settle()
	y._run_select(0)
	y.stage.yaw=0.39
	y.stage.pitch=0.34
	y.stage.target=Vector3(5.,2.,0)
	y.stage.extent=40.
	y.stage._camera()
	await snap("assembly")
	var result:String=e.canonical
	var file:="user://ladoga-longitudinal.json"
	check(e.hull.bindings.size()==35+count+3,"Связи всех четырёх видов")
	check(e.save_to(file) and e.run_probe(1.).ok,"Спуск и запись")
	check(e.load_from(file) and e.canonical==result,"Загрузка всего набора")
	await settle()
	y.open_page(1)
	y._inspect(id)
	press("Снять привязку")
	await settle()
	check(e.hull.bindings.size()==35+count+1 and not y.b._find(post).is_empty(),"Снятие связи сохраняет детали")
	check(e.undo() and e.canonical==result,"Возврат опор")
	await settle()
	e.load_preset("Пустой стапель")
	await settle()
	y.fields.l.value=270.
	y.fields.w.value=28.
	y.fields.h.value=18.
	y.fields.n.value=128.
	y._seed()
	await settle()
	e._edit_plan(y.Parts.deck(0,"Нижняя палуба",-120.,120.,13.,false))
	e._edit_plan(y.Parts.deck(1,"Верхняя палуба",-135.,135.,18.,true))
	e._edit_plan({"kind":"yard_layout","runs":[[-120.,120.,0.75]]})
	await settle()
	y.open_page(1)
	y._show_beam_run(true)
	y.series_tool.apply.pressed.emit()
	await settle()
	var start:=Time.get_ticks_msec()
	tool=along(0,41,281)
	print("270 м, открытие панели и две примерки ",Time.get_ticks_msec()-start," мс")
	check(tool.report.placed.size()==600 and tool.report.posts==120,"240 пролётов на каждом борту и 120 опор")
	tool.apply.pressed.emit()
	await settle()
	check(e.hull.bindings.size()==921,"Большой набор со связями")
	var large:String=e.canonical
	file="user://liner-long-test.json"
	check(e.save_to(file) and e.load_from(file) and e.canonical==large,"Повторное открытие корпуса 270 м")
	await settle()
	print("ACCEPTANCE LONG RUN ","PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)
