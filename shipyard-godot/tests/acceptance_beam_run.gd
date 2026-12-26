extends Node
var e
var y
var ok:=true
func _ready():
	call_deferred("exercise")

func check(value:bool,what:String):
	print("BEAM RUN ",what," ",value)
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

func preview():
	y._show_beam_run(true)
	y.fields.first.value=20
	y.fields.last.value=55
	y.fields.strong_every.value=3
	y.series_tool.preview()
	return y.series_tool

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
	var base:String=e.canonical
	var before:int=y.b.data.blocks.size()
	var links:Array=y.b.data.links.duplicate(true)
	var old:Dictionary=y.b._find(17).duplicate(true)
	var tool=preview()
	await settle()
	print(tool.info.text," ",tool.report.get("skipped",[]))
	check(e.canonical==base and not tool.apply.disabled,"Примерка не меняет проект")
	if tool.apply.disabled:
		get_tree().quit(1)
		return
	check(tool.report.placed.size()==35 and tool.report.skipped[0][0]==48 and tool.report.strong==12,"Бимс №17 остаётся на раме №48")
	tool.issues.select(1)
	tool.inspect_skip(1)
	check("48" in tool.info.text,"Причина пропуска")
	tool.inspect_skip(0)
	y.stage.yaw=0.50
	y.stage.pitch=0.72
	y.stage.target=Vector3(6.,1.,0)
	y.stage.extent=39.
	y.stage._camera()
	await snap("preview")
	y.fields.first.value=56
	tool.preview()
	check(tool.apply.disabled and y.highlight.mesh==null,"Ошибочный диапазон сбрасывает примерку")
	tool.all_frames()
	y.fields.stride.value=2
	y.fields.strong_every.value=0
	tool.stock.select(1)
	tool.preview()
	check(not tool.apply.disabled and tool.command.knee_cm==0 and tool.report.strong==0 and tool.report.placed.size()+tool.report.skipped.size()==36,"Дерево через одну раму без усилений")
	var escape:=InputEventKey.new()
	escape.pressed=true
	escape.keycode=KEY_ESCAPE
	y._input(escape)
	check(not y.series_edit and e.canonical==base,"Отмена примерки")
	tool=preview()
	tool.apply.pressed.emit()
	await settle()
	print(e._status.text)
	check(not y.series_edit and y.b.data.blocks.size()==before+35 and y.b.data.links==links,"Установка за один шаг без потери связей")
	var built:String=e.canonical
	check(e.undo() and e.canonical==base and e.redo() and e.canonical==built,"Отмена и возврат всей серии")
	await settle()
	y._run_select(0)
	await snap("built")
	tool=preview()
	check(tool.apply.disabled and tool.report.placed.is_empty(),"Повтор без дубликатов")
	y._show_beam_run(false)
	var id:int=y.b.data.blocks[before].id
	var neighbor:Dictionary=y.b._find(id+1).duplicate(true)
	var path:Dictionary=y.stage.model.beams[str(id)]
	var v:Array=path.top[path.top.size()/2]
	var target:=Vector3(path.center[0],v[1],-v[0])
	var pixel:Vector2=y.stage.camera.unproject_position(target)
	var hit:Dictionary=y.stage.pick(pixel,true)
	check(hit.get("id",-1)==id,"Выбор мышью на верхней полке")
	y._pick(pixel,hit,false)
	press("К носу →")
	check(y.active_id==id+1,"Следующий бимс на той же палубе")
	press("← К корме")
	check(y.active_id==id,"Возврат к выбранной балке")
	y.fields.height_cm.value=29
	y.fields.gauge_mm.value=8
	press("Применить")
	await settle()
	print(e._status.text)
	check(y.b._find(id).size[2]==29 and y.b._find(id).gauge_mm==8 and y.b._find(id+1)==neighbor and y.b._find(17)==old,"Индивидуальная правка профиля")
	y.stage.target=Vector3(-11.,4.,0.)
	y.stage.yaw=-0.94
	y.stage.pitch=0.30
	y.stage.extent=12.
	y.stage._camera()
	await snap("selected")
	press("Привязка и кницы   ·   45 см")
	await settle()
	check(y.binding_tool.knees[id].value==45 and y.binding_tool.controls.size()>=35,"Доступ к кницам на выбранной раме")
	y._show_bindings(false)
	check(y.stage.model.beams.size()==35,"Геометрия из Rust")
	var file:="user://ladoga-beam-run.json"
	var final:String=e.canonical
	check(e.save_to(file) and e.run_probe(1.).ok,"Спуск Ладоги")
	check(e.load_from(file) and e.canonical==final,"Чтение проекта с правкой")
	await settle()
	e.load_preset("Пустой стапель")
	await settle()
	y.fields.l.value=270.
	y.fields.w.value=28.
	y.fields.h.value=18.
	y.fields.n.value=128.
	y._seed()
	await settle()
	var d:Dictionary=y.Parts.deck(0,"Верхняя палуба",-135.,135.,18.,true)
	d.deck.camber=0.18
	e._edit_plan(d)
	await settle()
	e._edit_plan({"kind":"yard_layout","runs":[[-120.,120.,0.75]]})
	await settle()
	y.open_page(1)
	var start:=Time.get_ticks_msec()
	y._show_beam_run(true)
	tool=y.series_tool
	print("270 м ",tool.info.text,"  ",Time.get_ticks_msec()-start," мс")
	check(tool.report.get("placed",[]).size()==321 and tool.report.strong==80,"321 бимс на 270 м")
	if tool.apply.disabled:
		get_tree().quit(1)
		return
	base=e.canonical
	tool.apply.pressed.emit()
	await settle()
	check(y.stage.model.beams.size()==321 and e.hull.get("bindings",[]).size()==321,"Кницы и бимсы большого корпуса")
	y._run_select(0)
	y.stage.target=Vector3(37.,9.,0)
	y.stage.pitch=0.42
	y.stage.yaw=0.65
	y.stage.extent=198.
	y.stage._camera()
	await snap("liner")
	built=e.canonical
	check(e.undo() and e.canonical==base and e.redo() and e.canonical==built,"История большого корпуса")
	await settle()
	file="user://liner-beam-run.json"
	check(e.save_to(file) and e.load_from(file) and e.canonical==built,"Чтение большого корпуса")
	await settle()
	print("ACCEPTANCE BEAM RUN ","PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)
