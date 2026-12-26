extends RefCounted
## По палубе можно идти в обе стороны, даже если бимсы ставили вразнобой.
static func show_beam(y,id:int) -> bool:
	var beams:Dictionary=y.stage.model.beams
	var path:Dictionary=beams.get(str(id),{})
	if path.is_empty(): return false
	var links:Array=y.e.hull.get("bindings",[]).filter(func(link):return link.kind=="arch")
	var index:=links.find_custom(func(link):return link.id==id)
	if index<0: return false
	var seat:Dictionary=links[index]
	var part:Dictionary=y.b._find(id)
	var row=y._line()
	y._button(row,"К набору",y._inspect.bind(-1))
	y._button(row,"К детали",func():y.b._fit_boxes([part]))
	y._button(row,"Удалить",func():
		y.b.ids=[id]
		y.b.erase()
		y.active_id=-1)
	y._note("%s №%d   ·   %s"%[part.name,id,y.e.hull.decks[seat.deck].name],y.GOLD)
	var previous:=-1
	var following:=-1
	var low:float=-INF
	var high:float=INF
	for link in links:
		if link.deck!=seat.deck or link.id==id: continue
		var other:Dictionary=beams.get(str(int(link.id)),{})
		if other.is_empty(): continue
		var x:float=other.center[0]
		if x<path.center[0] and x>low:
			previous=int(link.id)
			low=x
		if x>path.center[0] and x<high:
			following=int(link.id)
			high=x
	row=y._line()
	y._button(row,"← К корме",y._inspect.bind(previous)).disabled=previous<0
	y._button(row,"К носу →",y._inspect.bind(following)).disabled=following<0
	y._note("По дуге %.3f м   ·   %.1f кг"%[path.length,path.mass],Color("67dec9"))
	y.stage._lines(y.highlight,y.stage.model.DeckBeam.outline(path,part.size[2]*0.01),y.GOLD,true)
	y._field("X","Центр X",path.center[0],-1500.,1500.,0.005)
	y._frame_binding("X")
	y._field("width_cm","Ширина",part.size[0],2,200,1).suffix="см"
	y._field("height_cm","Высота",part.size[2],3,400,1).suffix="см"
	var gauge:SpinBox=y._field("gauge_mm","Стенка и полки",part.get("gauge_mm",6),1,100,1)
	gauge.suffix="мм"
	gauge.get_parent().visible=part.material!="wood"
	var stock:OptionButton=y._menu(["Сталь","Дерево","Алюминий"],func(i):gauge.get_parent().visible=i!=1,y.b.STOCK.find(part.material))
	if seat.knee_cm>0:
		stock.set_item_disabled(1,true)
		stock.get_popup().set_item_tooltip(1,"Сначала снимите металлические кницы.")
	y._button(y.form,"Применить",_apply.bind(y,id,stock),true)
	y._button(y.form,"Привязка и кницы   ·   %d см"%seat.knee_cm,func():
		y._show_bindings(true)
		await y.get_tree().process_frame
		if y.binding_tool: y.binding_tool.focus_member(id))
	if y.b.report.visible: y._note(y.b.report.text)
	return true

static func _apply(y,id:int,stock:OptionButton):
	var data:Dictionary=y.b.data.duplicate(true)
	for part in data.blocks:
		if part.id!=id: continue
		part.material=y.b.STOCK[stock.selected]
		part.gauge_mm=int(y._v("gauge_mm"))
		part.at[2]+=part.size[2]-int(y._v("height_cm"))
		part.size[2]=int(y._v("height_cm"))
		part.size[0]=int(y._v("width_cm"))
		part.at[0]=roundi(y._v("X")*100.-part.size[0]*0.5)
		y.b._commit(data)
		return
