extends Control
## Прочерчиваем только измеренные точки. Вертикальная шкала графика в мм.
const TEXT := Color("ecf2ee")
const MUTED := Color("a3bdc9")
const LINE := Color("294655")
const SEA := Color("5bdece")
const BRASS := Color("ffc479")
const BLUE := Color("8fbaff")
const CARD := Color("112936")
const PICK := [0,3,4]
const INK := [BRASS,SEA,BLUE]
var lab
var diff := PackedFloat64Array()
var history := [PackedVector2Array(),PackedVector2Array(),PackedVector2Array()]
var peak := Vector3.ZERO
var when := Vector3.ZERO

func reset() -> void:
	diff.clear()
	peak = Vector3.ZERO
	when = Vector3.ZERO
	for line in history:
		line.clear()
		line.append(Vector2(84.,571.))

func measure(reference,live) -> void:
	diff.clear()
	for i in live.depth.size():
		diff.append((live.depth[i]-reference.depth[i])*1000.)
	for i in 3:
		var v := diff[PICK[i]]
		history[i].append(Vector2(84.+float(lab.ticks)/lab.STOP*685.,571.-15.*v))
		if v>peak[i]:
			peak[i] = v
			when[i] = lab.ticks/120.

func text(x: float,y: float,s: String,px:=16,tint:=TEXT,w:=-1.,align:=HORIZONTAL_ALIGNMENT_LEFT) -> void:
	draw_string(get_theme_default_font(),Vector2(x,y),s,align,w,px,tint)

func num(v: float,decimals:=2) -> String:
	var value := ("%.*f"%[decimals,v]).replace(".",",")
	return value.trim_prefix("-") if absf(v)<0.5*pow(10.,-decimals) else value

func card(x: int,y: int,w: int,h: int) -> void:
	var box := StyleBoxFlat.new()
	box.bg_color = CARD
	box.set_corner_radius_all(10)
	draw_style_box(box,Rect2(x,y,w,h))

func _draw() -> void:
	text(32,32,"Ш П А Н Г О У Т      /      Ж И В У Ч Е С Т Ь",15,BRASS)
	text(30,71,"Волна от переборки",32)
	if not lab.error.is_empty():
		text(32,122,lab.error,16,BRASS)
		return
	if diff.size()!=8:
		return
	text(32,102,"За листом 1,55 м воды. На настиле с обеих сторон двери в начале опыта 0,70 м.",17,MUTED)
	card(30,126,770,248)
	card(30,390,770,228)
	card(816,126,354,492)
	profile()
	chart()
	readings()
	if lab.hold:
		text(598,670,"Щелчок по трюму меняет ракурс",16,MUTED)
	else:
		text(596,670,"Кнопка справа перезапустит опыт",16,MUTED)

func profile() -> void:
	text(52,158,"Подъём воды от прогиба, мм",19)
	text(471,157,"Разница с опытом без вытеснения",15,MUTED,302,HORIZONTAL_ALIGNMENT_RIGHT)
	for mm in [0,2,4,6,8]:
		var y := 318.-float(mm)*17.
		draw_line(Vector2(84,y),Vector2(769,y),LINE if mm else MUTED,1.)
		text(47,y+5,str(mm),14,MUTED,22,HORIZONTAL_ALIGNMENT_RIGHT)
	var mid := 426.5
	if lab.opened:
		draw_dashed_line(Vector2(mid,180),Vector2(mid,334),MUTED,1.,5.)
	else:
		draw_rect(Rect2(mid-3.,180,6,155),BRASS)
	# Расстояние между датчиками 25 см. У закрытой двери линия разрывается.
	var line := PackedVector2Array()
	for i in diff.size():
		var p := Vector2(84.+(i+.5)*685./8.,318.-diff[i]*17.)
		if i==4 and not lab.opened:
			ribbon(line)
			line.clear()
		line.append(p)
	ribbon(line)
	for i in diff.size():
		var p := Vector2(84.+(i+.5)*685./8.,318.-diff[i]*17.)
		var selected := PICK.find(i)
		draw_circle(p,6. if selected>=0 else 3.5,INK[selected] if selected>=0 else TEXT,true,-1.,true)
		if selected>=0:
			text(p.x-38.,p.y-12.,num(diff[i]),16,INK[selected],76,HORIZONTAL_ALIGNMENT_CENTER)
	text(84,355,"Лист   ·   0 м",15,MUTED)
	text(308,355,"Дверь   ·   1 м",15,BRASS,237,HORIZONTAL_ALIGNMENT_CENTER)
	text(613,355,"2 м   ·   Стенка",15,MUTED,156,HORIZONTAL_ALIGNMENT_RIGHT)

func shade(a: Vector2,b: Vector2,c: Vector2) -> void:
	# У пересечения с нулём кусок заливки может выродиться в точку.
	# Убираем лишь заливку площадью меньше четверти пикселя.
	if absf((b-a).cross(c-a))>.5:
		draw_colored_polygon(PackedVector2Array([a,b,c]),Color("194653"))

func ribbon(path: PackedVector2Array) -> void:
	for k in range(1,path.size()):
		var a := path[k-1]
		var b := path[k]
		var a0 := Vector2(a.x,318.)
		var b0 := Vector2(b.x,318.)
		if (a.y-318.)*(b.y-318.)<0.:
			var crossing := a.lerp(b,(318.-a.y)/(b.y-a.y))
			shade(a0,a,crossing)
			shade(crossing,b,b0)
		else:
			shade(a0,a,b)
			shade(a0,b,b0)
	draw_polyline(path,SEA,2.4,true)

func chart() -> void:
	text(52,424,"Подъём во времени, мм",19)
	for j in 3:
		var x := [316.,458.,624.][j] as float
		draw_circle(Vector2(x,418.),4.,INK[j],true,-1.,true)
		text(x+11.,424,["У листа","До двери","За дверью"][j],15,TEXT)
	for mm in [0,4,8]:
		var y := 571.-float(mm)*15.
		draw_line(Vector2(84,y),Vector2(769,y),LINE,1.)
		text(47,y+5,str(mm),14,MUTED,22,HORIZONTAL_ALIGNMENT_RIGHT)
	for j in 7:
		var x := 84.+j*685./6.
		draw_line(Vector2(x,451.),Vector2(x,578.),LINE,1.)
		text(x-25.,600,num(j*.5,1)+" с",14,MUTED,50,HORIZONTAL_ALIGNMENT_CENTER)
	for j in 3:
		draw_polyline(history[j],INK[j],2.2,true)
		draw_circle(history[j][-1],4.,INK[j],true,-1.,true)

func readings() -> void:
	var old = lab.trials[0]
	var live = lab.trials[1]
	text(838,159,"Дверь открыта" if lab.opened else "Дверь закрыта",21,SEA if lab.opened else BRASS)
	text(838,192,"Через дверь с начала опыта",16,MUTED)
	text(838,233,num(live.litres)+" л",34)
	text(838,262,"Без вытеснения",16,MUTED)
	text(1017,262,num(old.litres)+" л",17,TEXT,130,HORIZONTAL_ALIGNMENT_RIGHT)
	draw_line(Vector2(838,284),Vector2(1148,284),LINE,1.)
	text(838,316,"Расход сейчас",16,MUTED)
	text(989,316,num(live.flow if absf(live.flow)>.005 else 0.)+" л/с",18,SEA,158,HORIZONTAL_ALIGNMENT_RIGHT)
	text(838,351,"Изменение объёма трюма",15,MUTED)
	text(1041,351,num(live.capacity,1)+" л",17,BRASS,106,HORIZONTAL_ALIGNMENT_RIGHT)
	draw_line(Vector2(838,371),Vector2(1148,371),LINE,1.)
	text(838,406,"Пики с начала опыта",19)
	text(838,438,"Датчик",15,MUTED)
	text(966,438,"Подъём",15,MUTED)
	text(1086,438,"Время",15,MUTED)
	for j in 3:
		var y := 473.+j*38.
		text(838,y,["У листа","До двери","За дверью"][j],16,INK[j])
		text(950,y,num(peak[j])+" мм",16,TEXT,90,HORIZONTAL_ALIGNMENT_RIGHT)
		text(1058,y,num(when[j])+" с" if peak[j]>.005 else "—",16,TEXT,89,HORIZONTAL_ALIGNMENT_RIGHT)
	text(838,592,"Воды на борту",16,MUTED)
	text(983,592,num(live.ship.flood_volume_m3(),3)+" м³",18,TEXT,164,HORIZONTAL_ALIGNMENT_RIGHT)
