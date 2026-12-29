extends Node3D
## Испытание из меню. Управляем только штатными кнопками и считаем фактические расходы.
const Trial := preload("res://scripts/wide_hold_trial.gd")
const HZ := 120
var lab = preload("res://scenes/wide_hold.tscn").instantiate()
var ship = lab.ship
var ok := true

func check(condition: bool, label: String) -> void:
	if not condition:
		ok = false
		push_error(label)

func _ready() -> void:
	run.call_deferred()

func start(layout: int) -> void:
	lab.cases.select(layout)
	lab.cases.item_selected.emit(layout)
	check(lab.running and lab.room.ports.visible and lab.gates.visible,"Запуск опыта")
	check(lab.room.upper.visible==(layout!=Trial.Layout.LOW),"Высота переборки")
	check(lab.room.frame.visible==(layout==Trial.Layout.ACCIDENT),"Бортовое окно")
	check(not lab.room.shutters.visible and not lab.gates.disabled,"Вырезы открыты")

func run() -> void:
	if DisplayServer.get_name()=="headless":
		get_window().size = Vector2i(1152,648)
	add_child(lab)
	lab.set_process(false)
	start(Trial.Layout.ACCIDENT)
	await get_tree().process_frame
	await get_tree().process_frame
	for c in [lab.gates,lab.window_button,lab.flow,lab.reading,lab.speed]:
		check(get_viewport().get_visible_rect().encloses(c.get_global_rect()),"Видимость "+c.text)
	lab.speed.pressed.emit()
	lab._process(0.1)
	check(ship.tick()==Trial.SETTLE+48,"Ускорение сохраняет фиксированный шаг")
	lab.speed.pressed.emit()
	lab.pause.pressed.emit()
	var state: String = ship.state_hash()
	lab.view.pressed.emit()
	lab.gates.pressed.emit()
	lab._process(0.1)
	check(ship.tick()==Trial.SETTLE+48 and lab.gates.disabled and not lab.room.shutters.visible,"На паузе створки ожидают приказ")
	lab.view.pressed.emit()
	lab.pause.pressed.emit()
	lab.advance(1)
	lab.refresh()
	check(lab.room.shutters.visible and ship.state_hash()!=state,"Заслонки закрылись")
	lab.gates.pressed.emit()
	lab.advance(1)
	lab.refresh()
	check(not lab.room.shutters.visible and ship.opening_sample(5)[1]>0.,"Повторное открытие обеих переборок")
	transfer(Trial.Layout.PORTS,false)
	transfer(Trial.Layout.LOW,false)
	transfer(Trial.Layout.LOW,true)
	accident(false)
	accident(true)
	accident(false,6)
	accident(false,36)
	crest_geometry()
	print("BAFFLES PASS ",ok)
	get_tree().quit(0 if ok else 1)

func crest_geometry() -> void:
	lab.period.select(0)
	start(Trial.Layout.LOW)
	lab.gates.pressed.emit()
	lab.advance(4659)
	var state: String = ship.state_hash()
	var q: float = lab._through(6,Trial.STRIPS)
	var mesh: ArrayMesh = ship.flood_mesh()
	var arrays := mesh.surface_get_arrays(0)
	var pos: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var width := [0.,0.]
	var jets := 0
	for i in range(0,pos.size(),3):
		if uv[i].y>=9.5 and uv[i].y<13.5:
			jets += 1
		if uv[i].y!=18.:
			continue
		for j in 3:
			var a := i+j
			var b := i+(j+1)%3
			if uv[a].x==0. and uv[b].x==0.:
				width[int(pos[a].z<0.)] += absf(pos[a].x-pos[b].x)
	print("CREST ",width," q ",q," jets ",jets)
	check(q>0.02 and jets==0,"Сплошной перелив без отдельных круглых струй")
	for length in width:
		check(absf(length-Trial.LENGTH)<0.00001,"Непрерывная мокрая кромка длиной 4 м")
	check(state==ship.state_hash(),"Меш не изменил состояние опыта")

func transfer(layout: int, close: bool) -> void:
	start(layout)
	if close:
		lab.gates.pressed.emit()
	var low := layout==Trial.Layout.LOW
	var expected := [3.2,3.2,3.2]
	var peak := [0.,0.]
	var trough := [0.,0.]
	var error := 0.
	for i in 40*HZ:
		lab.advance(1)
		for j in 2:
			var holes: float = lab._through(j*3,3)
			var top: float = lab._through(6+j*Trial.STRIPS,Trial.STRIPS) if low else 0.
			expected[j] -= (holes+top)/HZ
			expected[j+1] += (holes+top)/HZ
			if j==0:
				peak[0] = maxf(peak[0],holes)
				trough[0] = minf(trough[0],holes)
				peak[1] = maxf(peak[1],top)
				trough[1] = minf(trough[1],top)
		if i%HZ==HZ-1:
			var report: Dictionary = JSON.parse_string(ship.flooding_report())
			for j in 3:
				error = maxf(error,absf(report.compartments[j].water_m3-expected[j]))
	print("FLOW ",layout," closed ",close," max ",peak," min ",trough," error ",error)
	check(error<1e-9 and absf(ship.flood_volume_m3()-9.6)<1e-9,"Баланс каждого из трёх помещений")
	if close:
		check(peak[0]==0. and trough[0]==0.,"Закрытые вырезы")
	else:
		check(peak[0]>0.01 and trough[0]<-0.01,"Двусторонний поток у настила")
	if low:
		check(peak[1]>0.001 and trough[1]<-0.001,"Перелив через кромку в обе стороны")

func accident(close_gates: bool, delay_s := -1) -> void:
	start(Trial.Layout.ACCIDENT)
	if close_gates:
		lab.gates.pressed.emit()
	var close_window := delay_s>=0
	var first := -1
	var water := 9.6
	var error := 0.
	var peak := 0.
	var snapshot := ""
	var before_closing := -1.
	var t60 := -1.
	var duration := 112 if delay_s==36 else (140 if close_window or close_gates else 94)
	var retained_error := 0.
	for tick in range(1,duration*HZ+1):
		if close_window and first>0 and tick==first+delay_s*HZ+1:
			before_closing = ship.flood_volume_m3()
			lab.window_button.pressed.emit()
		lab.advance(1)
		var d: PackedFloat64Array = ship.transverse_water()
		var q: float = ship.opening_sample(Trial.WINDOW)[0]
		var balance: PackedFloat64Array = ship.flood_balance()
		water += q/HZ
		if before_closing>0.:
			retained_error=maxf(retained_error,absf(before_closing-d[1]-d[2]))
		error = maxf(error,absf(water-d[1]-d[2]))
		error = maxf(error,absf(balance[5]))
		peak = maxf(peak,absf(rad_to_deg(d[0])))
		if t60<0. and peak>=60.:
			t60 = tick/120.
		if q>1e-5 and first<0:
			first = tick
		if tick%1200==0:
			print("TIME ",tick/HZ," roll ",rad_to_deg(d[0])," water ",water," q ",q)
		if tick==60*HZ and duration==94:
			snapshot = ship.trial_save()
	lab.refresh()
	print("ACCIDENT gates ",close_gates," delay ",delay_s," first ",first/120.," t60 ",t60,
		" t90 ",lab.capsize_time," peak ",peak," water ",water," error ",error," retained ",retained_error)
	check(error<1e-8,"Баланс с морем и между бортами")
	check(is_finite(peak) and is_finite(water),"Конечные угол крена и объём")
	if close_gates:
		check(first<0 and peak<5. and absf(water-9.6)<1e-9,"Без поперечного обмена окно сухое")
	elif close_window:
		check(before_closing>9.6 and retained_error<1e-9 and lab.room.cover.visible,"После закрытия вода остаётся")
		if delay_s==36:
			check(first/120.+delay_s<t60 and t60<lab.capsize_time,"Позднее закрытие не остановило опрокидывание")
		else:
			check(peak>10. and peak<40. and lab.capsize_time<0.,"Авария остановлена с остаточным креном")
	else:
		check(first>0 and first/120.<t60 and t60<lab.capsize_time and peak>110.,"Вода вошла до опрокидывания")
		var hash_at_end: String = ship.state_hash()
		check(ship.load_trial(snapshot),"Загрузка в ходе аварии")
		ship.advance_ticks((duration-60)*HZ)
		check(ship.state_hash()==hash_at_end,"После загрузки крен и вода совпадают")
	var replay: Dictionary = JSON.parse_string(ship.replay_verify())
	check(replay.ok and replay.ticks_compared==duration*HZ+Trial.SETTLE,"Покадровый повтор аварии")
