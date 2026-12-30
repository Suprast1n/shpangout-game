extends "res://tests/acceptance_cargo_breach.gd"
## Камера внутри настоящего рейса. Режим bench не читает пиксели с GPU.
var mode := OS.get_environment("HOLD_VIEW")
var max_error := 0.0
var dynamic := false
var max_depth := 0.0
var frame_index := 0

func aim(x: float, distance: float) -> void:
	camera.position = Vector3(x+0.65*distance,4.86+0.62*distance,7.93-0.75*distance)
	camera.look_at(trial.hull.to_global(Vector3(x,4.87,7.87)),Vector3.UP)
	camera.fov = 52.0

func run_case() -> void:
	var tree := get_tree()
	camera.make_current()
	for node in trial.get_children():
		if node is CanvasLayer or node is Control:
			node.hide()
	ship.advance_ticks(120)
	trial._process(0.0)
	check(ship.flood_volume_m3()==0.0,"Сухой настил")
	aim(5.,1.)
	if mode=="bench":
		await benchmark()
	else:
		await record()
	tree.quit(0 if ok else 1)

func benchmark() -> void:
	trial._set_weather(18.,90.,42)
	ship.advance_ticks(112)
	aim(5.,2.4)
	var times := []
	await RenderingServer.frame_post_draw
	for i in 60:
		var start := Time.get_ticks_usec()
		ship.advance_ticks(4)
		trial.inside.refresh(true)
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		if i>=12:
			times.append((Time.get_ticks_usec()-start)*0.001)
	print("TIMES ",times)
	times.sort()
	print("BENCH ",RenderingServer.get_current_rendering_method()," ",get_viewport().size,
		" p50 ",(times[23]+times[24])*0.5," p95 ",times[45],
		" mean ",times.reduce(func(a,b):return a+b,0.)/times.size()," hash ",ship.state_hash())

func record() -> void:
	var filming := not directory.is_empty()
	await capture(240,5.,1.0)
	trial._set_weather(18.,90.,42)
	if mode=="long":
		for tick in range(5220,5501,10):
			await capture(tick,5.0,2.4)
		check(ship.flood_volume_m3()>0.45,"Продолжительный приток")
	else:
		if filming:
			for tick in range(245,356,5):
				await capture(tick,5.,1.0)
			for tick in range(375,586,7):
				await capture(tick,5.0,2.4)
		else:
			await capture(255,5.,1.)
			await capture(465,5.0,2.4)
		# На шаге 1215 вода уже вытекает обратно (ADR-0072). Даже без
		# записи ролика показываем фронт второй волны, который оставляет рябь.
		var impact := false
		for tick in range(1070,1215,5 if filming else 30):
			await capture(tick,5.,1.)
			var hit: Vector4 = ship.flood_impacts_at(trial.inside.breaches.projections)[0]
			impact = impact or (hit.w>0. and not trial.inside.hold.echoes.is_empty())
		check(impact,"Вторая струя оставила рябь до заделки")
		await capture(1215,5.,1.)
		check(ship.opening_sample(opening)[0]<0.,"На спаде второй волны поток направлен наружу")
		var volume: float = ship.flood_volume_m3()
		check(ship.order_patch(opening,0.,0.),"Заделка без ожидания")
		await capture(1217,5.,1.)
		check(ship.opening_sample(opening)[0]==0. and ship.flood_impacts()[0].w==0.0 and not trial.inside.hold.echoes.is_empty(),"Пластырь прекратил поток, рябь ещё видна")
		if filming:
			for tick in range(1224,1621,9):
				await capture(tick,5.,1.0+0.22*smoothstep(1300.,1560.,tick))
		await capture(1625,5.,1.22)
		check(trial.inside.hold.echoes.is_empty() and absf(ship.flood_volume_m3()-volume)<1e-7,"Рябь затухла, объём сохранён")
		ship.advance_ticks(2040-ship.tick())
	print("HOLD VIEW ",ship.state_hash()," max_dy ",max_error," max_depth ",max_depth)
	check(dynamic and max_depth>0.0 and max_error<0.00002,"Динамическое зеркало и горизонт в покое")

func capture(tick: int, x: float, distance: float) -> void:
	if tick>ship.tick():
		ship.advance_ticks(tick-ship.tick())
	aim(x,distance)
	var before: String = ship.state_hash()
	trial._process(0.)
	trial.inside.refresh(true)
	if trial.inside.mesh:
		var a: Array = trial.inside.mesh.surface_get_arrays(0)
		var points: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
		var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV]
		for k in range(0,points.size(),3):
			if uv[k].y not in [1.0,1.125,1.25] or absf(points[k].y-uv[k].x-4.86)>0.0001:
				continue
			dynamic = dynamic or uv[k].y==1.25
			var h: float = trial.hull.to_global(points[k]).y
			for i in range(k,k+3):
				# Проверяем горизонт только для покоя. Динамический слой имеет уклон.
				if uv[k].y==1.0:
					max_error = maxf(max_error,absf(trial.hull.to_global(points[i]).y-h))
				max_depth = maxf(max_depth,uv[i].x)
		if tick==465:
			check_low_side(points,uv)
	elif tick==465:
		check(false,"Нет поверхности в трюме при крене")
	if before!=ship.state_hash():
		check(false,"Отрисовка изменила состояние")
	if not directory.is_empty():
		await get_tree().process_frame
		await RenderingServer.frame_post_draw
		var frame := get_viewport().get_texture().get_image()
		if frame.save_png(directory.path_join("hold-%03d.png"%frame_index))!=OK:
			check(false,"Запись кадра")
	print("HOLD FRAME ",frame_index," ",tick," ",ship.flood_volume_m3()," ",rad_to_deg(ship.rotation.x))
	frame_index+=1

## Независимо интегрируем видимую толщину над проекцией каждого треугольника.
## Сравнение с отчётом Rust до обрезки обшивкой, допуск 0,001 л.
func check_low_side(points: PackedVector3Array, uv: PackedVector2Array) -> void:
	var source := 0.0
	var total := 0.0
	var peak := 0.0
	var dry_side := 0.0
	for k in range(0,points.size(),3):
		if uv[k].y not in [1.0,1.125,1.25] or absf(points[k].y-uv[k].x-4.86)>0.0001:
			continue
		var p := points[k]
		var q := points[k+1]
		var r := points[k+2]
		var center := (p+q+r)/3.0
		var area := absf((q-p).cross(r-p).y)*0.5
		var v := area*(uv[k].x+uv[k+1].x+uv[k+2].x)/3.0
		total+=v
		if center.z<0.0:
			dry_side += v
		if center.x>0.0 and center.x<10.0 and center.z>6.0:
			source+=v
		peak = maxf(peak,maxf(uv[k].x,maxf(uv[k+1].x,uv[k+2].x)))
	var report: Dictionary = JSON.parse_string(ship.flooding_report())
	var expected: float = report.compartments[382].water_m3
	print("HOLD SOURCE ",source," Rust ",expected," TOTAL ",total," Rust ",ship.flood_volume_m3())
	check(expected>0.005 and absf(source-expected)<0.000001,"Объём №383")
	check(absf(total-ship.flood_volume_m3())<0.000001,"Объём всего слоя до маски обшивки")
	print("HOLD LOW ",peak," other ",dry_side)
	check(dry_side<0.000001 and peak>0.0,"Вода скопилась у низкого борта")
