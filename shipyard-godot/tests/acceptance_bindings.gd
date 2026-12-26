extends Node
var e
var y
var ok:=true
func _ready():
	call_deferred("exercise")

func check(value:bool,what:String):
	print("BINDINGS ",what," ",value)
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
	y.show_layer(2)
	y.stage.yaw=1.09
	y.stage.pitch=0.25
	y.stage.target=Vector3(7.,4.55,0.)
	y.stage.extent=14.
	y.stage._camera()

func member(id:int) -> Dictionary:
	for p in y.stage.blocks:
		if p.id==id: return p
	return {}

func curve(mode:int,values:Array):
	y.open_page(0)
	y._show_lines(true)
	await settle()
	var tool=y.curve_tool
	tool.mode.select(mode)
	tool.mode.item_selected.emit(mode)
	for i in 4: tool.handles[i][1]=values[i]
	tool.preview()
	print(tool.message.text)
	check(tool.showing and not tool.apply_button.disabled,"Примерка")
	return tool

func exercise():
	get_tree().root.size=Vector2i(1280,720)
	e=load("res://scenes/editor.tscn").instantiate()
	add_child(e)
	y=e.yard
	await settle()
	var start:String=e.canonical
	y.open_page(1)
	y._show_bindings(true)
	await settle()
	var menu=y.binding_tool
	menu.suggest()
	print(menu.message.text)
	check(menu.links.size()==13 and not menu.apply.disabled,"Подобраны бимс, восемь стоек и четыре переборки")
	focus()
	await snap("before")
	y._pick(1,{"id":22},false)
	check(menu.controls[22].has_focus() and menu.links.size()==13 and y.highlight.mesh!=null,"Выбор опоры в 3D сохранил черновик")
	menu._unmark()
	y.scroller.scroll_vertical=0
	menu.apply.pressed.emit()
	await settle()
	var bound:String=e.canonical
	check(bound!=start and e.hull.get("bindings",[]).size()==13,"Привязки установлены")
	if not ok:
		get_tree().quit(1)
		return
	check(e.undo() and e.canonical==start and e.redo() and e.canonical==bound,"Отмена и повтор группы")
	await settle()
	var initial:int=y.b._find(17).size[1]
	var tool=await curve(1,[12.,12.,12.,12.])
	focus()
	var beam:int=member(17).size[1]
	print("BEAM cm 690 → ",initial," → ",beam)
	check(beam>initial and y.b._find(17).size[1]==initial and e.canonical==bound,"Ширина только в примерке")
	tool.compare.button_down.emit()
	check(member(17).size[1]==initial,"Сравнение с оригиналом")
	tool.compare.button_up.emit()
	tool.apply_button.pressed.emit()
	await settle()
	check(y.b._find(17).size[1]==beam and e.hull.parts[1].b[1]>4.2,"Бимс и переборка следуют за бортом")
	var wide:String=e.canonical
	var spans:Array=y.stage.spans.layout.duplicate(true)
	tool=await curve(0,[0.,0.12,0.24,0.36])
	check(y.stage.spans.layout!=spans,"Панели в примерке")
	y._show_lines(false)
	await settle()
	check(y.stage.spans.layout==spans and e.canonical==wide,"Закрытие без правки")
	tool=await curve(0,[0.,0.12,0.24,0.36])
	var expected:String=tool.draft
	tool.apply_button.pressed.emit()
	await settle()
	check(e.canonical==expected and y.stage.spans.layout!=spans,"Обновились пролёты рубки")
	y.open_page(1)
	y._show_bindings(true)
	await settle()
	focus()
	await snap("after")
	var a:Dictionary=member(20)
	var b:Dictionary=member(22)
	print("FEET cm ",a.at[2]," ",b.at[2]," BEAM ",member(17).at)
	check(a.at[2]>460 and b.at[2]>a.at[2] and b.at[2]+b.size[2]==700 and a.at[2]+a.size[2]==700,"Наклон палубы и горизонтальная крыша")
	check(e.undo() and e.canonical==wide and e.redo() and e.canonical==expected,"Форма и опоры отменяются вместе")
	await settle()
	var path:="user://bindings-test.json"
	check(e.save_to(path) and e.run_probe(1.).ok,"Сохранение и спуск")
	y.open_page(1)
	y._show_bindings(true)
	await settle()
	y.binding_tool.clear()
	y.binding_tool.apply.pressed.emit()
	await settle()
	check(not e.hull.has("bindings") and y.b._find(17).size[1]==beam,"Отвязка сохраняет размеры")
	check(e.load_from(path) and e.hull.get("bindings",[]).size()==13 and y.b._find(22).at[2]==b.at[2],"Повторная загрузка")
	await settle()
	# Меняем только правую половину сечения после загрузки.
	var point:Dictionary=e.hull.frames[11].section[5]
	var left:int=y.b._find(17).at[1]
	e._edit_plan({"kind":"section_drag","frame":11,"points":[[11,5,point.x-0.18,point.y]]})
	await settle()
	var edited:Dictionary=y.b._find(17)
	print("ASYMMETRY cm ",left," ",edited.at[1]," width ",edited.size[1])
	check(edited.size[1]<beam and edited.at[1]==left,"После загрузки движется только правый конец бимса")
	check(e.undo() and y.b._find(17).size[1]==beam,"Отмена правки сечения")
	var failed:String=e.ship.edit_blueprint(e.canonical,JSON.stringify({"kind":"bindings","bindings":[{"kind":"foot","id":20,"deck":999}]}))
	check(failed=="" and e.hull.bindings.size()==13,"Некорректная опора отклонена")
	print("ACCEPTANCE BINDINGS ","PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)
