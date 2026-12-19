extends VBoxContainer
## Generate ordinary, individually editable workbench parts in centimetres.
const Grid := preload("res://scripts/bench/chunks.gd")
const Select := preload("res://scripts/bench/selection.gd")
const WALL := "c8d2d3"
const EDGE := "394e61"
const GLASS := "408eab"
const FLOOR := "87684e"
const T := 8
var bench
var fold: FoldableContainer
var fields := {}
var rails := CheckBox.new()
var roof := CheckBox.new()
var stairs := CheckBox.new()
enum Layer { FRAME, SKIN, TRIM, DECK, FLIGHT }
var replaced := []
const CUT_ONLY := 4
var opening := {}
var direction := OptionButton.new()
var layer := OptionButton.new()
var strip: Button
const TRIM := "b98a5f"
var stock := OptionButton.new()
var preview := Grid.new()
var info := Label.new()
var apply: Button
var parts := []
var at := Vector3i.ZERO
var placing := false

func _pair(a: String, b: String, defaults: Vector2i, minimum: Vector2i) -> void:
	var row := HBoxContainer.new()
	add_child(row)
	for i in 2:
		var col := VBoxContainer.new()
		col.size_flags_horizontal=SIZE_EXPAND_FILL
		row.add_child(col)
		var title: String=[a,b][i]
		bench._label(col,title.trim_suffix(", см"))
		var spin := SpinBox.new()
		bench._spin(col,spin,minimum[i],32 if title=="Окон на борт" else 100000,defaults[i],0.0 if title=="Окон на борт" else 0.01)
		spin.value_changed.connect(refresh)
		fields[title]=spin

func setup(host, tab: FoldableContainer) -> void:
	bench=host
	fold=tab
	bench.stage.viewport.add_child(preview)
	for title in ["1 · Настил и каркас","2 · Наружная обшивка","3 · Внутренняя отделка","Только палуба","Лестница в настиле"]:
		layer.add_item(title)
	layer.item_selected.connect(refresh)
	add_child(layer)
	bench._label(self,"Размеры от плоскости Z")
	_pair("Центр X","Центр Y",Vector2i.ZERO,Vector2i(-100000,-100000))
	_pair("Длина палубы","Ширина палубы",Vector2i(700,500),Vector2i(60,60))
	_pair("Длина рубки","Ширина рубки",Vector2i(500,260),Vector2i(150,140))
	_pair("Высота яруса","Скос в носу",Vector2i(240,0),Vector2i(210,0))
	_pair("Окон на борт","Трап снизу, см",Vector2i(3,240),Vector2i(0,210))
	_pair("Длина марша","Ширина",Vector2i(300,90),Vector2i(60,60))
	_pair("Подъём","Запас сбоку",Vector2i(240,0),Vector2i(30,0))
	for title in ["Подъём +X","Подъём −X","Подъём +Y","Подъём −Y","Только проём"]:
		direction.add_item(title)
	direction.item_selected.connect(refresh)
	add_child(direction)
	for title in ["Сталь","Дерево","Алюминий"]:
		stock.add_item(title)
	stock.item_selected.connect(refresh)
	add_child(stock)
	for pair in [[rails,"Боковые леера",true],[stairs,"Трап с нижнего яруса",false],[roof,"Крыша рубки",false]]:
		var check: CheckBox=pair[0]
		check.text=pair[1]
		check.button_pressed=pair[2]
		add_child(check)
		check.toggled.connect(refresh)
	info.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	add_child(info)
	var row := HBoxContainer.new()
	add_child(row)
	bench._button(row,"Указать центр",_locate)
	apply=bench._button(row,"Построить",_build)
	strip=bench._button(self,"Снять отделку яруса",_strip)
	bench._button(self,"Поднять Z на ярус",_raise)
	bench.elevation.value_changed.connect(refresh)
	visibility_changed.connect(refresh)
	preview.hide()

func _n(key: String) -> int:
	return int(fields[key].value)

func _raise() -> void:
	fields["Трап снизу, см"].value=_n("Высота яруса")
	layer.select(Layer.FRAME)
	bench.elevation.value+=_n("Высота яруса")
	refresh()

func _locate() -> void:
	placing=true
	info.text="ЛКМ на плоскости Z — центр. Esc — отмена."
	bench.stage.grab_focus()

func _input(event: InputEvent) -> void:
	if not placing:
		return
	if event is InputEventKey and event.pressed and event.keycode==KEY_ESCAPE:
		placing=false
		refresh()
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton and event.pressed and event.button_index==MOUSE_BUTTON_LEFT:
		var stage=bench.stage
		var pixel: Vector2=stage.get_local_mouse_position()
		if not Rect2(Vector2.ZERO,stage.size).has_point(pixel):
			placing=false
			refresh()
			return
		var pos=stage._point(pixel,2,stage.plane)
		if pos!=null:
			fields["Центр X"].set_value_no_signal(snappedf(pos.x,stage.step))
			fields["Центр Y"].set_value_no_signal(snappedf(pos.y,stage.step))
		placing=false
		refresh()
		get_viewport().set_input_as_handled()

func _part(title: String,x:int,y:int,z:int,l:int,w:int,h:int,color:String,kind:="block") -> void:
	if mini(l,mini(w,h))<=0:
		return
	parts.append({"id":parts.size()+1,"kind":kind,"at":Grid.array(at+Vector3i(x,y,z)),
		"size":[l,w,h],"axes":[1,2,3],"name":title,"active":false,"limit":90,
		"colors":[color,color,color,color,color,color],"glow":[false,false,false,false,false,false],
		"material":"wood" if kind=="decor" else bench.STOCK[stock.selected]})
	if kind in bench.PROFILES:
		parts.back().axes=bench.PROFILES[kind][0].duplicate()
		parts.back().gauge_mm=4

func _walls(x:int,y:int,l:int,w:int,h:int,rake:int,count:int) -> void:
	var top := h-T
	var sill := 85
	var lintel := top-25
	var end := x+l-rake-T
	for side in [y,y+w-T]:
		_part("Подоконная панель",x+T,side,T,end-x-T,T,sill,WALL)
		_part("Верхняя панель",x+T,side,T+lintel,end-x-T,T,top-lintel,WALL)
		var span := end-x-T
		var column := 14
		var last := x+T
		for i in count:
			var start := x+T+roundi(float(i)*span/count)
			var stop := x+T+roundi(float(i+1)*span/count)
			_part("Простенок",last,side,T+sill,start+column-last,T,lintel-sill,WALL)
			last=stop-column
			_part("Бортовое окно",start+column,side,T+sill,last-start-column,T,lintel-sill,GLASS,"window")
		_part("Простенок",last,side,T+sill,end-last,T,lintel-sill,WALL)
	var door := (w-92)>>1
	_part("Кормовая стенка",x,y,T,T,door,top,WALL)
	_part("Кормовая стенка",x,y+door+92,T,T,w-door-92,top,WALL)
	_part("Над проходом",x,y+door,T+200,T,92,top-200,WALL)
	# Keep adjacent strips in contact and share the same steps with collision and water.
	var bands := maxi(1,ceili(rake/4.0))
	for interval in [[0,sill],[sill,lintel],[lintel,top]]:
		var n := maxi(1,ceili(float(bands)*(interval[1]-interval[0])/top))
		for k in n:
			var z0 := roundi(lerpf(interval[0],interval[1],float(k)/n))
			var z1 := roundi(lerpf(interval[0],interval[1],float(k+1)/n))
			var front := x+l-T-roundi(float(rake)*z0/top)
			for side in [y,y+w-T]:
				_part("Скос борта",end,side,T+z0,front-end,T,z1-z0,WALL)
			if z0>=sill and z0<lintel:
				var half := (w-36)>>1
				_part("Стойка",front,y,T+z0,T,12,z1-z0,WALL)
				_part("Лобовое окно",front,y+12,T+z0,T,half,z1-z0,GLASS,"window")
				_part("Стойка",front,y+12+half,T+z0,T,12,z1-z0,WALL)
				_part("Лобовое окно",front,y+24+half,T+z0,T,w-36-half,z1-z0,GLASS,"window")
				_part("Стойка",front,y+w-12,T+z0,T,12,z1-z0,WALL)
			else:
				_part("Лобовая стенка",front,y,T+z0,T,w,z1-z0,WALL)

func _frame(x:int,y:int,l:int,w:int,h:int,count:int) -> void:
	# Two longitudinal girders directly above the posts. Cross beams sit between them.
	var span := l-2*T
	var bays := count if count>0 else ceili(span/160.0)
	for side in [y+T,y+w-2*T]:
		_part("Карлингс рубки",x+T,side,h-10,span,T,10,EDGE,"girder")
	for i in bays+1:
		var station := clampi(roundi(float(i)*span/bays)-4,0,span-T)
		for side in [y+T,y+w-2*T]:
			_part("Пиллерс рубки",x+T+station,side,T,T,T,h-T-10,EDGE,"pillar")
		_part("Бимс рубки",x+T+station,y+2*T,h-10,T,w-4*T,10,EDGE,"beam")

func _trim(x:int,y:int,l:int,w:int,h:int,count:int) -> void:
	# Keep the lining clear of the aft passage and the bands of glazing.
	var end := x+l-2*T
	var span := l-2*T
	var low := T+85
	var high := h-25
	for side in [y+2*T,y+w-2*T-2]:
		_part("Отделка борта",x+2*T,side,T,l-4*T,2,85,TRIM,"decor")
		_part("Отделка борта",x+2*T,side,high,l-4*T,2,15,TRIM,"decor")
		var last := x+2*T
		for i in count:
			var start := x+T+roundi(float(i)*span/count)+14
			_part("Отделка стойки",last,side,low,start-last,2,high-low,TRIM,"decor")
			last=x+T+roundi(float(i+1)*span/count)-14
		_part("Отделка стойки",last,side,low,end-last,2,high-low,TRIM,"decor")
	var door := (w-92)>>1
	for side in [y+2*T+2,y+door+92]:
		var stop := y+door if side<y+door else y+w-2*T-2
		_part("Отделка входа",x+2*T,side,T,2,stop-side,h-T-10,TRIM,"decor")
	_part("Отделка под окнами",end-2,y+2*T+2,T,2,w-4*T-4,85,TRIM,"decor")
	_part("Отделка над окнами",end-2,y+2*T+2,high,2,w-4*T-4,15,TRIM,"decor")

# Cut all intersecting floor panels in a copy. Keep the four strips disjoint.
func _flight() -> String:
	var run := _n("Длина марша")
	var width := _n("Ширина")
	var rise := _n("Подъём")
	var gap := _n("Запас сбоку")
	var along_x := direction.selected < 2 or direction.selected==CUT_ONLY
	var size := Vector2i(run,width) if along_x else Vector2i(width,run)
	var margin := Vector2i(0,gap) if along_x else Vector2i(gap,0)
	var center := Vector2i(_n("Центр X"),_n("Центр Y"))
	var origin := center-Vector2i(size.x>>1,size.y>>1)
	var hole := Rect2i(origin-margin,size+2*margin)
	var area := 0
	var thickness := 0
	for panel in bench.data.blocks:
		var low := Grid.xyz(panel.at)
		var dim := Grid.xyz(panel.size)
		if low.z!=bench.stage.plane or panel.kind not in ["block","solid"] or dim.z>30 or mini(dim.x,dim.y)<dim.z:
			continue
		var rect := Rect2i(low.x,low.y,dim.x,dim.y)
		var cut := rect.intersection(hole)
		if not cut.has_area():
			continue
		if thickness and dim.z!=thickness:
			return "Выберите настил одинаковой толщины."
		thickness=dim.z
		area+=cut.get_area()
		replaced.append(int(panel.id))
		for strip in [
			Rect2i(low.x,low.y,cut.position.x-low.x,dim.y),
			Rect2i(cut.end.x,low.y,rect.end.x-cut.end.x,dim.y),
			Rect2i(cut.position.x,low.y,cut.size.x,cut.position.y-low.y),
			Rect2i(cut.position.x,cut.end.y,cut.size.x,rect.end.y-cut.end.y)]:
			if strip.has_area():
				var piece: Dictionary=panel.duplicate(true)
				piece.id=parts.size()+1
				piece.at=[strip.position.x,strip.position.y,low.z]
				piece.size=[strip.size.x,strip.size.y,dim.z]
				parts.append(piece)
	if area!=hole.get_area():
		return "Совместите Z с низом верхнего настила. Весь проём должен лежать на настиле."
	for link in bench.data.links:
		if int(link.a) in replaced or int(link.b) in replaced:
			return "Сначала отсоедините связи настила."
	opening={"id":parts.size()+2,"kind":"block","at":[hole.position.x,hole.position.y,bench.stage.plane+thickness],
		"size":[hole.size.x,hole.size.y,1],"axes":[1,2,3],"material":"steel",
		"colors":[EDGE,EDGE,EDGE,EDGE,EDGE,EDGE],"glow":[false,false,false,false,false,false]}
	if direction.selected==CUT_ONLY:
		return ""
	at=Vector3i(origin.x,origin.y,bench.stage.plane+thickness-rise)
	if at.z<0:
		return "Низ марша выходит за границу стапеля."
	var flight := AABB(Vector3(at),Vector3(size.x,size.y,rise))
	for p in bench.data.blocks:
		if int(p.id) not in replaced and flight.intersects(AABB(Vector3(Grid.xyz(p.at)),Vector3(Grid.xyz(p.size)))):
			return "На пути марша есть деталь. Сместите центр."
	_part("Лестница",0,0,0,size.x,size.y,rise,TRIM if stock.selected==1 else EDGE,"stairs")
	parts.back().axes=[[1,2,3],[-1,-2,3],[2,-1,3],[-2,1,3]][direction.selected]
	return ""

func _generate() -> String:
	parts.clear()
	replaced.clear()
	if layer.selected==Layer.FLIGHT:
		return _flight()
	var l := _n("Длина палубы")
	var w := _n("Ширина палубы")
	var a := _n("Длина рубки")
	var b := _n("Ширина рубки")
	var h := _n("Высота яруса")
	var rake := _n("Скос в носу")
	var count := _n("Окон на борт")
	var rise := _n("Трап снизу, см")
	var run := ceili(rise*1.25)
	var x := (l-a)>>1
	var y := (w-b)>>1
	at=Vector3i(_n("Центр X")-(l>>1),_n("Центр Y")-(w>>1),bench.stage.plane)
	if l>bench.data.bounds[0] or w>bench.data.bounds[1] or at.z+h>bench.data.bounds[2] and layer.selected!=Layer.DECK:
		return "Размеры превышают границы верфи."
	if layer.selected!=Layer.DECK:
		if x<0 or y<(5 if rails.button_pressed and layer.selected==Layer.FRAME else 0):
			return "Увеличьте палубу или уменьшите рубку."
		if rake>mini(a-120,h-T) or a-rake-2*T<count*45:
			return "Уменьшите скос или число окон."
	if layer.selected==Layer.TRIM:
		_trim(x,y,a-rake,b,h,count)
		return ""
	if layer.selected==Layer.SKIN:
		_walls(x,y,a,b,h,rake,count)
		if roof.button_pressed:
			_part("Крыша",x,y,h,a-rake,b,T,EDGE)
		return ""
	if stairs.button_pressed:
		if at.z<rise or l<run+180 or (y if layer.selected!=Layer.DECK else w)<112:
			return "Для трапа нужна галерея от 112 см, длина от %d см и место снизу." % (run+180)
		var start := (l-run)>>1
		_part("Настил",0,100,0,l,w-100,T,FLOOR)
		_part("Настил",0,0,0,l,10,T,FLOOR)
		_part("Площадка",0,10,0,start,90,T,FLOOR)
		_part("Площадка",start+run,10,0,l-start-run,90,T,FLOOR)
		_part("Трап",start,10,T-rise,run,90,rise,EDGE,"stairs")
	else:
		_part("Настил",0,0,0,l,w,T,FLOOR)
	if layer.selected==Layer.FRAME:
		_frame(x,y,a-rake,b,h,count)
	if rails.button_pressed:
		for side in [0,w-5]:
			var bays := ceili(l/145.0)
			for i in bays+1:
				_part("Стойка леера",roundi(float(i)*(l-5)/bays),side,T,5,5,95,EDGE)
			_part("Поручень",0,side,T+95,l,5,5,EDGE)
	return ""

func refresh(_value=null) -> void:
	preview.visible=is_visible_in_tree() and not fold.folded and not bench.data.is_empty()
	if not preview.visible:
		placing=false
		return
	var flight := layer.selected==Layer.FLIGHT
	direction.visible=flight
	for title in ["Длина марша","Подъём"]:
		fields[title].get_parent().get_parent().visible=flight
	for title in ["Длина палубы","Длина рубки","Высота яруса","Окон на борт"]:
		fields[title].get_parent().get_parent().visible=not flight
	rails.visible=layer.selected in [Layer.FRAME,Layer.DECK]
	stairs.visible=rails.visible
	roof.visible=layer.selected==Layer.SKIN
	strip.visible=layer.selected==Layer.TRIM
	var cut_only := flight and direction.selected==CUT_ONLY
	fields["Подъём"].get_parent().visible=not cut_only
	stock.visible=not strip.visible and not cut_only
	apply.text=["Каркас","Обшить","Отделать","Настил","Вырезать и поставить"][layer.selected]
	if cut_only:
		apply.text="Вырезать"
	var error := _generate()
	apply.disabled=not error.is_empty()
	info.text=error if apply.disabled else "Предпросмотр · %d деталей" % parts.size()
	if flight:
		if apply.disabled:
			preview.sync([],bench.stage.cut)
			return
		if cut_only:
			info.text="Проём %d × %d см" % [opening.size[0],opening.size[1]]
			preview.sync([opening],bench.stage.cut)
		else:
			var steps := clampi(ceili(_n("Подъём")/18.0),1,48)
			info.text="Низ Z %d см · %d ступеней · %.1f × %.1f см" % [at.z,steps,float(_n("Подъём"))/steps,float(_n("Длина марша"))/steps]
			preview.sync([parts.back(),opening],bench.stage.cut)
	else:
		preview.sync(parts,bench.stage.cut)
	for mesh in preview.meshes.values():
		mesh.material_override=preview.translucent

func _strip() -> void:
	if layer.selected!=Layer.TRIM or not _generate().is_empty():
		return
	var ids := []
	for b in bench.data.blocks:
		if b.kind!="decor":
			continue
		for p in parts:
			if p.name==b.name and p.at==b.at and p.size==b.size:
				ids.append(b.id)
				break
	if ids.is_empty():
		info.text="На этих местах нет панелей отделки."
		return
	var data: Dictionary=bench.data.duplicate(true)
	Select.remove(data,ids)
	bench._commit(data)
	fold.folded=true

func _build() -> void:
	if not is_visible_in_tree() or fold.folded:
		return
	refresh()
	if apply.disabled or (parts.is_empty() and replaced.is_empty()):
		return
	var data: Dictionary=bench.data.duplicate(true)
	if not replaced.is_empty():
		Select.remove(data,replaced)
	var ids := [] if parts.is_empty() else Select.paste(data,{"blocks":parts,"links":[]},Vector3i(Select.bounds(parts).position))
	var before: String=bench.blueprint
	bench._commit(data)
	if before==bench.blueprint:
		info.text="Проверьте пересечения деталей и границы верфи."
		return
	bench.ids=ids
	fold.folded=true
	if layer.selected in [Layer.FRAME,Layer.SKIN]:
		layer.select(layer.selected+1)
	bench._update()
