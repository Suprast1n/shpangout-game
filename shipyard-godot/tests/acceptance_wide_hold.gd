extends Node3D
## Один корпус, одинаковая масса и положение груза. Меняется только свобода перелива.
const Trial := preload("res://scripts/wide_hold_trial.gd")
var lab = preload("res://scenes/wide_hold.tscn").instantiate()
var ok := true

func check(value: bool, label: String) -> void:
	if not value:
		ok = false
		push_error(label)

func _ready() -> void:
	run.call_deferred()

func run() -> void:
	# В режиме --headless по умолчанию окно всего 64 × 64.
	if DisplayServer.get_name()=="headless":
		get_window().size = Vector2i(1152,648)
	add_child(lab)
	lab.set_process(false)
	await get_tree().process_frame
	await get_tree().process_frame
	var bounds := get_viewport().get_visible_rect()
	check(bounds.encloses(lab.reading.get_global_rect()) and lab.reading.size.y>0. and
		lab.reading.global_position.y>bounds.size.y/2., "Показания у нижнего края экрана")
	var ship = lab.ship
	if not ship.has_flooding():
		push_error(ship.last_error())
		get_tree().quit(1)
		return
	var initial: String = ship.state_hash()
	check(not ship.set_beam_wave(0.,0.2) and not ship.set_beam_wave(5.,-1.), "Недопустимая волна")
	lab.pause.pressed.emit()
	lab.view.pressed.emit()
	lab._process(0.1)
	check(not lab.running and lab.close_up and initial == ship.state_hash(), "Камера на паузе")
	lab.view.pressed.emit()
	var peaks := []
	for mode in [Trial.Layout.FREE, Trial.Layout.DIVIDED, Trial.Layout.FULL]:
		lab.cases.select(mode)
		lab.cases.item_selected.emit(mode)
		check(lab.room.lid.visible == (mode==Trial.Layout.FULL) and lab.room.divisions.visible == (mode==Trial.Layout.DIVIDED), "Геометрия трюма")
		var result := measure(ship,mode)
		peaks.append(result)
		if mode==Trial.Layout.FREE:
			lab.calm.pressed.emit()
			check(ship.wave_count()==0, "Остановка внешней волны")
			lab.advance(2400)
			var settled := 0.
			for i in 720:
				ship.advance_ticks(1)
				settled = maxf(settled,absf(ship.transverse_water()[3]))
			print("DECAY ",settled)
			check(settled<result[0]*0.4, "Затухание в штиле")
		heel_test(ship,mode)
	check(peaks[0][0]>0.25 and peaks[0][0]>5.*peaks[1][0], "Переборки ограничивают сдвиг")
	check(peaks[2][0]<1e-10 and peaks[2][1]>0.005, "Полная цистерна движется вместе с корпусом")
	check(peaks[0][1]<peaks[2][1], "При 6,1 с свободная вода ослабляет качку баржи")
	var full_scan := OS.get_environment("WIDE_SCAN")=="1"
	var reference: int = lab.period.selected
	for idx in lab.PERIODS.size():
		var seconds: float = lab.PERIODS[idx]
		if idx==reference or (not full_scan and seconds not in [4.,8.,9.]):
			continue
		var rolls := []
		for mode in [Trial.Layout.FREE, Trial.Layout.DIVIDED, Trial.Layout.FULL]:
			if not full_scan and mode!=Trial.Layout.FREE and (seconds!=8. or mode!=Trial.Layout.FULL):
				continue
			lab.cases.select(mode)
			lab.period.select(idx)
			lab.period.item_selected.emit(idx)
			var data := measure(ship,mode,false)
			if mode==Trial.Layout.FREE:
				check(data[0]<peaks[0][0], "Сдвиг при %.1f с меньше, чем при 6,1 с" % seconds)
			rolls.append(data[1])
		if seconds==8.:
			check(rolls.front()>rolls.back(), "При 8 с свободная вода усиливает качку баржи")
	var previous := OS.get_environment("WIDE_PREVIOUS")
	if not previous.is_empty():
		check(ship.load_trial(FileAccess.get_file_as_string(previous)), "Загрузка 8c1713f")
		var old: Dictionary = JSON.parse_string(ship.replay_verify())
		check(old.ok and old.ticks_compared==840 and ship.state_hash()=="0b27ea9bd093d140","Повтор 8c1713f")
	print("WIDE PASS ",ok)
	get_tree().quit(0 if ok else 1)

func measure(ship, mode: int, verify_replay := true) -> Array:
	var detailed := mode==Trial.Layout.FREE and verify_replay
	var snapshot := ""
	var far := 0.
	var roll := 0.
	var residual := 0.
	var passed := [false,false]
	for i in range(1,4801):
		ship.advance_ticks(1)
		var a: PackedFloat64Array = ship.transverse_water()
		residual = maxf(residual,absf(a[1]+a[2]-9.6))
		if i>2400:
			roll = maxf(roll,absf(a[0]))
			far = maxf(far,absf(a[3]))
		if detailed:
			if i==900:
				snapshot = ship.trial_save()
			if absf(a[3])>0.3:
				var side := int(a[3]>0.)
				if not passed[side]:
					check((a[2]-a[1])*a[3]>0., "Центр и преобладающий борт")
					measure_mesh(ship,side)
					passed[side] = true
	print("WIDE ",mode," period ",lab.period.text," max_y ",far," max_roll ",rad_to_deg(roll)," residual ",residual)
	check(residual<1e-9 and is_finite(roll), "Баланс воды и устойчивость решения")
	if detailed:
		check(passed[0] and passed[1], "Переход между бортами")
		var expected: String = ship.state_hash()
		check(ship.load_trial(snapshot), "Загрузка при качке")
		ship.advance_ticks(3900)
		check(expected == ship.state_hash(), "Продолжение после загрузки")
		var replay: Dictionary = JSON.parse_string(ship.replay_verify())
		check(replay.ok and replay.ticks_compared==5400, "Повтор регулярной волны")
	return [far,roll]

func measure_mesh(ship, side: int) -> void:
	var mesh: ArrayMesh = ship.flood_mesh()
	var arrays := mesh.surface_get_arrays(0)
	var pos: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var volume := 0.
	var gauges := [0.,0.]
	for k in range(0,pos.size(),3):
		if uv[k].y!=1.25:
			continue
		var p := pos[k]
		var q := pos[k+1]
		var r := pos[k+2]
		volume += absf((q-p).cross(r-p).y)*(p.y+q.y+r.y)/6.
		for point in [p,q,r]:
			if absf(point.z)>2.999:
				var j := int(point.z<0.)
				gauges[j] = maxf(gauges[j],point.y)
	print("MESH ",side," levels ",gauges," volume ",volume)
	check(absf(volume-9.6)<0.00002 and gauges[side]>gauges[1-side], "Объём поверхности и высота у борта")

func heel_test(ship, mode: int) -> void:
	# Опыт кренования. В исходной массе сдвигаем 2 т на один метр вправо.
	check(Trial.start(ship,mode),"Спокойная вода")
	ship.shift_cargo(2000.,1.)
	ship.advance_ticks(4800)
	var heel: float = ship.transverse_water()[0]
	var gm := 2000. / (154840.*tan(heel))
	# Аналитический прямоугольный понтон, поправки свободной поверхности 72, 8 и 0 м⁴.
	var draft := 154840./(1025.*20.*6.)
	var kg := (145000.*1.1 + 9840.*0.2)/154840.
	var expected: float = draft/2.+3./draft-kg-[72.,8.,0.][mode]*1025./154840.
	print("GM ",mode," measured ",gm," reference ",expected)
	check(absf(gm-expected)<0.01,"Метацентрическая высота по кренованию")
