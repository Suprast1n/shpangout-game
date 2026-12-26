extends Control
## Два вида одной правки. Применяется как групповое перемещение точек
## сечений. Все поперечные координаты заданы в метрах от ДП.
const NAMES=["Клиперная · со свесом","Крейсерская","Транцевая"]
# Подъём киля в долях высоты, полнота крайнего сечения, резкость подъёма.
const SHAPES=[[80,14,4.4],[53,6,3.2],[41,82,2.05]]
var before: Array
var after: Array
var yard
var style: OptionButton
var apply_button: Button
var boundary: Label
var clearance: Label
var overhang: Vector2
var shoulder: Vector2
var drag:=-1
var start: Vector2
var initial_value: float
var handle_index:=1

static func join(frames: Array) -> int:
	# Физическая четверть длины, даже при неравномерной расстановке.
	var length: float=frames[-1].station-frames[0].station
	var best:=0
	for i in range(1,frames.size()):
		var t: float=(frames[i].station-frames[0].station)/length
		if t>0.5: break
		if best==0 or absf(t-0.25)<absf((frames[best].station-frames[0].station)/length-0.25):
			best=i
	return best

static func outline(frames: Array, end: int, kind: int, rise: float, breadth: float, counter:=1., rounding:=1.) -> Array:
	# Строим от неизменяемого опорного сечения, чтобы повторная смена
	# шаблона не накапливала деформации и работала после дробления рёбер.
	if end<1: return []
	var result:=frames.slice(0,end+1,1,true)
	var support: Array=frames[end].section
	var base: float=support[0].y
	var depth:=0.
	for p in support: depth=maxf(depth,p.y-base)
	if depth<=0.: return []
	for i in end:
		var t: float=(frames[i].station-frames[0].station)/(frames[end].station-frames[0].station)
		var lift:=rise*pow(1.-t,SHAPES[kind][2]/counter)
		# Независимое скругление в плане при фиксированных концах.
		var u:=pow(t,1./rounding)
		var sheer:=0.
		for p in frames[i].section: sheer=maxf(sheer,p.y-base)
		if sheer<=0. or frames[i].section.size()!=support.size(): return []
		for j in support.size():
			var p: Dictionary=support[j]
			var h: float=(p.y-base)/depth
			var width: float
			match kind:
				0:
					# Свес и развал над узким подзором.
					var flare:=lerpf(0.42,1.,smoothstep(0.,0.85,h))
					width=lerpf(breadth,1.,1.-pow(1.-u,2.2))*lerpf(flare,1.,smoothstep(0.,1.,t))
				1:
					# Округление в плане, более полный подводный объём.
					width=lerpf(breadth,1.,sqrt(u*(2.-u)))
				_:
					width=lerpf(breadth,1.,u*(1.3-0.3*u))
			var point: Dictionary=result[i].section[j]
			point.x=p.x*width
			point.y=base+sheer*lerpf(lift,1.,h)
	return result

static func command(shaped: Array) -> Dictionary:
	var points: Array=[]
	for i in range(shaped.size()-1):
		for j in shaped[i].section.size():
			var p: Dictionary=shaped[i].section[j]
			points.append([i,j,p.x,p.y])
	return {"kind":"section_drag","frame":0,"points":points}

static func initial(hull: Dictionary, kind: int) -> Dictionary:
	var options: Array=SHAPES[kind]
	return command(outline(hull.frames,join(hull.frames),kind,options[0]*0.01,options[1]*0.01))

func setup(y):
	yard=y
	var frames: Array=y.e.hull.frames
	var end:=join(frames)
	before=frames.slice(0,end+1)
	style=y._menu(NAMES,_choose,y.stern_kind)
	custom_minimum_size.y=136
	y.form.add_child(self)
	var lift: SpinBox=y._field("lift","Подъём киля",y.lift,0,92,1)
	var width: SpinBox=y._field("breadth","Ширина среза",y.breadth,3,110,1)
	lift.suffix="%"
	width.suffix="%"
	lift.tooltip_text="Доля высоты борта у кормы"
	width.tooltip_text="Доля ширины опорного сечения у верхней кромки"
	if end>1:
		handle_index=maxi(1,roundi(end*0.25))
		var curve: SpinBox=y._field("counter","Свес",y.counter,50.,160.,1.)
		var arc: SpinBox=y._field("rounding","Округлость",y.rounding,50.,160.,1.)
		curve.suffix="%"
		arc.suffix="%"
		curve.tooltip_text="Протяжённость подъёма днища относительно шаблона"
		arc.tooltip_text="Полнота плеча кормы относительно шаблона"
		tooltip_text="Тяните слева вдоль корпуса, справа поперёк"
		mouse_default_cursor_shape=CURSOR_CROSS
		curve.value_changed.connect(_preview)
		arc.value_changed.connect(_preview)
	boundary=y._note("")
	clearance=y._note("",Color("ffb07d"))
	apply_button=y._button(y.form,"Применить корму",_apply,true)
	y._button(y.form,"Вернуться к корпусу",y._show_stern.bind(false))
	lift.value_changed.connect(_preview)
	width.value_changed.connect(_preview)
	_preview()

func _choose(i: int):
	yard.stern_kind=i
	if yard.fields.has("counter"):
		yard.fields.counter.set_value_no_signal(100.)
		yard.fields.rounding.set_value_no_signal(100.)
	yard.fields.lift.set_value_no_signal(SHAPES[i][0])
	yard.fields.breadth.set_value_no_signal(SHAPES[i][1])
	_preview()

func _preview(_value:=0.):
	yard.lift=yard._v("lift")
	yard.breadth=yard._v("breadth")
	if yard.fields.has("counter"):
		yard.counter=yard._v("counter")
		yard.rounding=yard._v("rounding")
	after=outline(before,before.size()-1,yard.stern_kind,yard.lift*0.01,yard.breadth*0.01,yard.counter*0.01,yard.rounding*0.01)
	apply_button.disabled=after.is_empty()
	boundary.text="Замена сечений 1–%d до X = %.2f м. Нос сохраняется."%[before.size()-1,before[-1].station]
	if after.is_empty(): boundary.text="Проверьте высоту и число точек на корме."
	clearance.visible=not after.is_empty() and prop_risk(after,yard.b.data.blocks)
	clearance.text="Проверьте зазор над винтом. Поднимите киль или сместите винт."
	queue_redraw()

# Прикидка по продольному профилю над центральным винтом.
# Контролируем всю длину его габарита, включая изломы между станциями.
static func prop_risk(frames: Array, items: Array) -> bool:
	for item in items:
		if item.kind!="propeller" or item.at[1]>0 or item.at[1]+item.size[1]<0: continue
		var highest: float=(item.at[2]+item.size[2])*0.01
		for i in range(1,frames.size()):
			var a: Dictionary=frames[i-1]
			var b: Dictionary=frames[i]
			var left:=maxf(a.station,item.at[0]*0.01)
			var right:=minf(b.station,(item.at[0]+item.size[0])*0.01)
			if right<left: continue
			for x in [left,right]:
				var t:=inverse_lerp(a.station,b.station,x)
				if lerpf(a.section[0].y,b.section[0].y,t)<=highest: return true
	return false

func _apply():
	if after.is_empty(): return
	# Не применять старый предпросмотр между Ctrl+Z и обновлением панели.
	if before!=yard.e.hull.frames.slice(0,before.size()): return
	yard.e._edit_plan(command(after))

func _draw():
	draw_rect(Rect2(Vector2.ZERO,size),Color("0d1e2b"))
	if after.is_empty(): return
	var beam:=0.
	var bottom:=INF
	var top:=-INF
	for family in [before,after]:
		for frame in family:
			for p in frame.section:
				beam=maxf(beam,absf(p.x))
				bottom=minf(bottom,p.y)
				top=maxf(top,p.y)
	var length: float=before[-1].station-before[0].station
	var scale_m:=minf((size.x*0.5-20.)/length,89./maxf(top-bottom,2.*beam))
	for plan in [false,true]:
		var y:=52.
		var origin: float=size.x*(0.75 if plan else 0.25)-length*scale_m*0.5
		draw_string(get_theme_default_font(),Vector2(size.x*0.5 if plan else 0.,121),"Сверху" if plan else "Сбоку",HORIZONTAL_ALIGNMENT_CENTER,size.x*0.5,14,Color("bdd4e0"))
		for family in [before,after]:
			var edge:=PackedVector2Array()
			var other:=PackedVector2Array()
			for frame in family:
				var high:=-INF
				var low:=INF
				for p in frame.section:
					var v: float=p.x if plan else p.y-0.5*(bottom+top)
					high=maxf(high,v)
					low=minf(low,v)
				var x: float=origin+(frame.station-family[0].station)*scale_m
				edge.append(Vector2(x,y-high*scale_m))
				other.append(Vector2(x,y-low*scale_m))
			if is_same(family,after) and after.size()>2:
				if plan:
					shoulder=edge[handle_index]
				else:
					var height:=lerpf(other[0].y,other[-1].y,0.5)
					overhang=other[0]
					for i in range(1,other.size()):
						if other[i].y>height:
							overhang=other[i-1].lerp(other[i],inverse_lerp(other[i-1].y,other[i].y,height))
							break
			edge.reverse()
			edge.append_array(other)
			draw_polyline(edge,Color("829aad") if is_same(family,before) else Color("f1c781"),2.,true)

	if after.size()>2:
		draw_circle(overhang,5.,Color("56d8bd"))
		draw_circle(shoulder,5.,Color("56d8bd"))

func _gui_input(event):
	if after.size()<3: return
	if event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_LEFT:
		drag=-1
		if event.pressed:
			start=event.position
			if start.distance_to(overhang)<15.: drag=0
			if start.distance_to(shoulder)<15.: drag=1
			if drag>=0:
				initial_value=yard.counter if drag==0 else yard.rounding
				accept_event()
	if event is InputEventMouseMotion and drag>=0:
		if not event.button_mask&MOUSE_BUTTON_MASK_LEFT:
			drag=-1
			return
		var delta: Vector2=event.position-start
		if drag==0:
			yard.fields.counter.value=initial_value+2.*delta.x
		else:
			yard.fields.rounding.value=initial_value-2.*delta.y
		accept_event()
