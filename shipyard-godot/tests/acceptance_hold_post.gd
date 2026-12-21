extends "res://tests/acceptance_cargo_breach.gd"

## Реальный редактор и свободный рейс. Все проверки используют геометрию
## до отсечения бортом. В Godot локальная Z соответствует минус Y судна.
func prepare_design(editor) -> void:
	var bench = editor.bench
	var old: int = bench.data.blocks.size()
	bench._select_type(bench.TYPES.keys().find("pillar"))
	bench.palette.color = Color("727e87")
	bench._place(Vector3i(475,-670,486),Vector3i(50,50,270))
	check(bench.data.blocks.size()==old+1 and bench.data.blocks.back().kind=="pillar","Пиллерс с верфи")

func run_case() -> void:
	ship.advance_ticks(120)
	trial._process(0.)
	trial._set_weather(18.,90.,42)
	camera.make_current()
	camera.position=Vector3(6.78,7.35,6.52)
	camera.fov=51.
	var frame:=0
	var filming:=not directory.is_empty()
	var save := ""
	for tick in range(240,721,8):
		ship.advance_ticks(tick-ship.tick())
		if not filming and (tick-240)%40!=0:
			continue
		trial._process(0.)
		camera.look_at(trial.hull.to_global(Vector3(5.,4.89,6.42)),Vector3.UP)
		trial.inside.refresh(true)
		if tick>240 and (tick-240)%40==0:
			measure(tick)
			if tick==400 and not filming:
				save=ship.trial_save()
		if filming:
			await get_tree().process_frame
			await RenderingServer.frame_post_draw
			var img=get_viewport().get_texture().get_image()
			check(img.save_png(directory.path_join("post-%03d.png"%frame))==OK,"Кадр %d"%tick)
			frame+=1
	if not filming:
		var expected: String=ship.state_hash()
		check(not save.is_empty() and ship.load_trial(save),"Загрузка рейса с пиллерсом")
		ship.advance_ticks(320)
		check(ship.state_hash()==expected,"Тот же поток после загрузки")
		var replay: Dictionary=JSON.parse_string(ship.replay_verify())
		check(replay.ok and replay.ticks_compared==720,"Повтор с пиллерсом")
		var legacy := OS.get_environment("POST_LEGACY")
		if not legacy.is_empty():
			check(ship.load_trial(FileAccess.get_file_as_string(legacy)) and ship.state_hash()=="4fb14bb8c0e8cb58","Рейс 9be360c на шаге 720")
	get_tree().quit(0 if ok else 1)

func measure(tick: int) -> void:
	var a: Array = trial.inside.mesh.surface_get_arrays(0)
	var p: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array = a[Mesh.ARRAY_TEX_UV]
	# Группировка по центрам треугольников даёт оценку в зонах.
	# Дополнительно проверяем, что вся поверхность обходит опору.
	var crosses:=false
	var pooled:=[0.,0.,0.,0.]
	var total:=0.
	for k in range(0,p.size(),3):
		if uv[k].y!=1.25:
			continue
		if maxf(p[k].x,maxf(p[k+1].x,p[k+2].x))>4.75001 and minf(p[k].x,minf(p[k+1].x,p[k+2].x))<5.24999:
			if maxf(p[k].z,maxf(p[k+1].z,p[k+2].z))>6.20001 and minf(p[k].z,minf(p[k+1].z,p[k+2].z))<6.69999:
				crosses=true
		var m:=(p[k]+p[k+1]+p[k+2])/3.
		var v:=absf((p[k+1]-p[k]).cross(p[k+2]-p[k]).y)*(uv[k].x+uv[k+1].x+uv[k+2].x)/6.
		total+=v
		if m.z>6.2 and m.z<6.7 and absf(m.x-5.)<1.:
			pooled[0 if absf(m.x-5.)<0.25 else (1 if m.x<5. else 2)]+=v*1000.
		if m.z<6.2 and m.z>5.5 and absf(m.x-5.)<0.25:
			pooled[3]+=v*1000.
	print("POST ",tick," ",pooled," total ",total*1000.)
	check(absf(total-ship.flood_volume_m3())<0.000001,"Баланс геометрии")
	check(not crosses and pooled[0]==0.,"В основании опоры сухо")
	if tick==360:
		check(minf(pooled[1],pooled[2])>1. and pooled[3]<0.01,"Два потока по сторонам и сухая тень за опорой")
	if tick==600:
		check(pooled[3]>0.1,"Вода за опорой")
