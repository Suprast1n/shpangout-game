extends Node3D
var lab=preload("res://scenes/stair_lab.tscn").instantiate()
var directory:=OS.get_environment("WATER_FRAMES")
var ok:=true
var frame:=0
var legacy:=OS.get_environment("STAIR_BASE")=="1"

func _ready() -> void:
	run.call_deferred()

func check(good: bool, label: String) -> void:
	if not good:
		ok=false
		push_error(label)

func capture() -> void:
	if directory.is_empty():
		return
	lab.refresh()
	await RenderingServer.frame_post_draw
	var img=get_viewport().get_texture().get_image()
	check(img.save_png(directory.path_join("step-%03d.png"%frame))==OK,"Снимок")
	frame+=1

func run() -> void:
	add_child(lab)
	lab.set_process(false)
	lab.controls.hide()
	var ship=lab.ship
	if lab.gate<0:
		get_tree().quit(1)
		return
	var initial:=lab.volumes() as Array
	check(absf(initial[0]-1024.)<0.0001 and initial[1]==0. and initial[2]==0.,"Водонепроницаемая дверь")
	await capture()
	lab.toggle.pressed.emit()
	var snapshot:=""
	var first:=PackedInt32Array()
	first.resize(9)
	var residual:=0.
	var sheets:=0
	var peak_air:=0.
	var peak_hit:=0.
	var wall_peaks := PackedFloat64Array([0., 0., 0.])
	var record_walls: bool = ship.has_method("wall_loads_n")
	var first_air:=0
	var first_hit:=0
	var reaction:=0.
	var low:=0.
	var high:=0.
	for tick in range(1,721):
		if tick>1:
			ship.advance_ticks(1)
		var bal:PackedFloat64Array=ship.flood_balance()
		residual=maxf(residual,absf(bal[5]))
		var sample:PackedFloat64Array=lab.flight_sample()
		if first_air==0 and sample[0]>1e-10:
			first_air=tick
		if first_hit==0 and sample[1]>1e-7:
			first_hit=tick
		peak_air=maxf(peak_air,sample[0])
		peak_hit=maxf(peak_hit,sample[1])
		if record_walls:
			var loads: PackedFloat64Array = ship.wall_loads_n()
			for i in 3:
				check(is_finite(loads[i]) and loads[i] >= 0., "Нагрузка на преграды")
				wall_peaks[i] = maxf(wall_peaks[i], loads[i])
			if OS.get_environment("STAIR_TRACE") == "1":
				print("WALL ", tick, " ", loads[0], " ", loads[1], " ", loads[2])
		low=minf(low,sample[2])
		high=maxf(high,sample[2])
		reaction+=sample[2]/120.
		if tick%8==0:
			if OS.get_environment("STAIR_TRACE")=="1":
				print("TRACE ",tick," ",lab.volumes()[2]," ",sample[0]*1000.," ",sample[1]," ",sample[2])
			await capture()
		if tick==300:
			snapshot=ship.trial_save()
		if tick in [60,120,240,360,720]:
			print("STAIR ",tick," ",lab.volumes()," air_l ",sample[0]*1000.," impact_N ",sample[1]," net_N ",sample[2])
			check(absf(lab.volumes()[3]-1024.)<1e-6,"Вода на настиле и в воздухе")
		if tick==240:
			var before:String=ship.state_hash()
			var mesh=ship.flood_mesh()
			var uv:PackedVector2Array=mesh.surface_get_arrays(0)[Mesh.ARRAY_TEX_UV]
			for point in uv:
				if point.y>=18.:
					sheets+=1
			check(ship.state_hash()==before,"Чтение меша изменило физику")
		if not legacy and first[8]==0:
			var data:Dictionary=JSON.parse_string(ship.flooding_report())
			var v:=PackedFloat64Array()
			v.resize(9)
			for i in data.compartments.size():
				var p:Vector3=lab.boxes[2*i]
				var q:Vector3=lab.boxes[2*i+1]
				if p.x>=1.199 or p.z>0.79 or q.z< -0.79:
					continue
				var index:=8 if q.x<=-1.199 else 8-roundi(p.y/0.18)
				v[index]+=data.compartments[i].water_m3
			for i in 9:
				if first[i]==0 and v[i]>=0.002:
					first[i]=tick
	var expected:String=ship.state_hash()
	if record_walls and not legacy:
		print("STAIR wall peaks N ", wall_peaks)
		check(wall_peaks[0] > 0. and wall_peaks[2] > 0., "Удар о стены и разгрузка")
		lab.controls.show()
		lab.refresh()
		check(lab.report.text.contains("Набег на стены") and ship.state_hash() == expected, "Отчёт о нагрузках без изменения рейса")
		lab.controls.hide()
	print("STAIR first ",first," sheets ",sheets," residual ",residual," hash ",expected)
	var export_path:=OS.get_environment("STAIR_EXPORT")
	if not export_path.is_empty():
		var file:=FileAccess.open(export_path,FileAccess.WRITE)
		file.store_string(ship.trial_save())
		file.close()
	if not legacy:
		print("FLIGHT start ",first_air," impact ",first_hit," peak_l ",peak_air*1000.," peak_N ",peak_hit," reaction ",low,"..",high," impulse ",reaction)
		check(first_air>0 and first_hit>first_air and first[8]>first_hit,"Время свободного падения")
		check(peak_air>0.001 and peak_hit>0. and low<0. and high>0.,"Разгрузка и удар")
		for i in 9:
			check(first[i]>(first[i-1] if i>0 else 0),"Порядок ступеней %d"%i)
		check(sheets>0,"Перелив на кромках")
		check(absf(ship.flood_volume_m3()-1.024)<1e-8 and residual<1e-9,"Баланс")
		check(ship.load_trial(snapshot),"Загрузка опыта")
		ship.advance_ticks(420)
		check(ship.state_hash()==expected,"Продолжение опыта")
		var replay:Dictionary=JSON.parse_string(ship.replay_verify())
		check(replay.ok and replay.ticks_compared==840,"Повтор")
		lab.reset()
		lab.set_gate(true)
		ship.advance_ticks(119)
		lab.set_gate(false)
		var shut:float=lab.volumes()[0]
		ship.advance_ticks(360)
		var v:Array=lab.volumes()
		check(absf(v[0]-shut)<0.00001 and v[2]>100.,"Поток на марше после закрытия")
		print("STAIR closed ",shut," ",v)
		lab.pause.pressed.emit()
		check(not lab.running and lab.door.visible,"Пауза и закрытая дверь")
		var pos:Vector3=lab.camera.position
		lab._switch_view()
		check(pos!=lab.camera.position,"Смена ракурса")
		var prior_walls := OS.get_environment("STAIR_BEFORE_REFLECTION")
		if not prior_walls.is_empty():
			check(ship.load_trial(FileAccess.get_file_as_string(prior_walls)), "Загрузка 5f94ad8")
			var prior_replay: Dictionary = JSON.parse_string(ship.replay_verify())
			check(prior_replay.ok and prior_replay.ticks_compared == 840 and ship.state_hash() == "33c02bd7894b523a", "Повтор до отражения от стен")
		var old:=OS.get_environment("STAIR_PREVIOUS")
		if not old.is_empty():
			check(ship.load_trial(FileAccess.get_file_as_string(old)),"Загрузка aadad12")
			check(ship.state_hash()=="becf2e285623f8a4","Состояние aadad12")
			var old_replay:Dictionary=JSON.parse_string(ship.replay_verify())
			check(old_replay.ok and old_replay.ticks_compared==840,"Повтор aadad12")
			print("STAIR previous ",ship.state_hash())
		var prior:=OS.get_environment("STAIR_LEGACY")
		if not prior.is_empty():
			check(ship.load_trial(FileAccess.get_file_as_string(prior)),"Рейс прежней версии")
			print("STAIR legacy ",ship.state_hash())
			check(ship.state_hash()=="3527afec67c146cc","Состояние 9f71dbf")
			var history:Dictionary=JSON.parse_string(ship.replay_verify())
			check(history.ok and history.ticks_compared==840,"Повтор прежней версии")
	print("STAIR PASS ",ok)
	get_tree().quit(0 if ok else 1)
