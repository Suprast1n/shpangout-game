extends Node
const T := preload("res://scripts/hold_trial.gd")
var lab = preload("res://scenes/breach_lab.tscn").instantiate()
var directory := OS.get_environment("WATER_FRAMES")
var ok := true
var residual := 0.
var error := 0.

func _ready() -> void:
	run.call_deferred()

func check(value: bool, label: String) -> void:
	if not value:
		push_error(label)
		ok = false

func capture(title: String, inside: bool) -> void:
	lab.camera_inside(inside)
	if directory.is_empty():
		return
	await RenderingServer.frame_post_draw
	var frame := get_viewport().get_texture().get_image()
	check(frame.save_png(directory.path_join(title+".png"))==OK,"Кадр "+title)

func center_pixel() -> Color:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	return img.get_pixelv(img.get_size()/2)

func check_mask() -> void:
	if DisplayServer.get_name()=="headless":
		return
	var camera: Camera3D = lab.get_node("Camera")
	camera.global_position = lab.ship.to_global(Vector3(0.5,2.52,1.3))
	camera.look_at(lab.ship.to_global(Vector3(0.5,0.,1.3)),lab.ship.global_basis.x)
	var sea: MeshInstance3D = lab.get_node("Ocean")
	var frames: int = lab.mat.get_shader_parameter("loft_frames")
	var masked := await center_pixel()
	sea.hide()
	var dry := await center_pixel()
	sea.show()
	lab.mat.set_shader_parameter("loft_frames",0)
	var unmasked := await center_pixel()
	lab.mat.set_shader_parameter("loft_frames",frames)
	print("MASK masked=",masked," dry=",dry," unmasked=",unmasked)
	check(masked.is_equal_approx(dry) and absf(dry.r-unmasked.r)+absf(dry.g-unmasked.g)+absf(dry.b-unmasked.b)>0.05,"Отсечение моря в сухом трюме")

func until(target: int) -> void:
	var ship = lab.ship
	while ship.tick()<target:
		# Вход интегратора на начале шага. Сравнение в мировой точке порога.
		var lip: Vector3 = ship.to_global(T.LIP)
		var sill: Vector3 = ship.to_global(T.LIP-Vector3.UP*T.SIZE.y*0.5)
		var h: float = ship.wave_surface_heights(PackedVector2Array([Vector2(lip.x,lip.z)]))[0]
		ship.advance_ticks(1)
		var a: PackedFloat64Array = ship.opening_sample(0)
		var b: PackedFloat64Array = ship.flood_balance()
		error = maxf(error,absf(a[2]-maxf(0.,h-sill.y)))
		residual = maxf(residual,maxf(absf(b[5]),absf(b[4]-b[0]-a[0]/120.)))
	lab.sync_view()
	print("HOLD ",lab.readout.text, " удар ",ship.flood_impacts()[0])

func run() -> void:
	add_child(lab)
	lab.set_process(false)
	var ship = lab.ship
	# Непозиционированная пробоина исходной сборки. Та же геометрия, качка,
	# море и время до первого притока. На гребне в центре отсека ещё сухо.
	check(T.start(ship,T.OPEN,true)==0,"Старый ввод")
	ship.advance_ticks(1021)
	var old_crest: float = ship.flood_volume_m3()
	ship.advance_ticks(120)
	print("BASELINE t=8.508 ",old_crest," t=9.508 ",ship.flood_volume_m3())
	check(old_crest==0. and ship.flood_volume_m3()>0.07,"Воспроизведение расхождения")
	lab.restart()
	check(lab.opening==0 and lab.mat.get_shader_parameter("loft_frames")>0,"Маска корпуса")
	check(not lab.mat.get_shader_parameter("show_foam"),"Пена выключена")
	until(2)
	check(lab.pool.mesh==null,"Сухой трюм")
	await capture("approach",false)
	until(930)
	await capture("trough",false)
	until(1021)
	var crest: float = ship.flood_volume_m3()
	check(crest>0.2 and ship.flood_impacts()[0].w>0.3,"Струя на гребне")
	await capture("crest",false)
	await capture("jet",true)
	var saved: String = ship.trial_save()
	until(1081)
	await capture("rise",true)
	until(1141)
	check(ship.flood_volume_m3()>crest and ship.opening_sample(0)[0]==0.,"Волна ушла")
	var hash_after: String = ship.state_hash()
	# Ещё несколько гребней до покрытия настила. Снимок нужен и без пены.
	if not directory.is_empty():
		for i in 200:
			ship.advance_ticks(30)
			if ship.flood_impacts()[0].y>0.03 and ship.flood_impacts()[0].w>0.18:
				lab.sync_view()
				print("POOL ",lab.readout.text)
				await capture("pool",true)
				break
	check(ship.load_trial(saved),"Загрузка опыта")
	ship.advance_ticks(120)
	check(ship.state_hash()==hash_after,"Продолжение опыта")
	check(ship.load_trial(saved),"Загрузка на гребне")
	lab.repair()
	check(ship.flood_impacts()[0].w==0. and lab.plug.visible,"Заделка остановила струю")
	until(1070)
	await capture("repair",true)
	until(2400)
	check(absf(ship.flood_volume_m3()-crest)<1e-10,"Вода осталась")
	check(JSON.parse_string(ship.replay_verify()).ok,"Повтор заделки")
	lab.cases.select(T.CLOSED)
	lab.restart()
	until(1021)
	check(lab.plug.visible and lab.pool.mesh==null and not ship.flood_volume_m3(),"Закрытый проём")
	await check_mask()
	await capture("dry",true)
	until(2400)
	check(ship.flood_volume_m3()==0. and JSON.parse_string(ship.replay_verify()).ok,"Сухой повтор")
	lab.cases.select(T.RETURN)
	lab.restart()
	until(230)
	check(ship.opening_sample(0)[0]<0. and ship.flood_volume_m3()<84.,"Выпуск воды")
	await capture("return",false)
	check(JSON.parse_string(ship.replay_verify()).ok,"Повтор подпора")
	print("HOLD max_head_error=",error," max_volume_error=",residual)
	check(error<0.00001 and residual<1e-11,"Напор и баланс")
	print("BREACH PASS=",ok)
	get_tree().quit(0 if ok else 1)
