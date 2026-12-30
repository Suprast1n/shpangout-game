extends "res://scripts/paired_plot.gd"
## Сравнение по тактам. График реакции стойки заканчивается в момент отказа.
const RUST := Color("ff9475")
const X0 := 92.
const X1 := 763.
var loads := [PackedVector2Array(),PackedVector2Array()]
var pulse := PackedVector2Array()

func reset() -> void:
	for line in loads:
		line.clear()
	pulse.clear()

func at(seconds: float) -> float:
	return lerpf(X0,X1,seconds*lab.RATE/lab.stop_ticks)

func measure(control,live) -> void:
	var x := at(float(lab.ticks)/lab.RATE)
	for i in 2:
		var t = control if i==0 else live
		if t.failed<0.:
			loads[i].append(Vector2(x,327.-.022*t.force))
		elif roundi(t.failed*lab.RATE)+1==lab.ticks:
			loads[i].append(Vector2(at(t.failed),327.-.022*t.peak))
	pulse.append(Vector2(x,519.-.41*live.dynamic))

func _draw() -> void:
	text(32,32,"Ш П А Н Г О У Т      /      Ж И В У Ч Е С Т Ь",15,BRASS)
	text(30,71,"Удар в продольную переборку",30)
	if not lab.error.is_empty():
		text(32,122,lab.error,16,BRASS)
		return
	if pulse.is_empty():
		return
	var live = lab.trials[1]
	text(32,102,"В начале слева 23,85 м³ воды    /    Боковая волна 1,70 м    /    Период 3,5 с    /    Стойка №5  ·  %d мм"%live.profile,17,MUTED)
	card(816,126,354,492)
	readings(lab.trials[0],live)
	if lab.hold:
		text(598,670,"Щелчок по трюму меняет борт",16,MUTED)
		text(860,104,"Правый борт  ·  за швом" if lab.close else "Левый борт  ·  набег",16,BRASS,308,HORIZONTAL_ALIGNMENT_RIGHT)
	else:
		card(30,126,770,248)
		card(30,390,770,228)
		chart(live)
		text(597,670,"Пробел   /   Пауза и пуск",16,MUTED)

func chart(live) -> void:
	text(52,159,"Нагрузка на стойку №5, кН",19)
	for k in 2:
		var x := 435.+k*160.
		var ink := BLUE if k==0 else BRASS
		draw_line(Vector2(x,153.),Vector2(x+21.,153.),ink,3.)
		text(x+30.,158,["Напор","Напор и удар"][k],16,ink)
	text(52,424,"Добавка от отражения у стойки, Па",19)
	text(487,424,"+ набег       − отход воды",15,MUTED,279,HORIZONTAL_ALIGNMENT_RIGHT)
	for value in [0,2,4,6]:
		var y: float = 327.-22.*value
		draw_line(Vector2(X0,y),Vector2(X1,y),LINE)
		text(44,y+5,str(value),14,MUTED,31,HORIZONTAL_ALIGNMENT_RIGHT)
	for value in [-100,0,100,200]:
		var y: float = 519.-.41*value
		draw_line(Vector2(X0,y),Vector2(X1,y),MUTED if value==0 else LINE)
		text(42,y+5,str(value),14,MUTED,39,HORIZONTAL_ALIGNMENT_RIGHT)
	for sec in 10:
		var x := at(sec)
		var stamp := str(sec)+" с" if sec==9 else str(sec)
		for y in [354.,596.]:
			text(x-18.,y,stamp,14,MUTED,36,HORIZONTAL_ALIGNMENT_CENTER)
	if live.capacity<6500.:
		var y: float = 327.-.022*live.capacity
		draw_dashed_line(Vector2(X0,y),Vector2(X1,y),RUST,1.3,6.)
		text(X0,188,"Предел  "+num(live.capacity*.001,4)+" кН",14,RUST)
	for i in 2:
		if loads[i].size()>=2:
			draw_polyline(loads[i],BRASS if i else BLUE,2.4,true)
	if pulse.size()>=2:
		draw_polyline(pulse,SEA,2.5,true)
	if live.failed>=0.:
		draw_circle(loads[1][-1],5.,RUST,true,-1.,true)
		draw_dashed_line(Vector2(at(live.failed),438.),Vector2(at(live.failed),569.),RUST,1.,4.)
		text(at(live.failed)+12.,459,"Отказ стойки",15,RUST)

func readings(control,live) -> void:
	text(840,160,"Трюм правого борта",20)
	text(840,188,"С учётом удара",16,BRASS)
	text(840,234,num(live.litres,1)+" л",37,SEA)
	text(840,262,"Через шов   "+num(live.flow,1)+" л/с",17,MUTED)
	draw_line(Vector2(840,282),Vector2(1146,282),LINE)
	row(312,"Крен",num(live.heel,1)+"°")
	row(343,"Раскрытие шва",num(live.gap)+" мм")
	row(374,"Предел стойки",num(live.capacity*.001,4)+" кН")
	row(405,"Пик нагрузки",num(live.peak*.001,4)+" кН",BRASS)
	row(436,"Отказ стойки",num(live.failed,3)+" с" if live.failed>=0. else "держит",RUST if live.failed>=0. else SEA)
	row(467,"Первая течь",num(live.leaked,3)+" с" if live.leaked>=0. else "сухо")
	draw_line(Vector2(840,490),Vector2(1146,490),LINE)
	text(840,524,"Только напор",18,BLUE)
	row(556,"Пик нагрузки",num(control.peak*.001,4)+" кН",BLUE)
	row(588,"За переборкой",num(control.litres,1)+" л",BLUE)

func row(y: int,title: String,value: String,ink:=TEXT) -> void:
	text(840,y,title,16,MUTED)
	text(1010,y,value,17,ink,135,HORIZONTAL_ALIGNMENT_RIGHT)
