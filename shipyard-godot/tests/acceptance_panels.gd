extends Node
## Полный путь через кнопки игрового опыта, два независимых мира и повтор.
const RATE := 120
var lab = preload("res://scenes/panel_lab.tscn").instantiate()
var ok := true

func check(good: bool, label: String) -> void:
	if not good:
		ok = false
		push_error(label)

func _ready() -> void:
	run.call_deferred()

func run() -> void:
	add_child(lab)
	lab.set_process(false)
	var left = lab.ships[0]
	var right = lab.ships[1]
	var first := [0,0]
	var volume := [0.,0.]
	var pumped := [0.,0.]
	var residual := 0.
	var returned := 0
	var snapshot := ""
	var plastic := 0.
	var initial := ""
	for tick in range(1,37*RATE+1):
		if tick==12*RATE+1:
			lab.pump.pressed.emit()
		if tick>1:
			lab.advance(1)
		var a: PackedFloat64Array = left.panel_sample(0)
		var b: PackedFloat64Array = right.panel_sample(0)
		if a.size()!=14 or b.size()!=14:
			check(false,"Нет датчиков в одном из опытов")
			break
		for i in 2:
			var budget: PackedFloat64Array = lab.ships[i].flood_balance()
			var sample := a if i==0 else b
			pumped[i] += budget[3]
			residual = maxf(residual,absf(budget[5]))
			residual = maxf(residual,absf(sample[9]+sample[10]+pumped[i]-19.2))
			volume[i] += b[7+i]/RATE
			if first[i]==0 and b[7+i]>0.:
				first[i] = tick
		residual = maxf(residual,absf(volume[0]+volume[1]-b[10]))
		if a[10]!=0. or a[4]!=0. or a[7]!=0. or a[8]!=0.:
			check(false,"При шаге 60 см нет остаточной деформации и течи")
			break
		if tick==3*RATE:
			snapshot = right.trial_save()
		if tick==12*RATE:
			initial = right.state_hash()
			lab.refresh()
			check(initial==right.state_hash() and lab.plots[1].data==b,"Схема только читает расчёт")
			print("PANEL 12s ",a," ",b," through ",volume)
			check(a[3]>0. and b[4]>0.006 and b[5]>0. and b[6]>0.,"Изгиб, перекос и шов")
			check(first[0]>0 and first[1]>first[0] and volume.min()>0.,"Сначала дверь, затем шов")
			plastic = b[4]
		if b[8]<0. and returned==0:
			returned = tick
		if tick==32*RATE:
			print("PANEL 32s ",b)
			check(a[3]==0. and b[9]<1e-8 and b[8]<0. and b[7]==0.,"Возврат только через нижний шов")
			check(absf(b[4]-plastic)<1e-8 and b[5]>0. and b[6]>0.,"Откачка не выправляет раму")
	print("PANEL first ",first," return ",returned," balance ",residual," pumped ",pumped)
	check(returned>12*RATE and residual<1e-9,"Баланс, в том числе при обратном течении")
	lab.doors.pressed.emit()
	lab.advance(2)
	lab.refresh()
	check(left.panel_sample(0)[13]==1. and right.panel_sample(0)[13]==0.,"Открылась только исправная дверь")
	check(lab.note.text.contains("заклинило"),"Причина отказа видна игроку")
	var expected: String = right.state_hash()
	check(right.load_trial(snapshot),"Загрузка после перекоса")
	right.advance_ticks(9*RATE)
	check(right.state_hash()==initial,"При продолжении совпадают течи и прогиб")
	right.order_pump(0,true,0.)
	right.advance_ticks(25*RATE)
	right.order_opening(0,true,0.)
	right.advance_ticks(2)
	check(right.state_hash()==expected,"После откачки совпадает отказ двери")
	var replay: Dictionary = JSON.parse_string(right.replay_verify())
	check(replay.ok and replay.ticks_compared==37*RATE+2,"Повтор приказов и деформации")
	print("PANEL replay ",replay," hash ",expected)
	for i in [0,1,3]:
		lab.pitch.select(i)
		lab.pitch.item_selected.emit(i)
		lab.advance(12*RATE-1)
		var v: float = right.panel_sample(0)[10]
		print("PANEL step ",lab.plots[1].pitch," volume ",v)
		check(v==0. if i==0 else v>0., "Выбор пролёта и сброс повреждения")
		if i==1:
			lab.restart()
			lab.pump.pressed.emit()
			lab.advance(12*RATE-1)
			var early: PackedFloat64Array = right.panel_sample(0)
			print("PANEL early ",early)
			check(early[10]<v and early[6]==0.,"Ранняя откачка сохраняет шов")
	lab.play.pressed.emit()
	var paused: int = lab.ticks
	lab._process(0.1)
	check(lab.ticks==paused,"Пауза останавливает оба расчёта")
	lab.speed.pressed.emit()
	lab.play.pressed.emit()
	lab._process(0.1)
	check(lab.ticks==paused+48,"В ускорении сохраняется шаг 1/120 с")
	check_built_wall(right)
	print("PANELS PASS ",ok)
	get_tree().quit(0 if ok else 1)

# Без ручной сети и начальной воды. Поднимаем борт испытательной баржи,
# чтобы штатный пролёт 60 см получил достаточную нагрузку через пробоину.
func check_built_wall(ship) -> void:
	var hull: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://blueprints/barge.json"))
	for frame in hull.frames:
		for pt in frame.section:
			if pt.y>0.:
				pt.y = 10.
	hull.parts = []
	for x in [-1.,0.,1.]:
		hull.parts.append({"kind":"wall","a":[x,-3.,0.],"b":[x,3.,10.],"material":"steel"})
	hull.parts.append({"kind":"door","a":[0.,-0.5,0.2],"b":[0.,0.5,2.],"material":"steel"})
	if not ship.load_blueprint(JSON.stringify(hull),984000.,1.10) or not ship.attach_build():
		check(false,ship.last_error())
		return
	var net: Dictionary = JSON.parse_string(JSON.parse_string(ship.trial_save()).recipe.flooding_json)
	var selected := -1
	for i in net.get("panels",[]).size():
		if net.panels[i].door!=null:
			selected = i
	if selected<0:
		check(false,"У стальной стены с дверью отсутствует расчётный шов")
		return
	var door := int(net.panels[selected].door)
	var source := int(net.openings[door].b.Compartment)
	check(ship.order_opening(door,false,0.) and ship.make_breach(source,0.6,0.4)>=0,"Дверь и пробоина на собранном корпусе")
	var received := 0.
	var residual := 0.
	for tick in range(1,30*RATE+1):
		ship.advance_ticks(1)
		var budget: PackedFloat64Array = ship.flood_balance()
		received += budget[1]-budget[2]
		residual = maxf(residual,absf(received-budget[4]))
		if tick==10*RATE:
			var intact: PackedFloat64Array = ship.panel_sample(selected)
			check(intact[3]<0. and intact[4]==0. and intact[9]==0. and intact[10]>0.,"Только упругий прогиб на 10 с")
	var d: PackedFloat64Array = ship.panel_sample(selected)
	var report: Dictionary = JSON.parse_string(ship.flooding_report())
	var seam: Dictionary = report.openings[int(net.panels[selected].seam)]
	check(report.openings[door].door_status=="jammed" and seam.open and seam.effective_area_m2>0.,"Авария видна в отчёте о живучести")
	check(d[7]<0. and d[8]<0. and d[9]>0. and residual<1e-8,"Напор с обратной стороны, приток только через пробоину")
	var replay: Dictionary = JSON.parse_string(ship.replay_verify())
	check(replay.ok and replay.ticks_compared==30*RATE,"Повтор затопления собранного корпуса")
	print("PANEL build 30s ",d," received ",received," residual ",residual)
