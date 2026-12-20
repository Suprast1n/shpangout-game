extends Node
## Полный проход, отдельная проверка повтора и сверка высот у борта.
var lab = preload("res://scenes/wake_lab.tscn").instantiate()
var ok := true
var max_midpoint := 0.0
var directory := OS.get_environment("WATER_FRAMES")

func _ready() -> void:
	run.call_deferred()

func check(value: bool, label: String) -> void:
	if not value:
		push_error(label)
		ok = false

func capture(title: String) -> void:
	if directory.is_empty():
		return
	await RenderingServer.frame_post_draw
	var frame := get_viewport().get_texture().get_image()
	check(frame.save_png(directory.path_join(title+".png"))==OK,"Кадр "+title)

func run() -> void:
	add_child(lab)
	lab.set_process(false)
	if OS.get_environment("WATER_BENCH") == "1":
		await benchmark()
		get_tree().quit(0 if ok else 1)
		return
	var ship = lab.ship
	var deep := 0.0
	var trace: FileAccess
	if not directory.is_empty():
		trace = FileAccess.open(directory.path_join("probes.csv"),FileAccess.WRITE)
		trace.store_line("water,depth_m,setting_m_s,t_s,speed_m_s,yaw_rad,eta_m,heel_deg,ship_heel_deg")
	for run_case in [[0,0,0],[0,1,0],[0,0,1],[0,0,2],[0,1,1],[0,1,2],[1,0,0]]:
		lab.mode.select(0)
		lab.depth.select(run_case[1])
		lab.speed.select(run_case[2])
		if run_case[0]:
			# Контрольный опыт старой библиотеки без возбуждения второго судна.
			check(ship.load_design(lab.design_json) and ship.start_wake_run(200.,0.),"Контроль")
		else:
			lab.restart()
		var name_id := ("old" if run_case[0] else ("shallow" if run_case[1] else "deep"))
		for i in 420:
			ship.advance_ticks(12)
			if trace:
				var v: PackedFloat64Array = ship.wake_observations()
				trace.store_line("%s,%d,%d,%.1f,%.5f,%.7f,%.7f,%.7f,%.7f" % [name_id,v[6],v[7],ship.simulation_time(),v[5],v[8],v[3],v[4],v[9]])
			if not run_case[0] and i in [179,319,419]:
				lab.sync_view(0.1)
			if not run_case[0] and run_case[2]==0 and i in [179,319,419]:
				await capture(name_id+str((i+1)/10))
				if i in [179,319]:
					lab.lines.button_pressed = true
					await capture(name_id+"-lines"+str((i+1)/10))
					lab.lines.button_pressed = false
		var m: PackedFloat64Array = ship.wake_observations()
		print("WAKE ",name_id," speed=",m[7]," arrival=",m[0]," roll=",m[1]," peak=",m[2]," stopped=",m[5]," yaw=",m[8]," hash=",ship.state_hash())
		check(abs(m[5])<0.01 and abs(m[8]-0.65)<0.01,"Поворот и остановка")
		if run_case[0]:
			check(m[0]<0 and m[1]<0.001,"Контроль без обратной связи")
		else:
			check(m[0]>0 and m[0]<38 and m[1]>0.001 and m[1]<20,"Реакция баржи")
			if run_case[2]==0:
				if run_case[1]:
					check(abs(m[2]-deep)>0.001,"Различие глубин")
				else:
					deep = m[2]
					var at_stop := mean_square(ship.local_heights())
					ship.advance_ticks(30*120)
					var decayed := mean_square(ship.local_heights())
					print("DECAY mean_square_m2=",at_stop," after30s=",decayed)
					check(at_stop>0.0 and decayed<0.5*at_stop,"Затухание следа")
	if trace:
		trace.close()
	lab.mode.select(0)
	lab.storm.set_pressed_no_signal(true)
	lab.restart()
	var max_delta := 0.0
	for i in 18:
		ship.advance_ticks(120)
		lab.sync_view(1.0)
		max_delta = maxf(max_delta,compare_water())
	print("STORM max_vertex_delta_m=",max_delta," max_midpoint_m=",max_midpoint)
	check(max_midpoint<0.06,"Ошибка интерполяции между вершинами")
	check(max_delta<0.0001,"Высота на вершинах у борта")
	await capture("storm")
	if not directory.is_empty():
		lab.view.select(1)
		lab.pitch = 0.095
		lab.azimuth = 0.79
		lab.radius = 101.0
		lab._camera()
		await capture("storm-bow")
		lab.foam.button_pressed = true
		await capture("storm-foam")
	var save: String = ship.trial_save()
	var hash_at_save: String = ship.state_hash()
	var repeated: Dictionary = JSON.parse_string(ship.replay_verify())
	print("REPLAY ",repeated)
	check(repeated.ok,"Детерминированный повтор")
	ship.advance_ticks(189)
	var after: String = ship.state_hash()
	var expected: PackedFloat32Array = ship.local_heights()
	check(ship.load_trial(save),"Загрузка "+ship.last_error())
	check(ship.state_hash()==hash_at_save and ship.coupled_water(),"Хеш при загрузке")
	ship.advance_ticks(189)
	check(ship.state_hash()==after and ship.local_heights()==expected,"Продолжение после загрузки")
	print("WATER PASS=",ok)
	get_tree().quit(0 if ok else 1)

# Независимое вычисление вершин из фактически загруженных параметров материала.
func compare_water() -> float:
	var mat: ShaderMaterial = lab.mat
	var a: PackedVector4Array = mat.get_shader_parameter("waves_a")
	var b: PackedVector4Array = mat.get_shader_parameter("waves_b")
	# В headless у DummyRenderer нет обратного чтения обновлений текстуры.
	var img: Image = lab.patch.image
	if DisplayServer.get_name()!="headless":
		img = mat.get_shader_parameter("reactive_heightmap").get_image()
	var origin: Vector2 = mat.get_shader_parameter("reactive_origin")
	var cell: float = mat.get_shader_parameter("reactive_cell")
	var t: float = mat.get_shader_parameter("sim_time")
	var error := 0.0
	for x in [-40,0,40]:
		for z in [-9,9]:
			var p: Vector3 = lab.ship.transform*Vector3(x,5,z)
			var q := Vector2(p.x,p.z).round()
			var ends := 0.0
			for i_end in 2:
				var point := q+Vector2.ONE*i_end
				var uv := (point-origin)/cell
				var pos := Vector2i(uv)
				var d := uv-Vector2(pos)
				var h := 0.0
				for i in 2:
					for j in 2:
						h += img.get_pixel(pos.x+i,pos.y+j).r*(d.x if i else 1-d.x)*(d.y if j else 1-d.y)
				for i in mat.get_shader_parameter("wave_count"):
					h += a[i].z*cos(b[i].x*point.dot(Vector2(a[i].x,-a[i].y))-b[i].y*t+b[i].z)
				ends += h
				error = maxf(error,absf(h-lab.ship.wave_surface_heights(PackedVector2Array([point]))[0]))
			var middle: float = lab.ship.wave_surface_heights(PackedVector2Array([q+Vector2(0.5,0.5)]))[0]
			max_midpoint = maxf(max_midpoint,absf(ends*0.5-middle))
	return error

func mean_square(values: PackedFloat32Array) -> float:
	var total := 0.0
	for h in values:
		total += h*h
	return total/values.size()

func benchmark() -> void:
	print("SYSTEM ",OS.get_name()," ",OS.get_version()," ",OS.get_processor_name()," ",RenderingServer.get_video_adapter_name()," ",get_viewport().size)
	for mode in [1,0]:
		lab.mode.select(mode)
		lab.restart()
		for warmup in 225:
			lab.ship.advance_ticks(8)
			lab.sync_view(1.0/15)
		var timings: Array[float] = []
		for i in 82:
			var start := Time.get_ticks_usec()
			lab.ship.advance_ticks(2)
			lab.sync_view(1.0/60)
			await get_tree().process_frame
			if i>=22:
				timings.append((Time.get_ticks_usec()-start)*0.001)
		timings.sort()
		print("BENCH ",lab.mode.text," n=60 median_ms=",(timings[29]+timings[30])*0.5," p95_ms=",timings[56])
		await capture("benchmark"+str(mode))
