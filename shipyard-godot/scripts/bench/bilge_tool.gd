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
var connection:OptionButton
var joints:Array=[]
var junction:Array=[]
var branch:OptionButton
var routes:Array=[]
var tap:CheckBox
var actions:HBoxContainer
var delete_branch:Button
var index_route:=0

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
	for link in data.links:
		if link.has("bilge") and link.bilge.has("manifold"):
			var at:Array=link.bilge.manifold.junction_cm
			if not joints.has(at): joints.append(at)
	var options:=["Прямая труба","+ Своя коробка"]
	for i in joints.size():
		var at:Array=joints[i]
		options.append("Коробка %d  ·  X %.2f  Y %.2f"%[i+1,at[0]*0.01,at[1]*0.01])
	connection=y._menu(options,_connect_box)
	branch=y._menu(["Ветвь 1"],_choose_branch)
	actions=y._line()
	y._button(actions,"+ Приёмник",_add_branch)
	delete_branch=y._button(actions,"Убрать ветвь",_drop_branch)
	tap=CheckBox.new()
	tap.text="Клапан ветви открыт"
	y.form.add_child(tap)
	tap.toggled.connect(_preview)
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
	opened.text="Включить насос при спуске"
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
	var primary:Array=profile.get("via_cm",[[x,cross,z+37],[x,cross,z+14],[x+130,cross,z+14],[x+130,cross,z+1]]).duplicate(true)
	opened.set_pressed_no_signal(profile.get("open",false))
	var m:Dictionary=profile.get("manifold",{})
	routes=[{"via_cm":primary,"diameter_mm":profile.get("diameter_mm",120),"open":m.get("open",true)}]
	routes.append_array(m.get("branches",[]).duplicate(true))
	junction=m.get("junction_cm",[]).duplicate()
	connection.select(0 if junction.is_empty() else 2+joints.find(junction))
	_choose_branch(0)

func _connect_box(i:int):
	for j in joints.size():
		connection.set_item_text(2+j,"Коробка %d  ·  X %.2f  Y %.2f"%[j+1,joints[j][0]*0.01,joints[j][1]*0.01])
	if i==0: junction=[]
	elif i==1:
		var mid:=MeshLine.center(_pump())*100.
		junction=[roundi(mid.x),0,roundi(mid.z)]
		if absf(mid.y)<5.: junction[1]=50
		while joints.has(junction): junction[0]+=25
	else: junction=joints[i-2].duplicate()
	_choose_branch(0)

func _choose_branch(i:int):
	index_route=i
	var enabled:=not junction.is_empty()
	branch.visible=enabled
	actions.visible=enabled
	tap.visible=enabled
	delete_branch.disabled=routes.size()==1
	connection.set_item_disabled(0,routes.size()>1)
	branch.clear()
	for k in routes.size(): branch.add_item("Ветвь %d  ·  Ø %d мм"%[k+1,routes[k].diameter_mm])
	branch.select(i)
	via=routes[i].via_cm
	dia.set_value_no_signal(routes[i].diameter_mm)
	tap.set_pressed_no_signal(routes[i].open)
	_points(via.size()-1)

func _add_branch():
	if routes.size()>=16: return
	var extra:Dictionary=routes[index_route].duplicate(true)
	extra.open=false
	for v in extra.via_cm: v[1]=-v[1]
	while routes.any(func(r):return r.via_cm[-1]==extra.via_cm[-1]):
		for v in extra.via_cm: v[0]+=50
	routes.append(extra)
	_choose_branch(routes.size()-1)

func _drop_branch():
	if routes.size()<=1: return
	routes.remove_at(index_route)
	_choose_branch(0)

func _origin()->Vector3:
	return MeshLine.center(_pump()) if junction.is_empty() else MeshLine.xyz(junction)

func _points(index:int):
	point.clear()
	for i in via.size():
		point.add_item("Приёмник · нижняя кромка" if i==via.size()-1 else "Колено №%d"%(i+1))
	if not junction.is_empty(): point.add_item("Коробка · место соединения")
	point.select(index)
	_select(index)

func _select(i:int):
	var at:Array=junction if i==via.size() else via[i]
	for axis in 3:
		coords[axis].set_value_no_signal(at[axis]*0.01)
		coords[axis].editable=true
	remove.disabled=i>=via.size()-1
	_preview()

func _move(_value:=0.):
	if not coords[0].editable: return
	var at:=coords.map(func(field):return roundi(field.value*100.))
	if point.selected==via.size():
		junction=at
		if connection.selected>=2:
			connection.set_item_text(connection.selected,"Коробка %d  ·  X %.2f  Y %.2f"%[connection.selected-1,at[0]*0.01,at[1]*0.01])
	else: via[point.selected]=at
	_preview()

func _pick(pixel:Vector2):
	if not coords[0].editable: return
	var hit=y.stage._point(pixel,2,coords[2].value*100.)
	if hit==null: return
	coords[0].set_value_no_signal(hit.x*0.01)
	coords[1].set_value_no_signal(hit.y*0.01)
	_move()

func _insert():
	if via.size()>=64 or point.selected==via.size(): return
	var i:=point.selected
	var start:=_origin() if i==0 else MeshLine.xyz(via[i-1])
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
	if connection.selected>=2 and junction!=joints[connection.selected-2]:
		result=result.duplicate(true)
		for other in result:
			if other.has("bilge") and other.bilge.has("manifold") and other.bilge.manifold.junction_cm==joints[connection.selected-2]:
				other.bilge.manifold.junction_cm=junction.duplicate()
	var pipe:={"via_cm":routes[0].via_cm,"diameter_mm":routes[0].diameter_mm,"open":opened.button_pressed}
	if not junction.is_empty():
		pipe.manifold={"junction_cm":junction,"open":routes[0].open,"branches":routes.slice(1)}
	result.append({"a":b.id,"b":source,"channel":"steam","bilge":pipe.duplicate(true)})
	return result

func _preview(_value=null):
	if not is_instance_valid(apply): return
	var b:=_pump()
	routes[index_route].diameter_mm=int(dia.value)
	routes[index_route].open=tap.button_pressed
	branch.set_item_text(index_route,"Ветвь %d  ·  Ø %d мм"%[index_route+1,dia.value])
	var length:=MeshLine.center(b).distance_to(_origin())
	apply.disabled=not junction.is_empty() and length<0.049999
	for k in routes.size():
		var prev:=_origin()
		for xyz in routes[k].via_cm:
			var p:=MeshLine.xyz(xyz)
			var d:=prev.distance_to(p)
			if d<0.049999: apply.disabled=true
			if k==index_route: length+=d
			prev=p
	info.text="Между точками нужно 5 см" if apply.disabled else "Всасывание  %.2f м  ·  Ø %d мм"%[length,dia.value]
	if not junction.is_empty() and point.selected==via.size() and not apply.disabled:
		info.text="Сдвиг коробки меняет все её подводы"
	var blocks:Array=y.stage.blocks.duplicate()
	if pump.selected==pumps.size(): blocks.append(b)
	var links:=_links(b)
	y.stage.model.sync(blocks,y.stage.cut,{},links)
	y.stage.model.bilges.mark(b.id,point.selected,index_route)

func _apply():
	if saved!=y.e.canonical: return
	var data:Dictionary=y.b.data.duplicate(true)
	var b:=_pump()
	if pump.selected==pumps.size(): data.blocks.append(b)
	data.links=_links(b)
	y.b._commit(data)
	if saved!=y.e.canonical: y._show_pipes(false)
