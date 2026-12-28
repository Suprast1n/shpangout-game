extends Node
## Полный рейс из редактора. WATER_FRAMES — каталог для пар кадров в одном тике.
var directory := OS.get_environment("WATER_FRAMES")
var trial
var ship
var camera := Camera3D.new()
var ok := true
var admitted := 0.
var next_crest := 0.
var opening: int
var anchor := Vector3.ZERO

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("CARGO BREACH ",label," ",value)
	if not value:
		ok = false
		push_error(label)

func prepare_design(_editor) -> void:
	pass

func exercise() -> void:
	var tree := get_tree()
	tree.current_scene = null
	tree.change_scene_to_file(TrialSession.EDITOR)
	await tree.scene_changed
	var editor = tree.current_scene
	if not editor.load_preset("Грузовой пароход · 136 м"):
		tree.quit(1)
		return
	prepare_design(editor)
	if not ok:
		tree.quit(1)
		return
	editor.find_child("ProjectMenu",true,false).get_popup().id_pressed.emit(10)
	await tree.scene_changed
	trial = tree.current_scene
	ship = trial.ship
	trial.slipway.start.pressed.emit()
	trial.slipway._process(trial.slipway.duration)
	ship.process_mode = Node.PROCESS_MODE_DISABLED
	ship.advance_ticks(120)
	trial.water_foam.button_pressed = false
	trial.dcc.show()
	trial._update_hud()
	var plan = trial.flood_plan
	var level: int = plan.levels.find(4.86)
	plan.decks.select(level)
	plan.decks.item_selected.emit(level)
	await tree.process_frame
	await tree.process_frame
	check(trial.free_sail!=null and trial.working_hold!=null and plan.boxes.has(382),"Рейс и ячейка №383")
	if not ok:
		tree.quit(1)
		return
	var click := InputEventMouseButton.new()
	click.button_index = MOUSE_BUTTON_LEFT
	click.pressed = true
	click.position = plan.boxes[382].get_center()
	plan._pick(click)
	trial._update_hud()
	opening = ship.opening_count()
	plan.area.value = 200
	plan.leak.pressed.emit()
	var marks: PackedVector4Array = ship.side_breach_marks()
	check(marks.size()==2 and is_equal_approx(marks[0].w,0.02) and marks[1].z==opening,"Одна пробоина 200 см²")
	if not ok:
		tree.quit(1)
		return
	check(trial.inside.breaches.projections.size()==1,"Вырез виден до следующего тика")
	trial.hull.add_child(camera)
	camera.near = 0.015
	camera.far = 6200
	if not directory.is_empty():
		for node in trial.get_children():
			if node is CanvasLayer or node is Control:
				node.hide()
		camera.make_current()
	await run_case()

func run_case() -> void:
	var tree := get_tree()
	await sample(240)
	check(ship.flood_volume_m3()==0.0 and ship.flood_impacts()[0].w==0.0,"В штиль отверстие сухое")
	trial._set_weather(18.,90.,42)
	await sample(255)
	check(absf(ship.opening_sample(opening)[0]-0.051707)<0.00001,"Расход в первой волне")
	var jet: Vector4 = ship.flood_impacts_at(trial.inside.breaches.projections)[0]
	print("IMPACT ",jet," anchor ",anchor)
	check(is_equal_approx(jet.w,ship.opening_sample(opening)[0]) and jet.y<anchor.y and jet.z<anchor.z and absf(jet.z-7.762997)<0.001,"Струя падает в трюм от листа")
	if not directory.is_empty():
		for t in [267,279,291,303,315,327,339,351,375,410]:
			await sample(t)
	await sample(465)
	check(ship.opening_sample(opening)[0]==0.0 and ship.flood_impacts()[0].w==0.0,"Между волнами струи нет")
	if not directory.is_empty():
		for t in [1060,1090,1120,1150,1180,1200]:
			await sample(t)
	await sample(1215)
	var volume: float = ship.flood_volume_m3()
	check(absf(admitted-volume)<1e-9 and ship.deck_water_m3()==0., "Весь объём пришёл через пробоину №383")
	# После изменения качки гребень проходит раньше. Проверяем весь
	# интервал после сухого отверстия, включая обратный ток на спаде.
	print("CARGO BREACH crest ",next_crest," volume ",volume)
	check(absf(volume-0.147080)<0.000001 and next_crest>0.03,"Вторая волна перед заделкой")
	check(ship.opening_sample(opening)[0] < 0., "На спаде второй волны вода выходит через пробоину")
	if OS.get_environment("CARGO_SEAL_UI")=="1":
		# Штатная задержка бригады. Пластыря не должно быть до исполнения.
		trial._update_hud()
		var row: Dictionary = trial._open_rows.back()
		check(row.kind=="breach" and row.button.text=="Заделать","Команда полной заделки")
		row.button.pressed.emit()
		await sample(8414)
		check(ship.side_breach_marks()[1].y==1.0,"Бригада ещё работает")
		await sample(8417)
		volume = ship.flood_volume_m3()
		await sample(8537)
	else:
		# Тот же приказ без ожидания, чтобы сопоставить с контрольным рейсом.
		check(ship.order_patch(opening,0.0,0.0),"Заделка без задержки")
		await sample(1217)
		if not directory.is_empty():
			for t in [1250,1280,1320,1360,1400]:
				await sample(t)
		await sample(2040)
		print("REPAIR HASH ",ship.state_hash())
	check(ship.side_breach_marks()[1].y==0.0 and ship.flood_impacts()[0].w==0.0,"Пластырь и нулевой поток")
	check(absf(ship.flood_volume_m3()-volume)<0.0000001,"Набранная вода осталась")
	# Снятие и частичная заделка меняют только просвет уже существующей пробоины.
	for factor in [1.0,0.3]:
		check(ship.order_patch(opening,factor,0.0),"Изменение пластыря")
		ship.advance_ticks(2)
		trial.inside.refresh(true)
		var mount = trial.inside.breaches.get_node("Breach%d" % opening)
		check(mount.position==anchor and mount.has_node("TornEdge") and not mount.has_node("Patch")
			and is_equal_approx(ship.opening_sample(opening)[1],0.02*factor),"Просвет ×%s" % factor)
	tree.quit(0 if ok else 1)

func advance_with_flow(tick: int) -> void:
	# Вплоть до ремонта интегрируем именно расход пробоины по каждому тику.
	for _step in range(ship.tick(), tick):
		ship.advance_ticks(1)
		var q: float = ship.opening_sample(opening)[0]
		admitted += q / 120.
		if ship.tick() > 465:
			next_crest = maxf(next_crest, q)


func sample(tick: int) -> void:
	advance_with_flow(mini(1215, tick))
	if tick > ship.tick():
		ship.advance_ticks(tick-ship.tick())
	var before: String = ship.state_hash()
	trial._process(0.0)
	trial.inside.refresh(true)
	var marks = trial.inside.breaches
	var mount = marks.get_node("Breach%d" % opening)
	if anchor==Vector3.ZERO:
		anchor = mount.position
		check(anchor.distance_to(Vector3(5,4.94,8.056894))<0.0001,"Привязка к левому борту")
	var sealed: bool = ship.side_breach_marks()[1].y==0.0
	check(mount.position==anchor and mount.has_node("Patch")==sealed and mount.has_node("TornEdge")!=sealed
		and trial.skin_steel.get_shader_parameter("breach_count")==1 and ship.state_hash()==before,
		"Тик %d · обшивка соответствует состоянию, хеш не изменён" % tick)
	print("SHOT %d %.3f %.3f %s" % [tick,1000*ship.opening_sample(opening)[0],1000*ship.flood_volume_m3(),sealed])
	if not directory.is_empty():
		await snap("outside",Vector3(0.59,1.02,1.65),Vector3.ZERO,28)
		await snap("inside",Vector3(0.55,0.31,-0.65),Vector3(0,0.01,-0.13),49)

func snap(side: String, eye: Vector3, aim: Vector3, fov: float) -> void:
	camera.fov = fov
	camera.position = anchor+eye
	camera.look_at(trial.hull.to_global(anchor+aim),trial.hull.global_basis.y)
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var frame := get_viewport().get_texture().get_image()
	var path := directory.path_join("%s-%d.png" % [side,ship.tick()])
	check(frame.save_png(path)==OK,path)
