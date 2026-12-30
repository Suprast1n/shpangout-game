extends Node
## Идём от двух реальных чертежей до отказов опор, перекоса двери и течи.
const Lab := preload("res://scenes/brace_lab.tscn")
const ControlRoom := preload("res://scripts/damage_control.gd")
const RATE := 120
var ok := true

func check(result: bool, label: String) -> void:
	print("BRACE ",label," ",result)
	if not result:
		ok = false
		push_error(label)

func _ready() -> void:
	run.call_deferred()

func run() -> void:
	var tree := get_tree()
	tree.current_scene = null
	tree.change_scene_to_packed(Lab)
	await tree.scene_changed
	var lab = tree.current_scene
	lab.set_process(false)
	var left = lab.trials[0].ship
	var right = lab.trials[1].ship
	var a: Dictionary = JSON.parse_string(lab.Trial.blueprint(4))
	var b: Dictionary = JSON.parse_string(lab.Trial.blueprint(2))
	b.workbench.blocks[4].gauge_mm = 4.
	check(a==b,"Отличается только толщина средней стойки")
	var before := ""
	var residual := 0.
	var received := [0.,0.]
	var first := [0,0]
	var passed := 0
	var shared := 0.
	var previous_force := 0.
	for tick in range(1,30*RATE+1):
		if tick>1:
			lab.advance(1)
		for j in 2:
			var budget: PackedFloat64Array = lab.trials[j].ship.flood_balance()
			received[j] += budget[1]-budget[2]-budget[3]
			residual = maxf(residual,absf(received[j]-budget[4]))
		if tick<8*RATE:
			var m: Array = JSON.parse_string(right.brace_report())
			var force := absf(m[3].force_n)
			if first[0]==0 and m[4].failed_at!=null:
				first[0] = tick
				shared = force/previous_force
				check(m[4].local and m[4].force_n==0. and m[3].failed_at==null and m[5].failed_at==null,"Первая потеряла устойчивость полка №5")
			if first[1]==0 and m[3].failed_at!=null and m[5].failed_at!=null:
				first[1] = tick
				check(not m[3].local and not m[5].local and m[2].failed_at==null,"Изгиб соседей при перераспределении")
			previous_force = force
			var sample: PackedFloat64Array = right.panel_sample(lab.trials[1].door_panel)
			if passed==0 and (sample[7]!=0. or sample[8]!=0.):
				passed = tick
		if tick==5*RATE:
			before = right.trial_save()
		if tick in [5*RATE,12*RATE,30*RATE]:
			var hash_before: String = right.state_hash()
			if tick==5*RATE:
				lab.view.pressed.emit()
				check(lab.holds.size()==2 and lab.ticks==tick,"Два трюма в тот же момент")
			lab.refresh()
			if tick==12*RATE:
				check_view(lab)
				lab.view.pressed.emit()
				check(lab.holds.is_empty() and lab.ticks==tick,"Возврат к графикам без перемотки")
			check(hash_before==right.state_hash(),"Смена вида и чтение показаний не влияют на расчёт")
			print("AT ",tick," water L ",lab.plots[0].litres," ",lab.plots[1].litres," loads ",lab.plots[1].members.map(func(m):return snappedf(m.force_n,0.01)))
	print("TIMES ",first," leak ",passed," ratio ",shared," balance ",residual)
	check(first[0]>0 and first[1]>first[0] and passed>first[1],"Каскад предшествует течи")
	check(shared>1.45 and shared<1.55,"Передача половины соседнего пролёта")
	check(residual<1e-8,"Сохранение объёма с пробоиной и течами")
	check(lab.plots[0].litres==0. and lab.plots[1].litres>0.,"Вода за переборкой только при отказе")
	check(lab.plots[0].panel[5]==0. and lab.plots[1].panel[5]>0. and lab.plots[1].panel[6]>0.,"Щель и нижний шов")
	var text := ControlRoom.brace_summary(lab.plots[1].members)
	check(text.contains("3 из 9") and text.contains("прогиб"),"Отказ виден в консоли живучести")
	var evt: Array = JSON.parse_string(right.flooding_report()).events
	check(evt.any(func(o):return o.message.contains("устойчивости полки")) and evt.any(func(o):return o.message.contains("пластический шарнир")),"Журнал причин")
	for ship in [left,right]:
		var replay: Dictionary = JSON.parse_string(ship.replay_verify())
		check(replay.ok and replay.ticks_compared==30*RATE,"Покадровый повтор")
	var expected: String = right.state_hash()
	check(right.load_trial(before),"Загрузка между двумя отказами")
	right.advance_ticks(25*RATE)
	check(right.state_hash()==expected,"Тот же каскад при продолжении")
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = true
	event.position = Vector2(73+56*2,220)
	lab.plots[1]._gui_input(event)
	check(lab.plots[0].selected==2 and lab.plots[1].selected==2,"Общий выбор опоры")
	lab.gauge.select(1)
	lab.gauge.item_selected.emit(1)
	lab.advance(30*RATE-1)
	lab.refresh()
	check(lab.plots[1].mm==3 and lab.plots[1].litres==0. and lab.plots[1].members.all(func(m):return m.failed_at==null),"При толщине 3 мм все стойки в работе")
	lab.gauge.select(2)
	lab.gauge.item_selected.emit(2)
	lab.advance(8*RATE-1)
	check(left.state_hash()==right.state_hash(),"Одинаковые варианты совпадают")
	var path := OS.get_environment("BRACE_PREVIOUS")
	if not path.is_empty():
		check(right.load_trial(FileAccess.get_file_as_string(path)),"Запись со старой схемой опор")
		right.advance_ticks(600)
		print("OLD HASH ",right.state_hash())
		check(right.state_hash()==OS.get_environment("BRACE_HASH"),"Продолжение старой записи")
	lab.gauge.select(1)
	lab.gauge.item_selected.emit(1)
	lab.yard.pressed.emit()
	if tree.current_scene==lab:
		push_error("Не удалось открыть опыт на верфи")
		tree.quit(1)
		return
	await tree.scene_changed
	await launch_from_yard(tree)
	print("BRACES PASS ",ok)
	get_tree().quit(0 if ok else 1)

func check_view(lab) -> void:
	var depth := []
	for i in 2:
		var hold = lab.holds[i]
		var sheet: Dictionary = hold.skin.sheets[0]
		var data: Image = sheet.image
		var point := data.get_pixel(data.get_width()>>1,data.get_height()>>1)
		var gap := data.get_pixel(roundi(0.55*(data.get_width()-1)),0).g
		var door: Dictionary = sheet.doors[0]
		var leaf: Vector3 = door.mat.get_shader_parameter("leaf")
		check(hold.water.mesh!=null and door.node.visible and hold.skin.last==lab.ticks,"Лист, закрытая дверь и вода в одном кадре")
		check(is_equal_approx(leaf.z,lab.plots[i].panel[5]) and is_equal_approx(gap,lab.plots[i].panel[6]),"Щели у порога и в шве в масштабе 1:1")
		depth.append(point.r)
	print("BOW m ",depth)
	check(depth[1]>depth[0] and depth[0]>0.,"Лист выгнулся в сторону приёмного отсека")
	var camera: Camera3D = lab.holds[0].camera
	var old := camera.transform
	var at: Vector2 = lab.holds[1].get_global_rect().get_center()
	var motion := InputEventMouseMotion.new()
	motion.position = at
	get_viewport().push_input(motion,true)
	for pressed in [true,false]:
		var click := InputEventMouseButton.new()
		click.pressed = pressed
		click.position = at
		click.button_index = MOUSE_BUTTON_LEFT
		get_viewport().push_input(click,true)
	# Сравниваем направление взгляда с центром порога и со старым ракурсом.
	var sill := Vector3(0.,0.2,-0.3)
	var before := -old.basis.z.dot(old.origin.direction_to(sill))
	var after := -camera.basis.z.dot(camera.position.direction_to(sill))
	check(lab.low and camera.transform==lab.holds[1].camera.transform and camera.position.y<old.origin.y and after>before and after>0.97,"Обе камеры перешли к порогу")

func launch_from_yard(tree: SceneTree) -> void:
	var editor = tree.current_scene
	for i in 3:
		await tree.process_frame
	check(editor.project_path.is_empty() and editor.hull.workbench.blocks[4].gauge_mm==3,"Выбранный вариант открыт без пути к чужому проекту")
	editor.yard.open_page(3)
	editor.yard.fields.walls.select(2)
	editor.yard.fields.walls.item_selected.emit(2)
	for i in 3:
		await tree.process_frame
	check(editor.yard.wall_view.report.posts==9,"Редактор распознал девять стоек")
	print("DESIGN MASS ",editor.design.displacement_t)
	editor.handoff_to_simulation()
	if tree.current_scene==editor:
		check(false,"Спуск с верфи")
		return
	await tree.scene_changed
	var game = tree.current_scene
	game.process_mode = Node.PROCESS_MODE_DISABLED
	var ship = game.ship
	var net: Dictionary = JSON.parse_string(JSON.parse_string(ship.trial_save()).recipe.flooding_json)
	for p in net.panels:
		if p.door!=null:
			var door := int(p.door)
			var source := int(net.openings[door].b.Compartment)
			check(ship.order_opening(door,false,0.) and ship.make_breach(source,0.6,0.4)>=0,"Пробоина после спуска с верфи")
			break
	ship.advance_ticks(1200)
	game._update_hud()
	game.wall_skin.refresh()
	check(game.wall_skin.sheets.size()==1 and game.wall_skin.last==ship.tick() and not game.blocks.meshes["profile5"].visible,"После спуска профили перенесены на подвижный лист")
	print("DESIGN HUD ",game.summary.text)
	check(game.summary.text.contains("Стойка №5") and game.summary.text.contains("прогиб"),"Показания в консоли построенного судна")
