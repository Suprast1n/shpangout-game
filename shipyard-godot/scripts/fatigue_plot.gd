extends "res://scripts/paired_plot.gd"
## Один и тот же лист в двух спусках. Каждую смену глубины записываем
## целиком. На графике напряжения выводим 20 отсчётов в секунду.
const ALERT := Color("ff9475")
const L := 93.
const R := 761.
var load_line := PackedVector2Array()
var growth := PackedVector2Array()
var initial := 0.
var previous := 0.

func reset() -> void:
	load_line.clear()
	growth.clear()

func at(seconds: float) -> float:
	return lerpf(L,R,seconds*lab.RATE/lab.stop_ticks)

func measure(_control,live) -> void:
	var x := at(float(lab.ticks)/lab.RATE)
	if lab.ticks==1:
		initial = live.depth
		previous = initial
		growth.append(Vector2(L,562.))
	if lab.ticks==1 or lab.ticks%6==0:
		load_line.append(Vector2(x,327.-.885*live.stress))
	if live.through<0. and live.depth!=previous:
		growth.append(Vector2(x,growth[-1].y))
		growth.append(Vector2(x,562.-(live.depth-initial)*2950.))
		previous = live.depth

func _draw() -> void:
	text(32,32,"Ш П А Н Г О У Т      /      Ж И В У Ч Е С Т Ь",15,BRASS)
	text(30,71,"Усталость сварного шва",31)
	if not lab.error.is_empty():
		text(32,122,lab.error,16,BRASS)
		return
	if load_line.is_empty():
		return
	var sea := "Волна 1,44 м   ·   период 3,5 с" if lab.variant else "Штиль   ·   только начальная качка"
	text(32,103,sea+"      /      По 23,85 м³ воды слева      /      Лист 2 мм      /      Профиль 3 мм",16,MUTED)
	var live = lab.trials[1]
	var control = lab.trials[0]
	card(816,126,354,492)
	text(840,160,"Шов с исходным надрезом",19)
	text(840,191,"Глубина от поверхности",16,MUTED)
	text(838,235,num(live.depth,4)+" мм",34,BRASS if live.through<0. else ALERT)
	row(268,"Осталось стали",num((live.thickness-live.depth)*1000.,1)+" мкм")
	row(302,"Циклы роста",num(live.cycles,1))
	draw_line(Vector2(840,322),Vector2(1146,322),LINE)
	row(355,"Сквозная трещина",num(live.through,2)+" с" if live.through>=0. else "нет",ALERT if live.through>=0. else SEA)
	row(388,"Площадь щели",num(live.area_mm2,3)+" мм²")
	row(421,"Течение",num(live.ml_s,2)+" мл/с")
	row(454,"Справа",num(live.litres*1000.,2)+" мл",SEA)
	draw_line(Vector2(840,478),Vector2(1146,478),LINE)
	text(840,512,"Новый шов",19,BLUE)
	row(549,"Глубина дефекта",num(control.depth,4)+" мм",BLUE)
	row(586,"Справа",num(control.litres*1000.,2)+" мл",BLUE)
	if lab.hold:
		text(596,670,"Щелчок по срезу меняет масштаб",16,MUTED)
		return
	text(596,670,"Пробел   /   Пауза и пуск",16,MUTED)
	card(30,126,770,248)
	card(30,390,770,228)
	text(52,158,"Напряжение изгиба у шва, МПа",19)
	text(418,157,"Максимум   "+num(live.largest,1)+" МПа",16,SEA,350,HORIZONTAL_ALIGNMENT_RIGHT)
	text(52,423,"Рост надреза до прорыва, мкм",19)
	text(433,422,"Начало   "+num(initial,3)+" мм",16,BRASS,336,HORIZONTAL_ALIGNMENT_RIGHT)
	for i in 5:
		for chart in 2:
			var y: float = 327.-35.4*i if chart==0 else 562.-29.5*i
			draw_line(Vector2(L,y),Vector2(R,y),LINE)
			text(38,y+5,str(i*40 if chart==0 else i*10),14,MUTED,41,HORIZONTAL_ALIGNMENT_RIGHT)
	for j in [0,14,28,42,56,70,84]:
		for y in [354.,593.]:
			text(at(j)-22.,y,str(j)+" с",14,MUTED,44,HORIZONTAL_ALIGNMENT_CENTER)
	if load_line.size()>1:
		draw_polyline(load_line,SEA,1.9,true)
	var end := at(live.through if live.through>=0. else float(lab.ticks)/lab.RATE)
	var path := growth.duplicate()
	path.append(Vector2(end,growth[-1].y))
	draw_polyline(path,BRASS,2.4,true)
	draw_circle(path[-1],4.,BRASS,true,-1.,true)
	if live.through>=0.:
		for y in [183.,440.]:
			draw_dashed_line(Vector2(end,y),Vector2(end,y+131.),ALERT,1.5,4.)
		text(end+10.,467,"Прорыв",15,ALERT)
		text(end+10.,490,num(live.through)+" с",15,ALERT)

func row(y: int,title: String,value: String,ink:=TEXT) -> void:
	text(840,y,title,16,MUTED)
	text(1007,y,value,17,ink,138,HORIZONTAL_ALIGNMENT_RIGHT)
