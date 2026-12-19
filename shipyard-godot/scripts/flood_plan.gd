extends VBoxContainer
## Карта расчётных ячеек. Геометрия и объёмы поступают из flooding_report.
signal smoke_requested(index: int)
signal leak_requested(index: int, area: float, z: float)
signal skip_requested(seconds: int)
var section := CheckBox.new()
var leak := Button.new()
var area := SpinBox.new()
var openings: Array = []
var stop := Button.new()
var smoke := Button.new()
var canvas := Control.new()
var decks := OptionButton.new()
var label := Label.new()
var panels: Array = []
var cells: Array = []
var levels: Array = []
var selected := -1
var boxes: Dictionary = {}
var bounds := Rect2()

func _ready() -> void:
	var row := HBoxContainer.new()
	add_child(row)
	row.add_child(decks)
	row.add_child(label)
	smoke.text = "Дым 10 г"
	smoke.pressed.connect(func():smoke_requested.emit(selected))
	row.add_child(smoke)
	label.add_theme_font_size_override("font_size", 14)
	decks.item_selected.connect(func(_i): selected = -1; canvas.queue_redraw())
	canvas.custom_minimum_size.y = 158
	canvas.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	canvas.tooltip_text = "Сверху левый борт, нос справа. Нажмите на ячейку, затем F6 для учебной течи."
	add_child(canvas)
	canvas.draw.connect(_render)
	canvas.gui_input.connect(_pick)
	var tools := HFlowContainer.new()
	add_child(tools)
	section.text = "Разрез"
	section.tooltip_text = "Вид сбоку через выбранную ячейку. По умолчанию разрез проходит по середине ширины."
	section.toggled.connect(func(on):
		decks.disabled=on
		canvas.queue_redraw())
	tools.add_child(section)
	area.custom_minimum_size.x=144
	area.min_value=1
	area.max_value=100000
	area.value=200
	area.suffix="см²"
	area.tooltip_text="Площадь новой пробоины. 200 см² соответствует круглому отверстию диаметром около 16 см."
	tools.add_child(area)
	leak.text = "Пробить"
	leak.tooltip_text = "Открыть пробоину на 8 см выше дна ячейки или на половине высоты низкой ячейки"
	leak.pressed.connect(func():
		if selected>=0:
			var b: Array = cells[selected].bounds_m
			leak_requested.emit(selected,area.value/10000.0,b[2]+minf(0.08,(b[5]-b[2])*0.5)))
	tools.add_child(leak)
	for t in [1,60,300]:
		var button := Button.new()
		button.text = "+%d с" % t
		button.tooltip_text = "Рассчитать интервал по шагам и оставить на паузе"
		button.pressed.connect(func():skip_requested.emit(t))
		tools.add_child(button)
	stop.text="Стоп"
	stop.hide()
	stop.pressed.connect(func():skip_requested.emit(0))
	tools.add_child(stop)

func _pick(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		for i in boxes:
			if boxes[i].has_point(event.position):
				selected = i
				canvas.queue_redraw()
				return

func update_cells(data: Array, links: Array) -> void:
	openings=links
	if cells.size() != data.size() or (not data.is_empty() and cells[0].bounds_m != data[0].bounds_m):
		selected = -1
		levels.clear()
		decks.clear()
		for c in data:
			var b: Array = c.bounds_m
			var r := Rect2(b[0], b[1], b[3]-b[0], b[4]-b[1])
			bounds = r if levels.is_empty() else bounds.merge(r)
			if not levels.has(b[2]):
				levels.append(b[2])
		levels.sort()
		for z in levels:
			decks.add_item("Z %.2f м" % z)
	cells = data
	leak.disabled = selected < 0
	smoke.disabled = selected < 0
	if selected >= 0:
		var c: Dictionary = cells[selected]
		var v := Vector2(c.current_m_s[0], c.current_m_s[1])
		var hint := "F6 течь"
		if v.length() >= 0.01:
			var arrow := "→↘↓↙←↖↑↗"[posmod(roundi(v.angle() * 4.0 / PI), 8)]
			hint = "%s %.2f м/с" % [arrow, v.length()]
		label.text = "%s   %.3f м³   %+.3f м³/с   ·   %s" % [c.name,c.water_m3,c.net_flow_m3s,hint]
	else:
		label.text = "ЛБ сверху  ·  Нос →  ·  ЛКМ для выбора"
	canvas.queue_redraw()

func _render() -> void:
	boxes.clear()
	canvas.draw_rect(Rect2(Vector2.ZERO,canvas.size),Color("102132"))
	if levels.is_empty():
		return
	if section.button_pressed:
		_longitudinal()
		return
	var z: float = levels[decks.selected]
	var factor := minf((canvas.size.x-12)/bounds.size.x, (canvas.size.y-12)/bounds.size.y)
	var origin := canvas.size/2 - bounds.get_center()*factor
	for c in cells:
		var b: Array = c.bounds_m
		if b[2] > z or b[5] <= z:
			continue
		var r := Rect2(origin + Vector2(b[0],b[1])*factor, Vector2(b[3]-b[0],b[4]-b[1])*factor)
		boxes[int(c.index)] = r
		var wet: bool = c.water_m3 > 0.00001
		var color := Color("24475b")
		if wet:
			color = Color("147ba5").lerp(Color("32dfee"), clampf(c.level_m-b[2],0,1))
		if c.smoke_g>0.00001:
			color=color.lerp(Color("ebac62"),0.55)
		canvas.draw_rect(r, color)
		canvas.draw_rect(r, Color("7ea3b8"), false, 1)
		if r.size.x > 31 and r.size.y > 18:
			var caption: String = "%.2f м³" % c.water_m3 if wet and r.size.x > 68 else c.name
			canvas.draw_string(ThemeDB.fallback_font,r.position+Vector2(0,r.size.y/2+5),caption,HORIZONTAL_ALIGNMENT_CENTER,r.size.x,13)
	for o in openings:
		if o.kind=="breach" and o.effective_area_m2>0:
			var id := maxi(int(o.a),int(o.b))
			if boxes.has(id):
				var r: Rect2 = boxes[id]
				canvas.draw_circle(r.position+Vector2(7,7),4,Color("ff6557"))
		elif o.kind=="door" and boxes.has(int(o.a)) and boxes.has(int(o.b)):
			var a: Rect2 = boxes[int(o.a)]
			var b: Rect2 = boxes[int(o.b)]
			var edge := a.grow(0.5).intersection(b.grow(0.5))
			if edge.has_area():
				canvas.draw_rect(edge.grow(1.0),Color("72ffbb") if o.open else Color("ff846a"))
	if boxes.has(selected):
		canvas.draw_rect(boxes[selected], Color("ffd580"), false, 3)

func _longitudinal() -> void:
	var y := bounds.get_center().y
	if selected>=0:
		var b: Array = cells[selected].bounds_m
		y=(b[1]+b[4])*0.5
	var top := 0.0
	for c in cells:
		top=maxf(top,c.bounds_m[5])
	var scale_x := (canvas.size.x-16)/bounds.size.x
	var scale_z := (canvas.size.y-48)/maxf(0.01,top)
	var base := canvas.size.y-22
	canvas.draw_string(ThemeDB.fallback_font,Vector2(8,canvas.size.y-5),"Корма     ·     Y %.2f м     ·     Нос →" % y,HORIZONTAL_ALIGNMENT_CENTER,canvas.size.x-16,13)
	for c in cells:
		var b: Array = c.bounds_m
		if b[1]>y or b[4]<=y:
			continue
		var r := Rect2(8+(b[0]-bounds.position.x)*scale_x,base-b[5]*scale_z,(b[3]-b[0])*scale_x,(b[5]-b[2])*scale_z)
		boxes[int(c.index)]=r
		canvas.draw_rect(r,Color("22435b"))
		if c.water_m3>0.0000001:
			var z: Array = c.surface_z_m
			var a := Vector2(r.position.x,base-z[0]*scale_z)
			var d := Vector2(r.end.x,base-z[1]*scale_z)
			# Отсекаем линию свободной поверхности границами ячейки.
			var poly := PackedVector2Array([r.position,Vector2(r.end.x,r.position.y),r.end,Vector2(r.position.x,r.end.y)])
			var bottom := maxf(base,maxf(a.y,d.y))+2
			var contour := PackedVector2Array()
			for point in c.get("channel_profile",[]):
				contour.append(Vector2(r.position.x+point[0]*r.size.x,base-point[1]*scale_z))
			var water := PackedVector2Array([a,d]) if contour.is_empty() else contour.duplicate()
			water.append(Vector2(r.end.x,bottom))
			water.append(Vector2(r.position.x,bottom))
			for shape in Geometry2D.intersect_polygons(poly,water):
				if Geometry2D.triangulate_polygon(shape).size()>=3:
					canvas.draw_colored_polygon(shape,Color("219fc8"))
			if contour.size()>=2:
				canvas.draw_polyline(contour,Color("84edff"),1.5,true)
		if c.get("channel_profile",[]).is_empty():
			canvas.draw_rect(r,Color("6793aa"),false,1)
		else:
			canvas.draw_line(r.position,Vector2(r.end.x,r.position.y),Color("6793aa"))
	_walls(y,base,scale_x,scale_z)
	if boxes.has(selected):
		canvas.draw_rect(boxes[selected],Color("ffd580"),false,2)

# Полноширинные поперечные стенки задают границы суммирования на схеме.
# Ячейки непосредственно над гребнями входят только в общий объём.
func _walls(y: float, base: float, sx: float, sz: float) -> void:
	var spans := []
	for p in panels:
		var low := Vector3(p.at[0],p.at[1],p.at[2])*0.01
		var size_m := Vector3(p.size[0],p.size[1],p.size[2])*0.01
		if y<low.y or y>=low.y+size_m.y:
			continue
		var wall := size_m.x<size_m.z
		var rect := Rect2(8+(low.x-bounds.position.x)*sx,base-(low.z+size_m.z)*sz,size_m.x*sx,size_m.z*sz)
		if wall and rect.size.x<3:
			rect.position.x=rect.get_center().x-1.5
			rect.size.x=3
		canvas.draw_rect(rect,Color("fba456") if wall else Color("678498"))
		if wall and low.y<=bounds.position.y+0.001 and low.y+size_m.y>=bounds.end.y-0.001 and low.x>bounds.position.x+0.001 and low.x+size_m.x<bounds.end.x-0.001 and low.z<=levels[0]+0.001:
			spans.append(Vector2(low.x,low.x+size_m.x))
	spans.sort()
	spans.append(Vector2(bounds.end.x,bounds.end.x))
	var left := bounds.position.x
	for i in spans.size():
		var right: float = spans[i].x
		var width := (right-left)*sx
		if width>80:
			var volume := 0.0
			for c in cells:
				var x: float = (c.bounds_m[0]+c.bounds_m[3])*0.5
				if left<=x and x<right:
					volume+=c.water_m3
			var text := "Всего   %.2f м³" % volume if spans.size()==1 else "%d   %.2f м³" % [i+1,volume]
			canvas.draw_string(ThemeDB.fallback_font,Vector2(8+(left-bounds.position.x)*sx,18),text,HORIZONTAL_ALIGNMENT_CENTER,width,14,Color("a7e6ff"))
		left=maxf(left,spans[i].y)
