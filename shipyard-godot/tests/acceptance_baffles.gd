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
	check(not lab.contact.row.visible and lab.contact.peak_n==0.,"Сброс показаний нагрузки")

func run() -> void:
	if DisplayServer.get_name()=="headless":
		get_window().size = Vector2i(1152,648)
	add_child(lab)
	lab.set_process(false)
	start(Trial.Layout.ACCIDENT)
	await get_tree().process_frame
	await get_tree().process_frame
	for c in [lab.gates,lab.window_button,lab.flow,lab.reading,lab.speed,lab.follow]:
		check(get_viewport().get_visible_rect().encloses(c.get_global_rect()),"Видимость "+c.text)
	lab.speed.pressed.emit()
	lab._process(0.1)
	check(ship.tick()==Trial.SETTLE+48,"Ускорение сохраняет фиксированный шаг")
	lab.speed.pressed.emit()
	lab.pause.pressed.emit()
	var state: String = ship.state_hash()
	lab.follow.button_pressed = true
	check(lab.camera.global_basis.y.dot(ship.global_basis.y)>0.99999,"Поворот вида вместе с корпусом")
	lab.follow.button_pressed = false
	check(state==ship.state_hash(),"Выбор камеры не меняет расчёт")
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
	var old := OS.get_environment("BEFORE_TURNING")
	if not old.is_empty():
		check(ship.load_trial(FileAccess.get_file_as_string(old)),"Загрузка аварии 5e0b6ab")
		check(ship.state_hash()=="5e370cfa668d5a68","Хеш исходного состояния на 87 с")
		ship.advance_ticks(840)
		check(ship.state_hash()=="6c7dea2e274b4e26","Продолжение прежней записи до 94 с")
	var prior := OS.get_environment("BEFORE_CONTACT")
	if not prior.is_empty():
		check(ship.load_trial(FileAccess.get_file_as_string(prior)),"Загрузка аварии 9ca8631")
		check(ship.state_hash()=="ba451ce12e26c48a","Импульсы на 87 с до изменения контакта")
		ship.advance_ticks(840)
		check(ship.state_hash()=="f94f5d31bb55f09a" and ship.turning_contacts().is_empty(),"Движение по прежней модели до 94 с")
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
	var tilted_save := ""
	var peak_moment := 0.
	var ceiling_n := 0.
	var wall_n := 0.
	var wet_ceiling := false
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
		if duration==94:
			if tick>=87*HZ:
				var contacts: PackedFloat64Array = ship.turning_contacts()
				for j in range(0,contacts.size(),8):
					var face := int(contacts[j+1])
					var f := contacts[j+7]
					check(is_finite(f) and absf(contacts[j+5]*contacts[j+6]-f)<1e-6,"Площадь × давление = сила")
					if face==5:
						check(absf(contacts[j+4]-3.)<0.00001,"Центр контакта на подволоке")
						ceiling_n = maxf(ceiling_n,f)
					if face in [2,3] and absf(absf(contacts[j+3])-1.)<0.00001:
						wall_n = maxf(wall_n,f)
			if tick==87*HZ:
				tilted_save = ship.trial_save()
				# Необязательный вход для проверки чувствительности к шагу в Rust.
				var path := OS.get_environment("ROLLOVER_SNAPSHOT")
				if not path.is_empty():
					var file := FileAccess.open(path,FileAccess.WRITE)
					check(file!=null,"Создание снимка переворота")
					if file!=null:
						file.store_string(tilted_save)
						file.close()
			if tick>=88*HZ and tick<=93*HZ:
				peak_moment = maxf(peak_moment,absf(d[5]))
			if tick in [87*HZ,91*HZ+41,92*HZ,94*HZ]:
				verify_turned_mesh(d)
			if tick==94*HZ:
				wet_ceiling = d[6]>1.7 and q<0.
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
		check(peak_moment>100. and wet_ceiling,"Движение воды при перевороте и сток из окна")
		print("CONTACT peak ",lab.contact.peak_n," at ",lab.contact.peak_time," face ",lab.contact.peak_face," wall ",wall_n," ceiling ",ceiling_n," moment ",peak_moment)
		check(ceiling_n>1000. and wall_n>100. and peak_moment<15000.,"Набег на подволок и переборку без выброса момента")
		check(lab.contact.row.visible and absf(lab.contact.peak_n-ceiling_n)<0.001,"Пик по всем шагам совпал с показанием в разрезе")
		var hash_at_end: String = ship.state_hash()
		lab.contact.toggle.button_pressed = false
		lab.refresh()
		check(not lab.contact.readout.visible and ship.state_hash()==hash_at_end,"Скрытие нагрузок не меняет физику")
		lab.contact.toggle.button_pressed = true
		check(ship.load_trial(tilted_save),"Загрузка после касания подволока")
		lab.contact.reset()
		lab.speed.pressed.emit()
		for _frame in 17:
			lab._process(0.1)
		lab._process(0.05)
		lab.speed.pressed.emit()
		check(ship.state_hash()==hash_at_end,"После загрузки на 87 с совпали вода, импульс и крен")
		check(absf(lab.contact.peak_n-ceiling_n)<0.001 and lab.contact.peak_time>91.,"При ×4 сохранился пик между кадрами")
		check(ship.load_trial(snapshot),"Загрузка в ходе аварии")
		ship.advance_ticks((duration-60)*HZ)
		check(ship.state_hash()==hash_at_end,"После загрузки крен и вода совпадают")
	var replay: Dictionary = JSON.parse_string(ship.replay_verify())
	check(replay.ok and replay.ticks_compared==duration*HZ+Trial.SETTLE,"Покадровый повтор аварии")

# Из замкнутой границы воды восстанавливаем объём и первый момент.
# Мост меняет порядок обхода на принятый в Godot, поэтому знак обратный.
func verify_turned_mesh(d: PackedFloat64Array) -> void:
	var state: String = ship.state_hash()
	var mesh: ArrayMesh = ship.flood_mesh()
	var arrays := mesh.surface_get_arrays(0)
	var pos: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var volume := 0.
	var y := 0.
	var z := 0.
	var visible := false
	for i in range(0,pos.size(),3):
		if uv[i].y>1.5:
			continue
		var a := pos[i]
		var b := pos[i+1]
		var c := pos[i+2]
		var dv := -a.dot(b.cross(c))/6.
		volume += dv
		y -= (a.z+b.z+c.z)*dv/4.
		z += (a.y+b.y+c.y)*dv/4.
		if uv[i].y==1.5:
			visible = true
			for j in 3:
				var p := pos[i+j]
				check(absf(p.x)<=2.001 and absf(p.z)<=3.001 and p.y>=-0.001 and p.y<=3.001,"Граница трюма")
	check(visible and volume>0. and absf(volume-d[1]-d[2])<0.00005,"Объём по мешу при большом крене")
	check(absf(y/volume-d[3])<0.00001 and absf(z/volume-d[6])<0.00001,"Центр видимой воды совпал с расчётом")
	check(state==ship.state_hash(),"Осмотр не меняет импульс воды")
	print("TURN ",absf(rad_to_deg(d[0]))," z ",d[6]," volume ",volume," error ",absf(volume-d[1]-d[2])," torque ",d[5])
