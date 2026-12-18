extends Control
## Развёртка одного пояса. X идёт от кормы, Y следует обходу сечения.
const FULL = [[0,0],[1,0],[1,1],[0,1]]
var dialog := ConfirmationDialog.new()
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
	center=Vector2(0.5,0.5)
	diameter.value=0
	_update()

func edit(cell: Vector2i, handles) -> void:
	var hull: Dictionary = editor.hull
	var key := str(cell.x*11+cell.y)
	if not hull.lofted_shell or hull.get("sheets",{}).get(key,[1,1])[1]==0:
		editor._status.text = "Сначала установите лист на этом участке."
		return
	selected=cell
	var stride := 1 << int(hull.get("lofted_refinements",0))
	dims=Vector2(hull.frames[cell.x+1].station-hull.frames[cell.x].station,0)
	for j in stride:
		var q: PackedVector3Array = handles._sheet_quad(cell.x,cell.y*stride+j)
		dims.y+=(q[0].distance_to(q[1])+q[2].distance_to(q[3]))*0.5
	if dims.y<=0:
		return
	active=-1
	var data: Dictionary = hull.get("outlines",{}).get(key,{})
	_load_points(data.get("corners",FULL))
	center=Vector2(0.5,0.5)
	diameter.max_value=floorf(minf(dims.x,dims.y)*99)
	diameter.value=0
	if data.get("port")!=null:
		center=Vector2(data.port[0],data.port[1])
		diameter.value=roundf(data.port[2]*dims.x*200)
	dialog.title="Контур листа · шп. %d–%d · %.2f × %.2f м" % [cell.x,cell.x+1,dims.x,dims.y]
	dialog.popup_centered()
	_update()

func _area() -> Rect2:
	var span := dims*minf((size.x-52)/dims.x,(size.y-52)/dims.y)
	return Rect2((size-span)*0.5,span)

func _screen(uv: Vector2) -> Vector2:
	var box := _area()
	return box.position+box.size*Vector2(uv.x,1-uv.y if selected.y<5 else uv.y)

func _valid() -> bool:
	for i in points.size():
		var a := points[i]*dims
		var edge := points[(i+1)%points.size()]*dims-a
		if edge.cross(points[(i+2)%points.size()]*dims-a)<=dims.x*dims.y*0.00001:
			return false
		if diameter.value>0 and edge.cross(center*dims-a)<=edge.length()*diameter.value/200.0:
			return false
	return true

func _update() -> void:
	dialog.get_ok_button().disabled=not _valid()
	hint.text="Тяните углы и центр выреза. Открытые места пропускают воду." if _valid() else "Контур должен быть выпуклым, вырез — внутри листа."
	queue_redraw()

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
	if diameter.value>0:
		var radius := diameter.value/200.0*box.size.x/dims.x
		draw_circle(_screen(center),radius,Color("0e1b29"))
		draw_arc(_screen(center),radius,0,TAU,48,Color("ffce70"),2,true)
		draw_circle(_screen(center),5,Color("ffce70"))

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_LEFT:
		active=-1
		if event.pressed:
			for i in points.size():
				if _screen(points[i]).distance_to(event.position)<14:
					active=i
			if diameter.value>0 and _screen(center).distance_to(event.position)<14:
				active=points.size()
	elif event is InputEventMouseMotion and active>=0 and event.button_mask&MOUSE_BUTTON_MASK_LEFT:
		var box := _area()
		var uv: Vector2 = ((event.position-box.position)/box.size).clamp(Vector2.ZERO,Vector2.ONE)
		if selected.y<5:
			uv.y=1-uv.y
		if active==points.size():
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
	if diameter.value>0:
		data.port=[center.x,center.y,diameter.value/(200*dims.x),diameter.value/(200*dims.y)]
	elif points==PackedVector2Array([Vector2.ZERO,Vector2.RIGHT,Vector2.ONE,Vector2.DOWN]):
		data=null
	editor._edit_plan({"kind":"outline","frame":selected.x,"row":selected.y,"outline":data})
