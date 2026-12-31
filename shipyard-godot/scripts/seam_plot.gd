extends "res://scripts/paired_plot.gd"
const HOT := Color("ff917e")
var loads := [PackedVector2Array(), PackedVector2Array()]

func reset() -> void:
	for curve in loads:
		curve.clear()

func at(seconds: float) -> float:
	return lerpf(89., 766., seconds * lab.RATE / lab.stop_ticks)

func measure(control, live) -> void:
	for i in 2:
		var t = control if i == 0 else live
		if t.failed < 0.:
			loads[i].append(Vector2(at(t.ship.simulation_time()), 568. - .021 * t.force))
		elif loads[i].is_empty() or loads[i][-1].x < at(t.failed):
			loads[i].append(Vector2(at(t.failed), 568. - .021 * t.peak))

func _draw() -> void:
	text(32, 32, "Ш П А Н Г О У Т      /      Ж И В У Ч Е С Т Ь", 15, BRASS)
	text(30, 71, "Цепная авария", 32)
	if not lab.error.is_empty():
		text(30, 120, lab.error, 17, HOT)
		return
	var live = lab.trials[1]
	text(32, 103, "Две баржи на одной волне  ·  1,44 м / 3,5 с      В опыте под пластырем трещина %d мм. В контроле шов цел." % live.crack_mm, 16, MUTED)
	if not lab.hold:
		section(live)
		chart(live)
		text(600, 670, "Пробел   Пауза и пуск", 16, MUTED)
	else:
		text(600, 670, "Щелчок в трюме меняет ракурс", 16, MUTED)
	readings(lab.trials[0], live)

func section(t) -> void:
	card(30, 126, 770, 250)
	text(55, 162, "Передача нагрузки по шву", 21)
	text(475, 161, "Стойка №6   /   %d мм" % (2 if lab.variant else 3), 17, HOT if t.failed >= 0. else MUTED, 299, HORIZONTAL_ALIGNMENT_RIGHT)
	for i in 4:
		var x := 56 + 179 * i
		var leaking: bool = t.rates[i] != 0.
		var tint := HOT if leaking else (BRASS if i == 1 else MUTED)
		draw_rect(Rect2(x + 3, 184, 173, 133), Color("452f31") if leaking else Color("1c3b4b"))
		text(x, 210, "Шов №%d" % (t.panels[i][0] + 1), 16, tint, 179, HORIZONTAL_ALIGNMENT_CENTER)
		var load_n: float = t.transfer[i]
		var label := ("+" if load_n > .5 else "") + num(load_n * .001) + " кН"
		text(x, 247, label, 20, BRASS if absf(load_n) > .5 else MUTED, 179, HORIZONTAL_ALIGNMENT_CENTER)
		draw_line(Vector2(x + 4, 315), Vector2(x + 175, 315), tint, 3.)
		if i == 1:
			draw_rect(Rect2(x + 33, 270, 113, 34), Color("816039"))
			text(x, 293, "Пластырь", 16, TEXT, 179, HORIZONTAL_ALIGNMENT_CENTER)
		elif leaking:
			text(x, 293, num(t.rates[i], 1) + " л/с", 17, HOT, 179, HORIZONTAL_ALIGNMENT_CENTER)
		else:
			text(x, 293, "Сухо", 16, MUTED, 179, HORIZONTAL_ALIGNMENT_CENTER)
	for direction in [-1, 1]:
		var tip := Vector2(324.5 + direction * 111, 240)
		var back := Vector2(-direction * 11, 0)
		draw_line(tip, tip + back * 4., BRASS, 3., true)
		draw_polyline(PackedVector2Array([tip + back + Vector2.UP * 8., tip, tip + back + Vector2.DOWN * 8.]), BRASS, 3., true)
	var failed: bool = t.failed >= 0.
	var ink := HOT if failed else SEA
	draw_line(Vector2(593, 180), Vector2(593, 322), ink, 5.)
	if failed:
		draw_circle(Vector2(593, 240), 15., HOT)
		text(576, 247, "×", 23, CARD, 34, HORIZONTAL_ALIGNMENT_CENTER)
	text(56, 353, "Стойка выбыла. Пролёт вырос с 0,6 до 1,2 м." if failed else "Пластырь держит воду. Часть усилия принимают соседние участки.", 17, ink)

func chart(t) -> void:
	card(30, 390, 770, 228)
	text(55, 424, "Усилие в стойке №6, кН", 20)
	for i in 2:
		var x := 459 + 154 * i
		draw_line(Vector2(x, 418), Vector2(x + 28, 418), BLUE if i == 0 else BRASS, 3.)
		text(x + 39, 424, "Контроль" if i == 0 else "Опыт", 16)
	for v in [0, 2, 4, 6]:
		var y: int = 568 - v * 21
		draw_line(Vector2(89, y), Vector2(766, y), LINE)
		text(57, y + 6, str(v), 15, MUTED)
	for sec in range(0, 22, 3):
		var x := at(sec)
		draw_line(Vector2(x, 442), Vector2(x, 568), LINE)
		text(x - 25, 596, str(sec) + (" с" if sec == 21 else ""), 15, MUTED, 50, HORIZONTAL_ALIGNMENT_CENTER)
	if t.capacity < 6000.:
		var y: float = 568. - .021 * t.capacity
		draw_dashed_line(Vector2(89, y), Vector2(766, y), HOT, 1.5, 6.)
	for i in 2:
		if loads[i].size() > 1:
			draw_polyline(loads[i], BLUE if i == 0 else BRASS, 2., true)
	if t.failed >= 0.:
		var p := Vector2(at(t.failed), 568. - .021 * t.peak)
		draw_dashed_line(p, Vector2(p.x, 568), HOT, 1.5)
		draw_circle(p, 5., HOT)

func readings(base, live) -> void:
	card(816, 126, 354, 270)
	text(840, 163, "Стойка №6", 21)
	var failed: bool = live.failed >= 0.
	text(980, 162, "Отказ" if failed else "В работе", 17, HOT if failed else SEA, 165, HORIZONTAL_ALIGNMENT_RIGHT)
	row(203, "Предел", num(live.capacity * .001, 3) + " кН")
	row(235, "Пик в контроле", num(base.peak * .001, 3) + " кН", BLUE)
	row(267, "Пик в опыте", num(live.peak * .001, 3) + " кН", BRASS)
	draw_line(Vector2(840, 287), Vector2(1145, 287), LINE)
	row(323, "Отказ стойки", num(live.failed, 3) + " с" if failed else "—", HOT if failed else MUTED)
	row(366, "Начало течи", num(live.first_flow, 3) + " с" if live.first_flow >= 0. else "—", SEA)
	card(816, 410, 354, 208)
	text(840, 447, "Правый трюм", 21)
	text(840, 499, num(live.litres, 1) + " л", 35, SEA)
	row(540, "Через пластырь", num(live.rates[1]) + " л/с")
	row(570, "У стойки", num(live.flow) + " л/с")
	row(600, "В контроле", num(base.litres, 1) + " л", BLUE)

func row(y: int, title: String, value: String, ink := TEXT) -> void:
	text(840, y, title, 16, MUTED)
	text(985, y, value, 18, ink, 160, HORIZONTAL_ALIGNMENT_RIGHT)
