extends Control
## Общая шкала сил двух барж. Все показания и времена отказа даёт ядро.
signal picked(index: int)
const TEXT := Color("ecf2ee")
const MUTED := Color("a3bdc9")
const LINE := Color("2a4555")
const LIVE := Color("57cdba")
const LIMIT := Color("ffcb79")
const LOSS := Color("ff8c76")
const BASE := 267.
const DX := 56.
const X0 := 73.
var mm := 4
var selected := 4
var members := []
var panel := PackedFloat64Array()
var litres := 0.
var capacity_delta := 0.
var displacement := 0.
var inside := false

func _ready() -> void:
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index==MOUSE_BUTTON_LEFT:
		var i := roundi((event.position.x-X0)/DX)
		if i>=0 and i<members.size() and event.position.y>=76 and event.position.y<307:
			picked.emit(i)
			accept_event()

func _label(x: float, y: float, value: String, px := 16, color := TEXT, width := -1., align := HORIZONTAL_ALIGNMENT_LEFT) -> void:
	draw_string(get_theme_default_font(),Vector2(x,y),value,align,width,px,color)

func _num(v: float, digits:=1) -> String:
	return ("%.*f"%[digits,v]).replace(".",",")

func _rect(r: Rect2, color: Color, radius:=5) -> void:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	box.set_corner_radius_all(radius)
	draw_style_box(box,r)

func _rule(y: float) -> void:
	draw_line(Vector2(22,y),Vector2(size.x-22,y),LINE,1.)

func _draw() -> void:
	if members.size()!=9 or panel.size()!=14:
		return
	_rect(Rect2(Vector2.ZERO,size),Color("112836"),9)
	var intact := 0
	for m in members:
		if m.failed_at==null:
			intact += 1
	_label(22,36,"Стойка №5   ·   %d мм"%mm,20)
	_label(289,35,"В работе   %d из 9"%intact,17,LIVE if intact==9 else LOSS,252,HORIZONTAL_ALIGNMENT_RIGHT)
	_rule(54)
	_label(22,80,"Нагрузка, кН",15,MUTED)
	_label(245,80,"Перепад у двери   "+_num(absf(panel[0])*0.001,2)+" кПа",15,MUTED,296,HORIZONTAL_ALIGNMENT_RIGHT)
	_rect(Rect2(X0+DX*selected-24,93,48,210),Color("213d4a"),4)
	for step in 4:
		var y := BASE-step*50.
		draw_line(Vector2(45,y),Vector2(size.x-23,y),LINE if step else MUTED,1.)
		_label(4,y+5,str(step*20),13,MUTED,30,HORIZONTAL_ALIGNMENT_RIGHT)
	for i in members.size():
		var m: Dictionary = members[i]
		var x := X0+DX*i
		var failed: bool = m.failed_at!=null
		var cap := BASE-float(m.capacity_n)*0.0025
		var val := absf(m.force_n)*0.001
		if failed:
			draw_dashed_line(Vector2(x,BASE-4),Vector2(x,cap),Color("ae685e"),2.,5.)
			for s in [-1,1]:
				draw_line(Vector2(x-8,cap-8*s),Vector2(x+8,cap+8*s),LOSS,3.,true)
		else:
			if val>0.:
				draw_rect(Rect2(x-11,BASE-val*2.5,22,val*2.5),LIVE)
			draw_line(Vector2(x-15,cap),Vector2(x+15,cap),LIMIT,3.)
			_label(x-26,minf(cap-8,BASE-val*2.5-9) if cap>BASE-val*2.5-20. else BASE-val*2.5-9,_num(val),14,TEXT,52,HORIZONTAL_ALIGNMENT_CENTER)
		_label(x-25,291,str(i+1),16,LOSS if failed else TEXT,50,HORIZONTAL_ALIGNMENT_CENTER)
	var m: Dictionary = members[selected]
	var bad: bool = m.failed_at!=null
	var cause := "Потеря устойчивости полки" if m.local else "Пластический шарнир"
	_label(22,331,"№%d"%int(m.id),18,LIMIT)
	var detail := cause+"   /   "+_num(m.failed_at,2)+" с" if bad else "Прогиб   "+_num(absf(m.bow_m)*1000.,2)+" мм"
	_label(74,331,detail,17,LOSS if bad else TEXT)
	var force := absf(m.failure_force_n if bad else m.force_n)*0.001
	_label(22,358,("При отказе   " if bad else "Сейчас   ")+_num(force,2)+" кН     /     Предел   "+_num(m.capacity_n*0.001,2)+" кН",16,MUTED)
	_rule(377)
	_label(20,405,"Вода в трюме",15,MUTED)
	_label(20,438,_num(litres,1)+" л",20,LOSS if litres>0. else LIVE)
	_label(160,405,"Δ вместимости",15,MUTED)
	var change := _num(capacity_delta if absf(capacity_delta)>=0.05 else 0.,1)
	_label(160,438,change+" л",20,LIMIT)
	_label(312,405,"Щель двери",15,MUTED)
	_label(312,438,_num(1000.*panel[5],2)+" мм",18)
	_label(444,405,"Шов",15,MUTED)
	_label(444,438,_num(1000.*panel[6],2)+" мм",18)
	if inside:
		_label(234,35,"Прогиб "+_num(displacement)+" мм",16,LIMIT)
