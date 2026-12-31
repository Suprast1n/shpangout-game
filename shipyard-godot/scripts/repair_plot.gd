extends "res://scripts/paired_plot.gd"
## Схема показывает сторону упора и физический расход через шов.
## Высоту микротечи не изображаем слоем воды на настиле.
const HOT := Color("ff9878")
const INK := Color("091b27")
const METAL := Color("537387")
const TIMBER := Color("cd8b4d")
var stress := []
var water := []

func reset() -> void:
	stress = [PackedVector2Array(), PackedVector2Array()]
	water = [PackedVector2Array(), PackedVector2Array()]

func measure(control, live) -> void:
	if lab.ticks != 1 and lab.ticks % 6 != 0:
		return
	var x := lerpf(96., 764., float(lab.ticks) / lab.stop_ticks)
	for i in 2:
		var t = control if i == 0 else live
		stress[i].append(Vector2(x, 336. - t.stress * 0.9))
		water[i].append(Vector2(x, 560. - t.integrated_ml * 1.53))

func _draw() -> void:
	text(32, 32, "Ш П А Н Г О У Т      /      Ж И В У Ч Е С Т Ь", 15, BRASS)
	text(30, 71, "Аварийный ремонт", 32)
	if not lab.error.is_empty():
		text(30, 120, lab.error, 17, HOT)
		return
	var state: PackedFloat64Array = lab.jobs.state
	if state.is_empty():
		return
	var live = lab.trials[1]
	var base = lab.trials[0]
	text(32, 103, "Две баржи с одинаковым надрезом     /     Волна 1,44 м     /     Период 3,5 с     /     Приказы действуют на вашу баржу", 16, MUTED)
	if lab.graphs:
		charts()
	else:
		section(live, state)
	card(816, 126, 354, 316)
	text(840, 161, "Ваша баржа", 21)
	text(989, 160, "Шов №%d" % (live.index + 1), 16, MUTED, 156, HORIZONTAL_ALIGNMENT_RIGHT)
	var label := "Сталь цела"
	var tint := BRASS
	if state[2] > 0.:
		label = "Пластырь держит"
		tint = SEA
	elif state[3] > 0.:
		label = "Сквозная трещина"
		tint = HOT
	else:
		label = "Осталось " + num((live.thickness - live.depth) * 1000., 1) + " мкм"
	text(839, 201, label, 23, tint)
	row(233, "Напряжение", num(live.stress, 1) + " МПа")
	var r := num(state[1] / 1000.) + " / " + num(state[8] / 1000., 0) + " кН"
	row(265, "Распорка", r if state[0] > 0. else "нет")
	row(297, "Расход", num(live.ml_s) + " мл/с", SEA if state[2] > 0. else TEXT)
	card(816, 456, 354, 162)
	text(840, 491, "Вода в правом трюме", 19)
	draw_line(Vector2(840, 507), Vector2(1146, 507), LINE)
	row(546, "Без ремонта", num(base.integrated_ml) + " мл", HOT)
	row(585, "Ваша баржа", num(live.integrated_ml) + " мл", SEA)
	var note := "Пробел   /   Пауза и пуск"
	if lab.ticks == lab.stop_ticks:
		note = "Опыт завершён"
	elif lab.stopped_on_leak and not lab.running:
		note = "Течь! Приказ → Пуск"
	elif not lab.running and maxf(state[4], state[5]) >= 0.:
		note = "Для продолжения нажмите Пуск"
	if not lab.jobs.notice.is_empty():
		note = lab.jobs.notice
	text(596, 670, note, 16, BRASS if not lab.running else MUTED, 339)

func row(y: int, title: String, value: String, color := TEXT) -> void:
	text(840, y, title, 16, MUTED)
	text(987, y, value, 18, color, 159, HORIZONTAL_ALIGNMENT_RIGHT)

func section(t, state: PackedFloat64Array) -> void:
	card(30, 126, 770, 492)
	text(54, 163, "Продольная переборка", 21)
	text(508, 162, "Схема вне масштаба", 15, MUTED, 264, HORIZONTAL_ALIGNMENT_RIGHT)
	draw_rect(Rect2(54, 184, 722, 284), INK)
	var shored := state[0] > 0.
	var patched := state[2] > 0.
	var broken := state[3] > 0.
	var time: float = float(lab.ticks) / lab.RATE
	var wall := 331.
	var at := 411.
	var levels: PackedFloat64Array = t.ship.panel_sample(t.index)
	# На опыте с левой стороны шва находится заполненный трюм.
	var height := maxf(levels[11], levels[12])
	var y := 451. - clampf((height - 0.20) * 124., 0., 235.)
	draw_rect(Rect2(54, y, wall - 54, 451. - y), Color("17485b"))
	draw_line(Vector2(54, y), Vector2(wall, y), SEA, 2.)
	for i in 3:
		var p := Vector2(wall - 23., lerpf(y, 443., (i + 1.) / 4.))
		var span := 22. + 0.5 * (p.y - y)
		draw_line(p - Vector2(span, 0), p, SEA, 1.6)
		draw_polyline(PackedVector2Array([p + Vector2(-7,-5), p, p + Vector2(-7,5)]), SEA, 1.6)
	draw_rect(Rect2(54,451,722,17), METAL.darkened(.26))
	draw_line(Vector2(54,451), Vector2(776,451), METAL, 2.)
	draw_rect(Rect2(wall,184,63,267), METAL)
	draw_rect(Rect2(wall,184,5,267), METAL.lightened(.23))
	for i in 13:
		var h := 193. + i * 19.
		draw_line(Vector2(wall + 6., h + 10.), Vector2(wall + 58., h - 4.), Color("628398"), 1.)
	text(73,219,"Левый трюм",17)
	text(563,219,"Правый трюм",17,TEXT,194,HORIZONTAL_ALIGNMENT_RIGHT)
	var tip: float = wall + 63. * t.depth / t.thickness
	var path := PackedVector2Array([Vector2(wall,at), Vector2(348,at+4), Vector2(363,at-4), Vector2(377,at+2), Vector2(tip,at)])
	draw_polyline(path, INK, 9., true)
	draw_polyline(path, SEA if broken else BRASS, 3., true)
	if not broken:
		draw_circle(path[-1], 5., BRASS, true, -1., true)
	if shored:
		draw_rect(Rect2(394,232,18,142),TIMBER)
		draw_rect(Rect2(660,426,93,25),TIMBER)
		var a := Vector2(410,272)
		var b := Vector2(696,428)
		draw_line(a,b,Color("426377"),24.,true)
		draw_line(a,b,Color("88a5b1"),14.,true)
		draw_line(a.lerp(b,0.52),a.lerp(b,0.84),BRASS,20.,true)
		for p in [a,b]:
			draw_circle(p,12.,METAL,true,-1.,true)
			draw_circle(p,5.,INK,true,-1.,true)
		text(544,270,"Упор на настил",16,BRASS)
		text(568,296,num(state[1]/1000.)+" кН",17,TEXT)
	elif not broken:
		draw_dashed_line(Vector2(410,272),Vector2(696,428),LINE,3.,7.)
		text(543,270,"Место распорки",16,MUTED)
	if patched:
		draw_rect(Rect2(394,378,9,66),SEA)
		draw_rect(Rect2(403,374,14,74),TIMBER)
		for h in [383,439]:
			draw_line(Vector2(377,h),Vector2(428,h),TEXT,3.)
			draw_rect(Rect2(418,h-5,6,10),BRASS)
		text(447,422,"Пластырь",16,SEA)
	elif broken and absf(t.ml_s) > 1e-8:
		var span := 103. * sqrt(absf(t.ml_s))
		var jet := PackedVector2Array()
		for j in 17:
			var u := j / 16.
			jet.append(Vector2(394. + u * span, at + 40. * u * u))
		draw_polyline(jet,SEA,2.,true)
		for j in 4:
			var u := fposmod(time * 1.7 + j * 0.25, 1.)
			draw_circle(Vector2(394. + u * span, at + 40. * u * u), 2., TEXT)
	var caption := "Надрез " + num(t.depth,4) + " мм в листе 2 мм"
	if broken:
		caption = "Сквозной участок " + num(t.length_mm,4) + " мм"
	text(54,509,caption,20, HOT if broken else BRASS)
	text(54,548,"Площадь для течения   " + num(state[6]*1e6,3) + " мм²",17)
	var hint := "Распорка примет часть нагрузки. Установите её до прорыва."
	if patched:
		hint = "Накладка перекрыла щель. После снятия вода снова сможет пройти."
	elif broken:
		hint = "Поставьте пластырь, чтобы перекрыть течь. Распорка разгрузит лист."
	elif shored:
		hint = "Брус разгружает шов. Следите за напряжением на графике."
	text(54,588,hint,16,MUTED)

func charts() -> void:
	for i in 2:
		var y := 126 if i == 0 else 379
		var bottom := 336 if i == 0 else 560
		card(30,y,770,239)
		text(54,y+35,"Напряжение, МПа" if i == 0 else "В правом трюме, мл",19)
		text(460,y+35,"Без ремонта",16,HOT)
		text(624,y+35,"Ваша баржа",16,SEA)
		for j in 5:
			var value := j * (40 if i == 0 else 20)
			var pos := bottom - value * (0.9 if i == 0 else 1.53)
			draw_line(Vector2(96,pos), Vector2(764,pos), LINE)
			text(50,pos+5,str(value),14,MUTED,35,HORIZONTAL_ALIGNMENT_RIGHT)
		for j in 2:
			var path: PackedVector2Array = stress[j] if i == 0 else water[j]
			if path.size() > 1:
				draw_polyline(path, HOT if j == 0 else SEA, 3. if j == 0 else 1.8,true)
	for j in 8:
		text(76.+j*668./7.,592.,str(j*22)+" с",14,MUTED,47,HORIZONTAL_ALIGNMENT_CENTER)
