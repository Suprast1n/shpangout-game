extends Control
## Развёртка одного пояса. X идёт от кормы, Y следует обходу сечения.
const FULL = [[0,0],[1,0],[1,1],[0,1]]
var dialog := ConfirmationDialog.new()
var cuts: Array = []
var slot := 0
var profile: Array = []
var repeat := SpinBox.new()
var handles_ref
var vertex := -1
var shape := OptionButton.new()
var fitting := OptionButton.new()
var thickness := SpinBox.new()
var breadth := SpinBox.new()
var add := Button.new()
var diameter := SpinBox.new()
var points := PackedVector2Array()
var center := Vector2(0.5,0.5)
var dims := Vector2.ONE
var selected := Vector2i.ZERO
var active := -1
var editor
var hint := Label.new()

func setup(host,button: Button) -> void:
	editor = host
	editor.add_child(dialog)
	dialog.title = "Контур листа"
	dialog.ok_button_text = "Применить"
	dialog.cancel_button_text = "Отмена"
	var column := VBoxContainer.new()
	dialog.add_child(column)
	var bar := HBoxContainer.new()
	column.add_child(bar)
	for label in ["Целый","Треугольник","Трапеция"]:
		var preset := Button.new()
		preset.text = label
		bar.add_child(preset)
		preset.pressed.connect(_preset.bind(label))
	diameter.prefix = "Вырез"
	diameter.suffix = "см"
	diameter.step = 1
	diameter.custom_minimum_size.x = 170
	bar.add_child(diameter)
	diameter.value_changed.connect(func(_v):_update())
	custom_minimum_size = Vector2(590,310)
	var options := HBoxContainer.new()
	column.add_child(options)
	for text in ["Круг","Прямоугольник","Ромб","Свой контур"]:
		shape.add_item(text)
	for text in ["Открыто","Решётка","Окно","Люк"]:
		fitting.add_item(text)
	thickness.min_value=1
	thickness.max_value=50
	thickness.value=6
	thickness.suffix="мм"
	breadth.suffix="см"
	breadth.prefix="Высота"
	breadth.custom_minimum_size.x=150
	add.text="+ Проём"
	var remove := Button.new()
	remove.text="Удалить"
	for node in [add,remove,shape,breadth,fitting,thickness]:
		options.add_child(node)
	shape.item_selected.connect(func(_v):
		if not cuts.is_empty() and cuts[slot].shape==0:
			breadth.set_value_no_signal(diameter.value)
		_update())
	fitting.item_selected.connect(func(_v):_update())
	for field in [breadth,thickness]:
		field.value_changed.connect(func(_v):_update())
	add.pressed.connect(_add)
	remove.pressed.connect(func():
		if cuts.size()>0:
			cuts.remove_at(slot)
			_select(0))
	var tools := HBoxContainer.new()
	column.add_child(tools)
	for title in ["Арка","Скруглить","По точкам"]:
		var tool := Button.new()
		tool.text=title
		tool.pressed.connect(_template.bind(title))
		tools.add_child(tool)
	repeat.prefix="Копии"
	repeat.min_value=-999
	repeat.max_value=999
	repeat.custom_minimum_size.x=152
	repeat.tooltip_text="Копировать выбранный проём по одному на лист. Плюс к носу, минус к корме."
	tools.add_child(repeat)
	column.add_child(self)
	column.add_child(hint)
	dialog.confirmed.connect(_apply)
	button.tooltip_text = "Нажмите на установленный лист, чтобы изменить контур или вырезать отверстие"

func _load_points(data: Array) -> void:
	points.clear()
	for p in data:
		points.append(Vector2(p[0],p[1]))

func _preset(label: String) -> void:
	_load_points(FULL)
	if label=="Треугольник":
		points.remove_at(2)
	elif label=="Трапеция":
		points[2].x=0.8
		points[3].x=0.2
	cuts.clear()
	_select(0)

func _dimensions(cell: Vector2i) -> Vector2:
	var hull: Dictionary=editor.hull
	var stride := 1 << int(hull.get("lofted_refinements",0))
	var span := Vector2(hull.frames[cell.x+1].station-hull.frames[cell.x].station,0)
	for j in stride:
		var q: PackedVector3Array = handles_ref._sheet_quad(cell.x,cell.y*stride+j)
		span.y+=(q[0].distance_to(q[1])+q[2].distance_to(q[3]))*0.5
	return span

func edit(cell: Vector2i, handles) -> void:
	var hull: Dictionary = editor.hull
	var key := str(cell.x*11+cell.y)
	if not hull.lofted_shell or hull.get("sheets",{}).get(key,[1,1])[1]==0:
		editor._status.text = "Сначала установите лист на этом участке."
		return
	selected=cell
	handles_ref=handles
	repeat.value=0
	dims=_dimensions(cell)
	if dims.y<=0:
		return
	active=-1
	var data: Dictionary = hull.get("outlines",{}).get(key,{})
	_load_points(data.get("corners",FULL))
	cuts=data.get("cuts",[]).duplicate(true)
	if data.get("port")!=null:
		cuts.append({"shape":0,"fitting":0,"mm":6,"rect":data.port})
	_select(0)
	dialog.title="Контур листа · шп. %d–%d · %.2f × %.2f м" % [cell.x,cell.x+1,dims.x,dims.y]
	dialog.popup_centered()
	_update()

func _area() -> Rect2:
	var span := dims*minf((size.x-52)/dims.x,(size.y-52)/dims.y)
	return Rect2((size-span)*0.5,span)

func _screen(uv: Vector2) -> Vector2:
	var box := _area()
	return box.position+box.size*Vector2(uv.x,1-uv.y if selected.y<5 else uv.y)

func _select(i: int) -> void:
	slot=i
	vertex=-1
	var c: Dictionary=cuts[i] if i<cuts.size() else {"rect":[0.5,0.5,0,0],"shape":0,"fitting":0,"mm":6}
	center=Vector2(c.rect[0],c.rect[1])
	profile=c.get("profile",[]).duplicate(true)
	shape.select(int(c.shape))
	fitting.select(int(c.fitting))
	thickness.set_value_no_signal(c.mm)
	diameter.set_block_signals(true)
	breadth.set_block_signals(true)
	diameter.max_value=ceilf(dims.x*100)
	breadth.max_value=ceilf(dims.y*100)
	diameter.set_block_signals(false)
	breadth.set_block_signals(false)
	diameter.set_value_no_signal(roundf(c.rect[2]*dims.x*200))
	breadth.set_value_no_signal(maxf(1,roundf(c.rect[3]*dims.y*200)))
	_update()

func _add() -> void:
	if cuts.size()>=8:
		return
	var radius := minf(0.1,minf(dims.x,dims.y)*0.12)
	for y in [0.5,0.22,0.78]:
		for x in [0.25,0.75,0.5,0.14,0.86]:
			cuts.append({"rect":[x,y,radius/dims.x,radius/dims.y],"shape":0,"fitting":0,"mm":6})
			if _valid():
				_select(cuts.size()-1)
				return
			cuts.pop_back()
	hint.text="Не нашлось места. Уменьшите или сдвиньте соседние проёмы."

func _template(title: String) -> void:
	if cuts.is_empty():
		_add()
	if cuts.is_empty():
		return
	if shape.selected==0:
		breadth.set_value_no_signal(diameter.value)
	profile=[]
	if title=="Арка":
		profile=[[-1,1],[1,1]]
		for i in 13:
			var a := PI*i/12.0
			profile.append([cos(a),-sin(a)])
		if selected.y>=5:
			profile.reverse()
		else:
			for v in profile:
				v[1]=-v[1]
	elif title=="Скруглить":
		var size_cm := Vector2(diameter.value,breadth.value)
		var radius := Vector2.ONE*0.45*minf(size_cm.x,size_cm.y)/size_cm
		for i in 4:
			var corner := [Vector2.ONE,Vector2(-1,1),-Vector2.ONE,Vector2(1,-1)][i] as Vector2
			for k in 5:
				var v := corner*(Vector2.ONE-radius)+radius*Vector2.from_angle(PI*(i+k/4.0)/2)
				profile.append([v.x,v.y])
	else:
		var c: Dictionary=cuts[slot]
		for v in ring(c):
			var q := ((v-center)/Vector2(c.rect[2],c.rect[3])).clamp(-Vector2.ONE,Vector2.ONE)
			profile.append([q.x,q.y])
	shape.select(3)
	_update()

static func ring(c: Dictionary) -> PackedVector2Array:
	var result := PackedVector2Array()
	var r: Array=c.rect
	if c.shape==3:
		for v in c.profile:
			result.append(Vector2(r[0]+v[0]*r[2],r[1]+v[1]*r[3]))
		return result
	var steps := 32 if c.shape==0 else 4
	for j in steps:
		var v := Vector2.from_angle(TAU*j/steps)
		if c.shape==1:
			v=[Vector2(-1,-1),Vector2(1,-1),Vector2.ONE,Vector2(-1,1)][j]
		result.append(Vector2(r[0]+v.x*r[2],r[1]+v.y*r[3]))
	return result

func _convex(poly: Array) -> bool:
	if poly.size()<3 or poly.size()>32:
		return false
	for i in poly.size():
		var a := Vector2(poly[i-1][0],poly[i-1][1])
		var edge := Vector2(poly[i][0],poly[i][1])-a
		if edge.cross(-a)<=0.00001:
			return false
		for j in poly.size():
			if j!=i and (j+1)%poly.size()!=i and edge.cross(Vector2(poly[j][0],poly[j][1])-a)<=0.00001:
				return false
	return true

func _valid() -> bool:
	for i in points.size():
		var a := points[i]
		var edge := points[(i+1)%points.size()]-a
		if edge.cross(points[(i+2)%points.size()]-a)<=0.00001:
			return false
		for c in cuts:
			for v in ring(c):
				if edge.cross(v-a)<=0.000001:
					return false
	for i in cuts.size():
		if cuts[i].shape==3 and not _convex(cuts[i].profile):
			return false
		var r: Array=cuts[i].rect
		if r[2]<=0 or r[3]<=0:
			return false
		for j in i:
			var b: Array=cuts[j].rect
			if absf(r[0]-b[0])<=r[2]+b[2] and absf(r[1]-b[1])<=r[3]+b[3]:
				return false
	return true

func _update() -> void:
	breadth.visible=shape.selected!=0
	thickness.visible=fitting.selected>=2
	diameter.prefix="Ширина" if breadth.visible else "Диаметр"
	if diameter.value>0:
		var h := diameter.value if shape.selected==0 else breadth.value
		var c := {"rect":[center.x,center.y,diameter.value/(200*dims.x),h/(200*dims.y)],"shape":shape.selected,"fitting":fitting.selected,"mm":thickness.value}
		if shape.selected==3:
			if profile.is_empty():
				profile=[[-1,-1],[1,-1],[1,1],[-1,1]]
			c.profile=profile.duplicate(true)
		else:
			profile=[]
		if cuts.is_empty():
			cuts.append(c)
		else:
			cuts[slot]=c
	elif not cuts.is_empty():
		cuts.remove_at(slot)
		_select(0)
		return
	add.disabled=cuts.size()>=8
	dialog.get_ok_button().disabled=not _valid()
	hint.text="Тяните углы листа или центры проёмов. Щелчок по центру выбирает проём." if _valid() else "Проверьте контур и оставьте зазор между проёмами и краями листа."
	queue_redraw()

	if shape.selected==3 and _valid():
		hint.text="Тяните точки • Shift + ЛКМ на ребре добавляет точку • ПКМ удаляет"

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO,size),Color("0e1b29"))
	var box := _area()
	draw_rect(box,Color("263b50"))
	for i in range(1,10):
		var a := box.position+box.size*i/10.0
		draw_line(Vector2(a.x,box.position.y),Vector2(a.x,box.end.y),Color("405368"))
		draw_line(Vector2(box.position.x,a.y),Vector2(box.end.x,a.y),Color("405368"))
	var line := PackedVector2Array()
	for p in points:
		line.append(_screen(p))
	var color := Color("58ead1") if _valid() else Color("ff826f")
	if _valid():
		draw_colored_polygon(line,Color("516c80"))
	line.append(line[0])
	draw_polyline(line,color,2,true)
	for p in points:
		draw_circle(_screen(p),7,color)
	for i in cuts.size():
		var c: Dictionary=cuts[i]
		var loop := PackedVector2Array()
		for uv in ring(c):
			loop.append(_screen(uv))
		draw_colored_polygon(loop,[Color("091622"),Color("384452"),Color("3385a3"),Color("756858")][int(c.fitting)])
		if i==slot and c.shape==3:
			for v in loop:
				draw_circle(v,4,Color("58ead1"))
		loop.append(loop[0])
		draw_polyline(loop,Color("ffce70") if i==slot else Color.WHITE,2,true)
		draw_circle(_screen(Vector2(c.rect[0],c.rect[1])),6,Color("ffce70") if i==slot else Color.WHITE)

func _edit_vertex(event: InputEventMouseButton) -> bool:
	vertex=-1
	if not event.pressed or cuts.is_empty() or shape.selected!=3:
		return false
	var path := ring(cuts[slot])
	var best := 9.0
	for i in path.size():
		var distance := _screen(path[i]).distance_to(event.position)
		if distance<best:
			best=distance
			vertex=i
	if vertex>=0:
		if event.button_index==MOUSE_BUTTON_RIGHT:
			var candidate := profile.duplicate(true)
			candidate.remove_at(vertex)
			if _convex(candidate):
				profile=candidate
				_update()
			vertex=-1
		return true
	if event.shift_pressed and event.button_index==MOUSE_BUTTON_LEFT and path.size()<32:
		for i in path.size():
			var a := _screen(path[i-1])
			var b := _screen(path[i])
			if Geometry2D.get_closest_point_to_segment(event.position,a,b).distance_to(event.position)<7:
				var v := Vector2(profile[i-1][0],profile[i-1][1])
				var w := Vector2(profile[i][0],profile[i][1])
				var mid := (v+w)*0.5
				var next := profile.duplicate(true)
				next.insert(i,[mid.x,mid.y])
				# Pull the new vertex outward. Inset the old edge if it touches the box.
				for k in [i-1,i+1]:
					next[k]=[next[k][0]*0.98,next[k][1]*0.98]
				if _convex(next):
					profile=next
					vertex=i
					_update()
				return true
	return false

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and _edit_vertex(event):
		active=-1
		return
	if event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_LEFT:
		active=-1
		if event.pressed:
			for i in points.size():
				if _screen(points[i]).distance_to(event.position)<14:
					active=i
			for i in cuts.size():
				var r: Array=cuts[i].rect
				if _screen(Vector2(r[0],r[1])).distance_to(event.position)<14:
					_select(i)
					active=points.size()
					break
	elif event is InputEventMouseMotion and (active>=0 or vertex>=0) and event.button_mask&MOUSE_BUTTON_MASK_LEFT:
		var box := _area()
		var uv: Vector2 = ((event.position-box.position)/box.size).clamp(Vector2.ZERO,Vector2.ONE)
		if selected.y<5:
			uv.y=1-uv.y
		if vertex>=0:
			var r: Array=cuts[slot].rect
			var v := ((uv-center)/Vector2(r[2],r[3])).clamp(-Vector2.ONE,Vector2.ONE)
			var candidate := profile.duplicate(true)
			candidate[vertex]=[v.x,v.y]
			if _convex(candidate):
				profile=candidate
		elif active==points.size():
			center=uv
		else:
			points[active]=uv
		_update()

func _apply() -> void:
	if not _valid():
		return
	var corners := []
	for p in points:
		corners.append([p.x,p.y])
	var data: Variant = {"corners":corners}
	if not cuts.is_empty():
		data.cuts=cuts
	elif points==PackedVector2Array([Vector2.ZERO,Vector2.RIGHT,Vector2.ONE,Vector2.DOWN]):
		data=null
	var copies := []
	var count := int(repeat.value)
	var hull: Dictionary=editor.hull
	if not cuts.is_empty():
		for i in absi(count):
			var cell := selected+Vector2i(signi(count)*(i+1),0)
			var key := str(cell.x*11+cell.y)
			if cell.x<0 or cell.x+1>=hull.frames.size() or hull.get("outlines",{}).has(key) or hull.get("sheets",{}).get(key,[1,1])[1]==0:
				_retry("Ряд выходит за корпус или затрагивает изменённый либо снятый лист.")
				return
			var span := _dimensions(cell)
			var copy: Dictionary=cuts[slot].duplicate(true)
			var r: Array=copy.rect
			if span.y<=0 or span.x<=0 or minf(r[0],1-r[0])*span.x<=r[2]*dims.x or minf(r[1],1-r[1])*span.y<=r[3]*dims.y:
				_retry("Проём не помещается на листе у шпангоута %d." % cell.x)
				return
			r[2]*=dims.x/span.x
			r[3]*=dims.y/span.y
			copies.append({"frame":cell.x,"outline":{"corners":FULL,"cuts":[copy]}})
	editor._edit_plan({"kind":"outline","frame":selected.x,"row":selected.y,"outline":data,"copies":copies})

func _retry(message: String) -> void:
	hint.text=message
	dialog.popup_centered.call_deferred()
