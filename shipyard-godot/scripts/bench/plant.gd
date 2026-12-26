extends RefCounted
## Примерка отдельными деталями. В историю попадает только подтверждённая установка.
const Parts=preload("res://scripts/bench/yard_parts.gd")
var y
var saved:String
var deck:OptionButton
var mode:OptionButton
var ports:OptionButton
var centers:Array[Vector2]=[]
var bins:OptionButton
var info:Label
var apply:Button
var timer:=Timer.new()
var command:Dictionary={}
var report:Dictionary={}
var proposed:Array=[]
var isolate:CheckBox
var before:Dictionary={}
var first:=1

func setup(yard):
	y=yard
	saved=y.e.canonical
	y._note("КОТЕЛЬНАЯ И ФУНДАМЕНТЫ",y.GOLD)
	var actions=y._line()
	y._button(actions,"Назад",y._show_plant.bind(false))
	var decks:Array=y.e.hull.get("decks",[])
	if decks.is_empty():
		timer.free()
		y._note("Сначала уложите настил под оборудование.")
		y._button(y.form,"К палубам",y.open_page.bind(2))
		return
	for p in y.b.data.blocks: first=maxi(first,int(p.id)+1)
	for key in ["target","yaw","pitch","extent"]: before[key]=y.stage.get(key)
	apply=y._button(actions,"Установить",install,true)
	apply.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	timer.one_shot=true
	timer.wait_time=0.18
	timer.timeout.connect(preview)
	y.form.add_child(timer)
	mode=y._menu(["Котёл с дымоходом","Паровая машина","Конденсатор"],change_mode)
	var low:=0
	for i in decks.size():
		if decks[i].edge_z[1]<decks[low].edge_z[1]: low=i
	deck=y._menu(decks.map(func(d):return "Опора · %s  /  %.2f м"%[d.name,d.edge_z[1]]),changed,low)
	var entries:=["Положение вручную"]
	var best:=0
	var high_count:=0
	for d in decks:
		for h in d.get("shafts",[]):
			var center:=Vector2(h.x[0]+h.x[1],h.y[0]+h.y[1])*0.5
			if centers.has(center): continue
			centers.append(center)
			var count:=0
			var blocked:=false
			for floor_ in decks:
				var found:bool=floor_.get("shafts",[]).any(func(a):return a.x[0]<=center.x and a.x[1]>=center.x and a.y[0]<=center.y and a.y[1]>=center.y)
				if floor_==decks[low]: blocked=found
				elif found: count+=1
			if not blocked and count>high_count:
				high_count=count
				best=centers.size()
			entries.append("Шахта  /  X %.2f    Y %.2f"%[center.x,center.y])
	ports=y._menu(entries,align,best)
	isolate=CheckBox.new()
	isolate.text="Показать только установку"
	isolate.button_pressed=true
	isolate.toggled.connect(func(_on):y.layers())
	y.form.add_child(isolate)
	info=y._note("")
	var row=y._line()
	y._button(row,"К машине",focus.bind(false))
	y._button(row,"Весь узел",focus.bind(true))
	y._field("X","Центр X",0.)
	y._field("Y","От оси Y",0.)
	y._field("bed","Фундамент",0.24,0.10,1.)
	y._field("height","Высота машины",2.3,0.8,5.)
	y._field("diam","Дымоход Ø",1.20,0.2,2.4)
	y._field("stack","Над бортом",5.5,0.5,35.)
	bins=y._menu(["Два бункера","Только левый","Только правый","Без бункеров"],change_bins)
	for key in ["port","starboard"]:
		y._field(key,"Левый" if key=="port" else "Правый",75.,0.,100.,1.).suffix="%"
	y._note("Для трубы нужен свободный проход через все настилы. Вырезы создайте в «Набор → Шахта…». После монтажа каждую деталь можно менять отдельно.")
	for key in y.fields:
		y.fields[key].value_changed.connect(changed)
		if key in ["X","Y"]:
			y.fields[key].value_changed.connect(func(_n):ports.select(0))
	align(best)
	preview()
	if not proposed.is_empty():
		y.stage.yaw=-1.12
		y.stage.pitch=0.46
		focus(false)

func align(i:int):
	if i>0:
		y.fields.X.value=centers[i-1].x
		y.fields.Y.value=centers[i-1].y
		ports.select(i)
	changed()

func change_bins(i:int):
	y.fields.port.get_parent().visible=bins.visible and i in [0,1]
	y.fields.starboard.get_parent().visible=bins.visible and i in [0,2]
	changed()

func change_mode(i:int):
	bins.visible=i==0
	ports.visible=i==0
	y.fields.height.value=[2.3,3.2,1.4][i]
	for key in ["diam","stack"]: y.fields[key].get_parent().visible=i==0
	change_bins(bins.selected)

func changed(_v=0):
	apply.disabled=true
	timer.start()

func focus(all:bool):
	if proposed.is_empty(): return
	y.b._fit_boxes(proposed if all else proposed.filter(func(p):return p.kind not in ["stack","uptake"]))

func close(restore:bool):
	if is_instance_valid(timer): timer.stop()
	if restore and not before.is_empty():
		for key in before: y.stage.set(key,before[key])
		y.stage._camera()

func part(kind:String,x:float,v:float,z:float,dims:Array)->Dictionary:
	var p:=Parts.item(first+proposed.size(),kind,x,v,z,dims)
	proposed.append(p)
	return p

func preview():
	if saved!=y.e.canonical: return
	timer.stop()
	proposed=[]
	report={}
	apply.disabled=true
	var x:float=y._v("X")
	var v:float=y._v("Y")
	var z:float=y.e.hull.decks[deck.selected].edge_z[1]
	var bed:float=y._v("bed")
	var machine:String=["boiler","steamengine","condenser"][mode.selected]
	var dims:Array=Parts.TYPES[machine].slice(1,4)
	dims[2]=y._v("height")
	var length:float=dims[0]+0.24
	var offset:float=roundf(dims[1]*32.)/100.
	for side in [-1,1]:
		var rail:=part("girder",x,v+side*offset,z,[length,0.18,bed])
		rail.name="Фундамент · продольная балка"
		rail.gauge_mm=12
	for n in [-1,0,1]:
		var brace:=part("beam",x+n*(length/2.-0.09),v,z,[0.18,2.*offset-0.18,bed])
		brace.name="Фундамент · поперечная связь"
		brace.gauge_mm=10
	part(machine,x,v,z+bed,dims)
	if mode.selected==0:
		var top:float=ceilf(y.e._depth()*100.)/100.
		var bottom:float=z+bed+dims[2]
		var dia:float=y._v("diam")
		if top-bottom<0.10-0.00001:
			proposed=[]
			info.text="Недостаточно места над котлом. Выберите настил ниже."
			info.add_theme_color_override("font_color",Color("ffa77a"))
			y.layers()
			return
		part("uptake",x,v,bottom,[dia,dia,top-bottom])
		part("stack",x,v,top,[dia,dia,y._v("stack")])
		for side in [-1,1]:
			if bins.selected==3 or (bins.selected==1 and side==1) or (bins.selected==2 and side==-1): continue
			var box:=part("bunker",x,v+side*2.7,z,[3.6,1.2,1.9])
			box.coal_pct=int(y._v("port" if side<0 else "starboard"))
			box.name="Угольный бункер · "+("ЛБ" if side<0 else "ПБ")
	var data:Dictionary=y.b.data.duplicate(true)
	data.blocks.append_array(proposed)
	command={"kind":"workbench","data":data,"mount_from":first,"mount_deck":deck.selected}
	var result:String=y.e.ship.edit_blueprint(saved,JSON.stringify(command))
	if result.is_empty():
		info.text=y.e.ship.last_error()
		info.add_theme_color_override("font_color",Color("ffa77a"))
		proposed=[]
	else:
		report=JSON.parse_string(y.e.ship.plant_report(result,first))
		info.add_theme_color_override("font_color",Color("68ded6"))
		info.text="Всего %.2f т   ·   уголь %.2f т\nЦТ узла   Y %+.2f м   Z %.2f м"%[report.mass/1000.,report.coal/1000.,report.cg[1],report.cg[2]]
		apply.disabled=false
	y.layers()

func install():
	if apply.disabled or saved!=y.e.canonical:return
	y.e._edit_plan(command)
	if saved!=y.e.canonical:
		y.e._status.text="Монтаж завершён. Ctrl+Z снимет весь комплект."
