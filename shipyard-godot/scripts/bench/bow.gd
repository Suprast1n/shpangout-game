extends Control
## Примерка форштевня. Опорное сечение и все станции за ним остаются на месте.
const NAMES=["Острый · прямой","Острый · наклонный","Плоский срез"]
const GOLD=Color("f1c781")
var yard
var frames: Array
var style: OptionButton
var apply_button: Button
var note: Label
var shaped: Array
var edit: Dictionary
var size_m: float
var high: float
var low: float
var grip: Vector2
var drawing_scale: float
var dragging:=false
var count: int

# Сохраняем индекс каждого пояса обшивки, в том числе у уточнённых
# сечений. Слева и справа на линии штевня высоты строго совпадают.
static func sharpen(section: Array, apex: bool):
	var n:=section.size()
	var top:=5*(n/11)
	for j in n:
		section[j].x=0.
		section[j].y=section[top if apex else mini(top,mini(j,n-j))].y

static func initial(hull: Dictionary, stern: int, bow: int) -> Dictionary:
	var result: Dictionary={"kind":"section_drag","frame":0,"points":[]}
	if stern>=0:
		result=preload("res://scripts/bench/stern.gd").initial(hull,stern)
	if bow!=2:
		var section: Array=hull.frames[-1].section.duplicate(true)
		sharpen(section,bow==1)
		for j in section.size():
			result.points.append([hull.frames.size()-1,j,0.,section[j].y])
	return result

static func top_of(f: Dictionary) -> float:
	return f.section[5*(f.section.size()/11)].y

func setup(y):
	yard=y
	count=y.e.hull.frames.size()
	frames=y.e.hull.frames.slice(count-3).duplicate(true)
	var a: Dictionary=frames[0]
	var b: Dictionary=frames[1]
	var c: Dictionary=frames[2]
	size_m=c.station-a.station
	high=top_of(a)
	low=a.section[0].y
	var pointed: bool=c.section.all(func(p):return p.x==0.)
	var kind:=1 if pointed and c.section[0].y==top_of(c) else 0
	var choices:=NAMES.duplicate()
	if not pointed:
		choices.append("Заострить только торец")
		kind=3
	style=y._menu(choices,_choose,kind)
	custom_minimum_size.y=160
	mouse_default_cursor_shape=CURSOR_CROSS
	y.form.add_child(self)
	var run: SpinBox=y._field("run","До штевня",c.station-b.station,0.05,size_m-0.05)
	run.tooltip_text="Расстояние от предпоследней станции до носа по горизонтали"
	var ratio:=100.
	if pointed:
		var j: int=5*(a.section.size()/11)
		ratio=100.*absf(b.section[j].x)*size_m/maxf(0.00001,absf(a.section[j].x)*(c.station-b.station))
	var fullness: SpinBox=y._field("entry","Полнота",ratio,30.,150.,1.)
	fullness.suffix="%"
	fullness.tooltip_text="Ширина промежуточного сечения относительно линейного сужения"
	var sheer: SpinBox=y._field("sheer","Подъём палубы",top_of(c)-high,0.,size_m*0.32)
	sheer.tooltip_text="Седловатость носовой части над опорным сечением"
	var cut: SpinBox=y._field("cut","Срез",maxf(0.10,absf(c.section[5*(c.section.size()/11)].x)*2.),0.06,50.)
	note=y._note("")
	apply_button=y._button(y.form,"Применить нос",_apply,true)
	y._button(y.form,"Вернуться к корпусу",y._show_bow.bind(false))
	for spin in [run,fullness,sheer,cut]: spin.value_changed.connect(_preview)
	_preview()

func _choose(_i: int):
	_preview()

func _preview(_value:=0.):
	var kind:=style.selected
	yard.fields.run.get_parent().get_child(0).text="Вынос" if kind==1 else "До штевня"
	yard.fields.cut.get_parent().visible=kind==2
	for key in ["run","entry","sheer"]:
		yard.fields[key].get_parent().visible=kind!=3
	mouse_default_cursor_shape=CURSOR_ARROW if kind==3 else CURSOR_CROSS
	if kind==3:
		shaped=frames.duplicate(true)
		sharpen(shaped[-1].section,false)
		edit=initial(yard.e.hull,-1,0)
		note.text="Борта сойдутся на оси судна. Изменится только крайнее сечение №%d."%count
		apply_button.disabled=false
		queue_redraw()
		return
	var base: Dictionary=frames[0]
	var run: float=yard._v("run")
	var rise: float=yard._v("sheer")
	var u:=1.-run/size_m
	var top: int=5*(base.section.size()/11)
	var beam: float=absf(base.section[top].x-base.section[base.section.size()-top].x)
	var end_width: float=yard._v("cut") if kind==2 else 0.
	var mid_width: float=lerpf(beam,end_width,u)*yard._v("entry")*0.01
	shaped=frames.duplicate(true)
	shaped[1].station=shaped[2].station-run
	edit={"kind":"section_drag","frame":0,"points":[],"fore_support":shaped[1].station}
	for k in [1,2]:
		var station: Dictionary=shaped[k]
		var t:=u if k==1 else 1.
		var bottom:=low+(high-low)*0.12*t*t
		var level:=high+rise*t*t
		for j in base.section.size():
			var p: Dictionary=base.section[j]
			var v: float=(p.y-low)/maxf(0.001,high-low)
			station.section[j].x=p.x*(mid_width if k==1 else end_width)/maxf(0.001,beam)
			station.section[j].y=level if v==1. else lerpf(bottom,level,v)
		if k==2 and kind!=2: sharpen(station.section,kind==1)
		for j in station.section.size():
			var p: Dictionary=station.section[j]
			edit.points.append([count-3+k,j,p.x,p.y])
	var error:="" if beam>0.001 and high>low else "Проверьте опорное сечение."
	if mid_width>=beam or mid_width<=end_width:
		error="Слишком широкая или узкая опора. Измените полноту."
	if error.is_empty(): error=_deck_profile()
	note.text="Тяните точку на профиле. Изменятся сечения %d и %d."%[count-1,count] if error.is_empty() else error
	apply_button.disabled=not error.is_empty()
	queue_redraw()

func _deck_profile() -> String:
	# Меняем только верхний настил до самого штевня. Существующую
	# криволинейную палубу не заменяем автоматически ломаной.
	var decks: Array=yard.e.hull.get("decks",[])
	for i in decks.size():
		var d: Dictionary=decks[i]
		if not d.get("follow_hull",false) or not is_equal_approx(d.x[1],frames[2].station): continue
		if not is_equal_approx(d.edge_z[2],top_of(frames[2])): continue
		if top_of(shaped[2])==high and top_of(frames[2])==high and top_of(frames[1])==high: continue
		var length: float=d.x[1]-d.x[0]
		var start: float=1.-size_m/length
		if start<0.5 or (not d.get("straight",false) and (d.has("profile") or d.edge_z[0]!=high or d.edge_z[1]!=high or d.edge_z[2]!=high)):
			return "У палубы свой профиль. Измените его на виде сбоку."
		var profile: Array=[]
		for point in d.get("profile",[[0.,d.edge_z[0]],[0.5,d.edge_z[1]],[1.,d.edge_z[2]]]):
			if point[0]<start-1e-8: profile.append(point)
		for f in shaped:
			var t: float=1.-(d.x[1]-f.station)/length
			if not profile.is_empty() and t-profile[-1][0]<0.01:
				return "Слишком близкие опоры палубы. Увеличьте расстояние."
			profile.append([t,top_of(f)])
		edit.foredeck=[i,profile]
	return ""

func _apply():
	if apply_button.disabled or frames!=yard.e.hull.frames.slice(count-3): return
	yard.e._edit_plan(edit)

func _draw():
	if shaped.is_empty(): return
	draw_rect(Rect2(Vector2.ZERO,size),Color("0d1e2b"))
	var w:=size.x-28.
	drawing_scale=w/size_m
	for plan in [false,true]:
		var offset:=123. if plan else 76.
		var depth:=maxf(top_of(frames[2]),top_of(shaped[2]))-low
		var beam:=2.*absf(frames[0].section[5*(frames[0].section.size()/11)].x)
		var vscale:=minf(drawing_scale,61./maxf(0.01,beam if plan else depth))
		for shape in [frames,shaped]:
			var edge:=PackedVector2Array()
			var other:=PackedVector2Array()
			for f in shape:
				var x: float=14.+(f.station-frames[0].station)*drawing_scale
				var half:=absf(float(f.section[5*(f.section.size()/11)].x))
				edge.append(Vector2(x,offset-vscale*(half if plan else top_of(f)-low)))
				other.append(Vector2(x,offset+vscale*(half if plan else low-f.section[0].y)))
			if not plan and is_same(shape,shaped): grip=other[1]
			other.reverse()
			edge.append_array(other)
			draw_polyline(edge,GOLD if is_same(shape,shaped) else Color("829aad"),2.,true)
	if style.selected!=3: draw_circle(grip,6.,Color("56d8bd"))
	draw_line(Vector2(10,85),Vector2(size.x-10,85),Color("294359"))

func _gui_input(event):
	if style.selected==3: return
	if event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_LEFT:
		dragging=event.pressed and grip.distance_to(event.position)<17.
		if dragging: accept_event()
	if event is InputEventMouseMotion and dragging:
		if not event.button_mask&MOUSE_BUTTON_MASK_LEFT:
			dragging=false
			return
		yard.fields.run.value=(size.x-14.-event.position.x)/drawing_scale
		accept_event()
