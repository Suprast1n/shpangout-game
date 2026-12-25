extends Node
var e
var y
var ok:=true
func _ready():
	call_deferred("exercise")

func check(value:bool,what:String):
	print("YARD ",what," ",value)
	ok=ok and value

func settle():
	for i in 4: await get_tree().process_frame

func snap(name_: String):
	await settle()
	var path:=OS.get_environment("YARD_FRAMES")
	if path!="":
		await RenderingServer.frame_post_draw
		e.bench.stage.viewport.get_texture().get_image().save_png(path.path_join(name_+".png"))
		if name_=="preview":
			get_viewport().get_texture().get_image().save_png(path.path_join("panel.png"))

func exercise():
	e=load("res://scenes/editor.tscn").instantiate()
	add_child(e)
	y=e.yard
	await settle()
	var orig: String=e.canonical
	var hull: Dictionary=e.hull.duplicate(true)
	y._show_stern(true)
	await settle()
	check(hull==e.hull,"Без сдвига при открытии панели")
	y._show_stern(false)
	check(hull==e.hull and orig==e.canonical,"Выход без применения")
	y._show_stern(true)
	var heights: Array=[]
	var widths: Array=[]
	var drafts: Array=[]
	await snap("original")
	for i in 3:
		var tool=y.stern_tool
		tool.style.select(i)
		tool.style.item_selected.emit(i)
		var prev: String=e.canonical
		var lift: float=y.fields.lift.value
		y.fields.lift.value=5
		check(tool.clearance.visible,"Обнаружено пересечение винта")
		y.fields.lift.value=lift
		check(not tool.clearance.visible,"Зазор над винтом")
		check(prev==e.canonical and e.hull.frames==JSON.parse_string(prev).frames,"Предпросмотр")
		if i==0: await snap("preview")
		tool.apply_button.pressed.emit()
		print(e._status.text)
		var edited: String=e.canonical
		check(edited!=prev and e.hull.frames.slice(4)==hull.frames.slice(4),"Изменилась только корма")
		check(e.hull.workbench==hull.workbench and e.hull.decks==hull.decks and e.hull.parts==hull.parts,"Связи и палубы")
		var rep: Dictionary=e.refresh_panel()
		check(rep.has("draft_m") and y.stage.frame_profiles.stations.size()==71,"Плавучесть и набор")
		drafts.append(rep.get("draft_m",0.))
		heights.append(e.hull.frames[0].section[0].y)
		widths.append(e.hull.frames[0].section[5].x*2)
		await snap(["clipper","cruiser","transom"][i])
		check(e.undo() and e.canonical==prev,"Одна отмена")
		check(e.redo() and e.canonical==edited,"Повтор")
		await settle()
	print("STERN keel ",heights," deck ",widths," draft ",drafts)
	check(heights[0]>heights[1] and heights[1]>heights[2] and widths[2]>widths[0] and widths[0]>widths[1],"Различимые профили")
	check(drafts[0]!=drafts[1] and drafts[1]!=drafts[2],"Меняется гидростатика")
	var saved: String=e.canonical
	check(e.save_to("user://stern-test.json"),"Сохранение")
	e.load_preset("Пустой стапель")
	await settle()
	var empty: String=e.canonical
	y.seed_style.select(1)
	y._seed()
	check(e.hull.frames.size()==17 and is_equal_approx(e.hull.frames[0].section[0].y,heights[0]),"Клиперная с пустого стапеля")
	check(e.undo() and e.canonical==empty,"Отмена до пустого стапеля")
	await settle()
	y.fields.l.value=7.
	y.fields.w.value=2.
	y.fields.h.value=1.1
	y.fields.n.value=13.
	y.seed_style.select(3)
	y._seed()
	check(e.hull.frames.size()==13,"Малая шлюпка с транцем")
	if e.hull.frames.size()==13:
		e._edit_plan({"kind":"shell_refine"})
		await settle()
		y.open_page(0)
		y._show_stern(true)
		var refined: Array=e.hull.frames.duplicate(true)
		y.stern_tool.style.select(1)
		y.stern_tool.style.item_selected.emit(1)
		y.fields.breadth.value=24.
		y.stern_tool.apply_button.pressed.emit()
		check(e.hull.frames[0].section.size()==22 and e.hull.frames[0]!=refined[0] and e.hull.frames.slice(3)==refined.slice(3),"Смена кормы после добавления точек")
	check(e.load_from("user://stern-test.json") and saved==e.canonical and orig!=saved,"Загрузка")
	print("ACCEPTANCE STERNS ","PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)
