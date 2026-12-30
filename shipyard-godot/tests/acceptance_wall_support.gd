extends Node
## Одна баржа из редактора. Вода приходит только из моря, с одной стороны двери.
const Parts := preload("res://scripts/bench/yard_parts.gd")
var e
var y
var ok := true

func check(result: bool, label: String) -> void:
	print("WALL ",label," ",result)
	if not result:
		ok = false
		push_error(label)

func _ready() -> void:
	exercise.call_deferred()

func settle() -> void:
	for i in 4:
		await get_tree().process_frame

func history_key(redo := false) -> void:
	for down in [true,false]:
		var event := InputEventKey.new()
		event.keycode = KEY_Z
		event.pressed = down
		event.ctrl_pressed = true
		event.shift_pressed = redo
		get_viewport().push_input(event)

func displacement_kg() -> float:
	var hydro: Dictionary = JSON.parse_string(e.ship.design_hydro_report(e.canonical))
	check(hydro.has("displacement_t"),"Осадка с фактической массой деталей")
	return 1000.*hydro.get("displacement_t",0.)

func snap(name: String) -> void:
	var dir := OS.get_environment("WALL_FRAMES")
	if dir.is_empty():
		return
	await settle()
	await RenderingServer.frame_post_draw
	check(get_viewport().get_texture().get_image().save_png(dir.path_join(name+".png"))==OK,"Кадр "+name)

func trial(label: String, pitch: float, gauge: float) -> PackedFloat64Array:
	var ship = e.ship
	if not ship.load_blueprint(e.canonical,283000.,1.1) or not ship.attach_build():
		check(false,ship.last_error())
		return []
	var net: Dictionary = JSON.parse_string(JSON.parse_string(ship.trial_save()).recipe.flooding_json)
	var k := -1
	for i in net.panels.size():
		if net.panels[i].door!=null:
			k = i
	if k<0:
		check(false,"У двери нет привязки")
		return []
	var p: Dictionary = net.panels[k]
	check(is_equal_approx(p.pitch_m,pitch) and is_equal_approx(p.gauge_m,gauge),"Размеры в сети "+label)
	var source := int(net.openings[int(p.door)].b.Compartment)
	check(ship.order_opening(int(p.door),false,0.) and ship.make_breach(source,0.6,0.4)>=0,"Закрытие и пробоина")
	var received := 0.
	var residual := 0.
	for i in 3600:
		ship.advance_ticks(1)
		var b: PackedFloat64Array = ship.flood_balance()
		received += b[1]-b[2]
		residual = maxf(residual,absf(received-b[4]))
	var sample: PackedFloat64Array = ship.panel_sample(k)
	var behind := 0.
	for c in JSON.parse_string(ship.flooding_report()).compartments:
		if net.compartments[int(c.index)].x_start==0.:
			behind += c.water_m3
	check(behind>0. if label=="original" else behind==0., "Весь приёмный отсек "+label)
	print("VOLUME ",label," ",behind)
	print("TEST ",label," ",sample," received ",received," residual ",residual)
	check(residual<1e-8 and sample[10]>0.,"Баланс "+label)
	var replay: Dictionary = JSON.parse_string(ship.replay_verify())
	check(replay.ok and replay.ticks_compared==3600,"Повтор "+label)
	return sample

func mesh_area(mesh: Mesh) -> float:
	var v := mesh.get_faces()
	var sum := 0.
	for i in range(0,v.size(),3):
		sum += .5*(v[i+1]-v[i]).cross(v[i+2]-v[i]).length()
	return sum

func fitted_walls() -> void:
	e.refresh_panel()
	if not e.ship.load_design(e.canonical) or not e.ship.attach_build():
		check(false,e.ship.last_error())
		return
	var model := preload("res://scripts/wall_skin.gd").new()
	var grid := preload("res://scripts/bench/chunks.gd").new()
	var source := MeshInstance3D.new()
	source.mesh = e.bench.stage.frame_profiles.walls.mesh
	add_child(model)
	add_child(source)
	add_child(grid)
	model.setup(e.ship,JSON.parse_string(e.canonical),grid,source)
	var total := 0.
	for part in model.get_children():
		# В группах первый меш — собственно лист. Прочие стены лежат отдельно.
		total += mesh_area(part.mesh if part is MeshInstance3D else part.get_child(0).mesh)
	check(model.sheets.size()==1 and not source.visible,"На Ладоге выделена стена с подрезанной стойкой")
	check(absf(total-mesh_area(source.mesh))<0.002,"После разбиения сохранена площадь всех стен у скулы")
	source.queue_free()
	grid.queue_free()
	model.queue_free()

func exercise() -> void:
	e = preload("res://scenes/editor.tscn").instantiate()
	add_child(e)
	y = e.yard
	await settle()
	# На «Ладоге» проверяем также посадку у скулы. Стойка должна
	# заканчиваться на обшивке и после подрезки продолжать держать лист.
	y.open_page(3)
	y.fields.walls.select(3)
	y.fields.walls.item_selected.emit(3)
	await settle()
	y.wall_view._focus()
	y.wall_view.post.value = -2.5
	var seat: Dictionary = y.wall_view._member(1)
	if seat.is_empty():
		check(false, "Нет опоры на скуле «Ладоги»")
		get_tree().quit(1)
		return
	print("SEAT ",seat.at," ",seat.size)
	check(seat.at[2]>0 and seat.size[2]<460 and not y.wall_view.install.disabled,"Подрезка по скуле")
	y.wall_view.install.pressed.emit()
	await settle()
	check(y.wall_view.report.posts==1,"Подрезанная стойка участвует в расчёте")
	fitted_walls()
	y.wall_view.post.value = -2.5
	check(y.wall_view.install.disabled,"Повторная установка в том же месте заблокирована")
	history_key()
	await settle()
	check(y.wall_view.report.posts==0,"Ctrl+Z для подрезанной стойки")
	var h: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://blueprints/barge.json"))
	h.name = "Проба переборки"
	h.parts = [Parts.wall(true,-1.,-3.,3.,0.,3.,"steel").part,Parts.wall(true,1.,-3.,3.,0.,3.,"steel").part]
	var blocks := []
	for i in range(-5,6):
		if i!=0:
			blocks.append(Parts.item(blocks.size()+1,"webframe",0.,i*0.5,0.,[0.12,0.16,3.]))
	h.workbench = {"step_cm":1,"bounds":[2400,800,400],"blocks":blocks,"links":[]}
	check(e.load_json(JSON.stringify(h)),"Баржа с набором")
	e._set_mode(4)
	await settle()
	check(e.plan._proposal().get("gauge_mm")==4., "Новая стальная стена на плане")
	y.open_page(3)
	for control in y.form.get_children():
		if control is Button and control.text=="Установить стену":
			control.pressed.emit()
			break
	await settle()
	if not y.wall_view or y.wall_view.weakest.is_empty():
		check(false,"Инспектор добавленной стены "+e._status.text)
		get_tree().quit(1)
		return
	check(y.wall_view.report.posts==10 and y.wall_view.weakest.pitch_m==1.,"Наибольший пролёт 1 м")
	e._edit_plan({"kind":"place","part":{"kind":"door","material":"steel","a":[0.,-0.15,0.2],"b":[0.,0.15,2.]}})
	await settle()
	y.wall_view._focus()
	await snap("original")
	var original: String = e.canonical
	var base_mass := displacement_kg()
	var before := trial("original",1.,0.004)
	if before.is_empty():
		get_tree().quit(1)
		return
	check(before[5]>0. and before[6]>0. and before[9]>0.,"Щель, шов и затопление за дверью")
	y.fields.wall_mm.value = 8.
	check(e.canonical==original and not y.wall_view.apply.disabled,"Предпросмотр без записи")
	y.wall_view.apply.pressed.emit()
	await settle()
	var thick: String = e.canonical
	var sheet_kg := displacement_kg()-base_mass
	check(absf(sheet_kg-(6.*3.-0.3*1.8)*0.004*7850.)<0.01,"Масса утолщения с вычетом двери")
	check(e.save_to("user://wall-gauge.json"),"Сохранение толщины")
	check(thick!=original and y.wall_view.weakest.yield_pa==32000.,"Утолщение до 8 мм")
	var heavy := trial("thick",1.,0.008)
	check(heavy.size()==14 and heavy[4]==0. and heavy[9]==0.,"Толстый лист сохранил герметичность")
	e.undo()
	await settle()
	check(e.canonical==original,"Отмена толщины")
	e.redo()
	check(e.canonical==thick,"Повтор толщины")
	e.undo()
	await settle()
	y.wall_view.post.value = 0.
	check(y.wall_view.install.disabled,"Видимое предупреждение о дверном проёме")
	y.wall_view.install.pressed.emit()
	check(e.canonical==original,"Проём свободен от стоек")
	for pos in [-0.25,0.25]:
		y.wall_view.post.value = pos
		y.wall_view.install.pressed.emit()
		await settle()
	check(y.wall_view.report.posts==12 and y.wall_view.weakest.pitch_m==0.5,"Стойки по обе стороны двери")
	y.wall_view._focus()
	await snap("framed")
	var framed: String = e.canonical
	var posts_kg := displacement_kg()-base_mass
	var beam_area := (2.*0.12+0.16-2.*0.006)*0.006
	check(absf(posts_kg-2.*3.*beam_area*7850.)<0.01,"Масса двух двутавров")
	print("EXTRA KG sheet ",sheet_kg," posts ",posts_kg)
	history_key()
	await settle()
	check(y.wall_view.report.posts==11,"Ctrl+Z отменяет одну стойку")
	history_key(true)
	await settle()
	check(e.canonical==framed,"Ctrl+Shift+Z возвращает стойку")
	check(e.save_to("user://wall-test.json") and e.load_from("user://wall-test.json") and e.canonical==framed,"Перенос проекта с опорами")
	var after := trial("posts",0.5,0.004)
	check(after.size()==14 and after[4]==0. and after[9]==0.,"Тонкий лист с опорами сохранил герметичность")
	check(e.load_from("user://wall-gauge.json") and e.canonical==thick,"Открытие утолщённого листа")
	print("SUPPORT PASS ",ok)
	get_tree().quit(0 if ok else 1)
