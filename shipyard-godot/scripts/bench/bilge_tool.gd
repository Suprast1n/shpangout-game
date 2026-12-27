extends RefCounted
## Отдельная паровая помпа. Черновик включает насос, всасывающую линию и связь с котлом.
const Parts=preload("res://scripts/bench/yard_parts.gd")
const MeshLine=preload("res://scripts/bench/bilge_mesh.gd")
var y
var saved:String
var pumps:Array=[]
var boilers:Array
var pump:OptionButton
var boiler:OptionButton
var point:OptionButton
var coords:Array[SpinBox]=[]
var pos:Array[SpinBox]=[]
var dia:SpinBox
var opened:CheckBox
var via:Array
var info:Label
var apply:Button
var remove:Button
var serial:=1

func setup(yard):
	y=yard
	saved=y.e.canonical
	y._button(y.form,"‹  Механизмы",y._show_pipes.bind(false))
	var data:Dictionary=y.b.data
	boilers=data.blocks.filter(func(b):return b.kind=="boiler" and b.active)
	if boilers.is_empty() or not data.blocks.any(func(b):return b.kind=="bunker" and b.active):
		y._note("Для парового насоса установите котёл и угольный бункер.")
		return
	var entries:=[]
	for b in data.blocks:
		serial=maxi(serial,int(b.id)+1)
		if b.kind!="pump" or not b.active: continue
		if data.links.any(func(l):return b.id in [l.a,l.b] and l.channel in ["fluid","power"]): continue
		pumps.append(b)
		entries.append("Насос №%d"%b.id)
	entries.append("+ Новый паровой насос")
	pump=y._menu(entries,_load)
	boiler=y._menu(boilers.map(func(b):return "Пар от котла №%d"%b.id),Callable())
	boiler.item_selected.connect(_preview)
	for i in 3:
		var field:SpinBox=y._field("mount%d"%i,["Насос X","Насос Y","Основание Z"][i],0.,0. if i==2 else -1500.)
		field.value_changed.connect(_preview)
		pos.append(field)
	dia=y._field("bilge_d","Труба, мм",120.,30.,250.,1.)
	dia.value_changed.connect(_preview)
	point=y._menu(["Приёмник"],_select)
	for i in 3:
		var field:SpinBox=y._field("pickup%d"%i,["X  ·  к носу","Y  ·  вправо","Z  ·  высота"][i],0.,0. if i==2 else -1500.)
		field.value_changed.connect(_move)
		coords.append(field)
	var row:HBoxContainer=y._line()
	y._button(row,"+ Колено",_insert)
	remove=y._button(row,"Удалить",_remove)
	opened=CheckBox.new()
	opened.text="Открыть при спуске"
	y.form.add_child(opened)
	opened.toggled.connect(_preview)
	info=y._note("",y.GOLD)
	apply=y._button(y.form,"Установить осушение",_apply,true)
	y._note("ЛКМ ставит приёмник или колено на высоте Z. Чем выше приёмник над настилом, тем больше воды останется. Управление в рейсе — «Живучесть».")
	y.stage.placement=_pick
	_load(0)

func _load(index:int):
	var seed:Dictionary=boilers[0]
	var base:=MeshLine.xyz(seed.at)
	var pump_pos:=Vector3(base.x-1.8,base.y+seed.size[1]*0.0035,base.z)
	var profile:Dictionary={}
	var source:int=seed.id
	if index<pumps.size():
		var b:Dictionary=pumps[index]
		pump_pos=MeshLine.xyz(b.at)+MeshLine.xyz(b.size)*Vector3(0.5,0.5,0.)
		for l in y.b.data.links:
			if l.has("bilge") and b.id in [l.a,l.b]:
				profile=l.bilge
				source=l.a if l.b==b.id else l.b
	for i in boilers.size():
		if source==boilers[i].id: boiler.select(i)
	for i in 3:
		pos[i].editable=index==pumps.size()
		pos[i].set_value_no_signal(pump_pos[i])
	var side:=1 if pump_pos.y>0. else -1
	var x:=roundi(pump_pos.x*100.)
	var cross:=roundi(pump_pos.y*100.)+side*100
	var z:=roundi(pump_pos.z*100.)
	via=profile.get("via_cm",[[x,cross,z+37],[x,cross,z+14],[x+130,cross,z+14],[x+130,cross,z+1]]).duplicate(true)
	opened.set_pressed_no_signal(profile.get("open",false))
	dia.set_value_no_signal(profile.get("diameter_mm",120))
	_points(via.size()-1)

func _points(index:int):
	point.clear()
	for i in via.size():
		point.add_item("Приёмник · нижняя кромка" if i==via.size()-1 else "Колено №%d"%(i+1))
	point.select(index)
	_select(index)

func _select(i:int):
	for axis in 3: coords[axis].set_value_no_signal(via[i][axis]*0.01)
	remove.disabled=i==via.size()-1
	_preview()

func _move(_value:=0.):
	via[point.selected]=coords.map(func(field):return roundi(field.value*100.))
	_preview()

func _pick(pixel:Vector2):
	var hit=y.stage._point(pixel,2,coords[2].value*100.)
	if hit==null: return
	coords[0].set_value_no_signal(hit.x*0.01)
	coords[1].set_value_no_signal(hit.y*0.01)
	_move()

func _insert():
	if via.size()>=64: return
	var i:=point.selected
	var start:=MeshLine.center(_pump()) if i==0 else MeshLine.xyz(via[i-1])
	var p:=start.lerp(MeshLine.xyz(via[i]),0.5)*100.
	via.insert(i,[roundi(p.x),roundi(p.y),roundi(p.z)])
	_points(i)

func _remove():
	var i:=point.selected
	if i>=via.size()-1: return
	via.remove_at(i)
	_points(i)

func _pump()->Dictionary:
	if pump.selected<pumps.size(): return pumps[pump.selected]
	var b:=Parts.item(serial,"pump",pos[0].value,pos[1].value,pos[2].value)
	b.name="Осушительный насос"
	return b

func _links(b:Dictionary)->Array:
	var source:int=boilers[boiler.selected].id
	var result:Array=y.b.data.links.filter(func(l):
		return not (b.id in [l.a,l.b] and (l.has("bilge") or (l.channel=="steam" and source in [l.a,l.b]))))
	result.append({"a":b.id,"b":source,"channel":"steam","bilge":{"via_cm":via.duplicate(true),"diameter_mm":int(dia.value),"open":opened.button_pressed}})
	return result

func _preview(_value=null):
	if not is_instance_valid(apply): return
	var b:=_pump()
	var prev:=MeshLine.center(b)
	var length:=0.
	apply.disabled=false
	for xyz in via:
		var p:=MeshLine.xyz(xyz)
		var d:=prev.distance_to(p)
		if d<0.049999: apply.disabled=true
		length+=d
		prev=p
	info.text="Между точками нужно 5 см" if apply.disabled else "Всасывание  %.2f м  ·  Ø %d мм"%[length,dia.value]
	var blocks:Array=y.stage.blocks.duplicate()
	if pump.selected==pumps.size(): blocks.append(b)
	var links:=_links(b)
	y.stage.model.sync(blocks,y.stage.cut,{},links)
	y.stage.model.bilges.mark(b.id,point.selected)

func _apply():
	if saved!=y.e.canonical: return
	var data:Dictionary=y.b.data.duplicate(true)
	var b:=_pump()
	if pump.selected==pumps.size(): data.blocks.append(b)
	data.links=_links(b)
	y.b._commit(data)
	if saved!=y.e.canonical: y._show_pipes(false)
