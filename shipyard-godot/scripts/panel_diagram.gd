extends Control
## Схема двух помещений и увеличенный вид полосы листа сверху.
## Высота воды — средняя глубина по площади пола, стрелки — знак переноса.
const WHITE := Color("ebf1f1")
const PALE := Color("a6c1cf")
const STEEL := Color("587889")
const GOLD := Color("f6bd73")
const AQUA := Color("79ebd0")
const RULE := Color("29495a")
var pitch := 0.6
var data := PackedFloat64Array()

func _text(x: float, y: float, title: String, px := 16, ink := WHITE, width := -1., align := HORIZONTAL_ALIGNMENT_LEFT) -> void:
	draw_string(get_theme_default_font(),Vector2(x,y),title,align,width,px,ink)

func _round_rect(rect: Rect2, ink: Color, radius: int) -> void:
	var box := StyleBoxFlat.new()
	box.bg_color = ink
	box.set_corner_radius_all(radius)
	draw_style_box(box,rect)

func _num(n: float) -> String:
	return ("%.2f"%n).replace(".",",")

func _room(x: float, v: float, title: String) -> void:
	var top := 222.-v/8.*49.
	if v>0.:
		var tint := Color("166286")
		var deep := Color("0d3a53")
		draw_polygon(PackedVector2Array([Vector2(x,top), Vector2(x+239,top),
			Vector2(x+239,222),Vector2(x,222)]),PackedColorArray([tint,tint,deep,deep]))
		draw_line(Vector2(x,top),Vector2(x+239,top),Color("70d3e2"),1.6)
	var amount := _num(v)+" м³" if v>=2. else ("%.1f л"%(v*1000.)).replace(".",",")
	_text(x+16,103,title,15,PALE)
	_text(x+16,136,amount,24)
	for i in range(1,6):
		var side := x+238 if x>279. else x+1
		var length := 12. if i%2==0 else 6.
		var at := Vector2(side,222.-24.5*i)
		draw_line(at,at+Vector2(length if x<279. else -length,0),STEEL,1.)

func _flow(y: float, q: float) -> void:
	if absf(q)<0.000001:
		return
	var dir := signf(q)
	var head := Vector2(279.+dir*45.,y)
	var tail := Vector2(279.-dir*26.,y)
	var width := clampf(1.7+absf(q)*50.,1.7,5.)
	var arrow := PackedVector2Array([head,head+Vector2(-dir*11,-6),head+Vector2(-dir*11,6)])
	draw_line(tail,head-Vector2(dir*6,0),Color("061927"),width+3.)
	draw_line(tail,head-Vector2(dir*6,0),AQUA,width)
	draw_colored_polygon(arrow,AQUA)

func _section() -> void:
	# Высота помещений 3 м, порог 0,20 м, высота полотна 1,80 м.
	draw_rect(Rect2(24,73,510,153),STEEL)
	draw_rect(Rect2(28,77,502,145),Color("071a26"))
	_room(28,data[9],"Трюм")
	_room(291,data[10],"За дверью")
	draw_rect(Rect2(267,77,24,145),STEEL)
	draw_rect(Rect2(267,124,24,88),Color("071a26"))
	if data[13]==0.:
		draw_rect(Rect2(271,124,16,88),Color("3c5664"))
		draw_rect(Rect2(275,124,8,88),GOLD if data[5]>0. else PALE)
		for y in [133,164,201]:
			draw_circle(Vector2(279,y),2.6,RULE,true,-1,true)
	_flow(193.,data[7])
	_flow(217.,data[8])
	if data[6]>0.:
		draw_line(Vector2(268,223),Vector2(290,223),GOLD,3.)

func _profile() -> void:
	# Отдельный масштаб нормального перемещения. Форма заделанной полосы.
	var points := PackedVector2Array()
	var w := pitch*176.
	var a := 132.-0.5*w
	var deflection := 555.*data[3]
	for i in 41:
		var s := i/40.
		var y := 282.+deflection*16.*s*s*(1.-s)*(1.-s)
		points.append(Vector2(a+s*w,y))
	draw_dashed_line(Vector2(a-10,282),Vector2(a+w+10.,282),STEEL,1.,4.)
	for x in [a,a+w]:
		draw_rect(Rect2(x-5,272,10,20),STEEL)
		draw_circle(Vector2(x,282),2.,WHITE)
	draw_polyline(points,GOLD if absf(data[4])>1e-6 else AQUA,3.,true)
	_text(23,254,"Изгиб увеличен",15,PALE,218,HORIZONTAL_ALIGNMENT_CENTER)
	for i in 3:
		var y := 257.+i*28.
		_text(264,y,["Перепад","Прогиб","Остаток"][i],16,PALE)
		var value := data[0]*0.001 if i==0 else data[i+2]*1000.
		_text(385,y,_num(value)+(" кПа" if i==0 else " мм"),17,WHITE,146,HORIZONTAL_ALIGNMENT_RIGHT)

func _draw() -> void:
	if data.size()!=14:
		return
	_round_rect(Rect2(Vector2.ZERO,size),Color("102835"),11)
	_text(24,43,"Шаг стоек  %d см"%roundi(pitch*100.),23)
	var state := "Герметично"
	var ink := AQUA
	if data[13]!=0.:
		state = "Дверь открыта"
		ink = PALE
	elif data[6]>0.:
		state = "Течь по шву"
		ink = GOLD
	elif data[5]>0.:
		state = "Перекос рамы"
		ink = GOLD
	elif absf(data[4])>1e-6:
		state = "Деформация"
		ink = GOLD
	_round_rect(Rect2(363,17,171,36),Color(ink,0.11),18)
	_text(363,41,state,16,ink,171,HORIZONTAL_ALIGNMENT_CENTER)
	draw_line(Vector2(24,332),Vector2(534,332),RULE)
	draw_line(Vector2(279,348),Vector2(279,415),RULE)
	_section()
	_profile()
	for i in 2:
		var x := 24.+278.*i
		var gap := _num(data[i+5]*1000.)+" мм"
		if i==0 and data[13]!=0.:
			gap = "открыта"
		_text(x,365,"Шов" if i else "Дверь",17,PALE)
		_text(x+73.,365,gap,17,GOLD if data[i+5]>0. else WHITE,160,HORIZONTAL_ALIGNMENT_RIGHT)
		var q := data[i+7]*1000.
		_text(x,405,_num(q if absf(q)>=0.005 else 0.)+" л/с",24,AQUA if absf(q)>=0.005 else WHITE)
