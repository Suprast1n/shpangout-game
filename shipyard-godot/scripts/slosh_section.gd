extends Control
## Поперечный разрез через середину выбранной ячейки. Обе линии даёт ядро.
var cell := {}
var heel := 0.0
var moment := 0.0
var sway := 0.0
var feedback := false

func _init() -> void:
	custom_minimum_size = Vector2(244, 114)
	tooltip_text = "Выберите ячейку на плане F4. Голубая линия показывает воду, пунктир — равновесие при той же посадке. ΔM — изменение момента веса всей воды из-за плескания. Плюс кренит на правый борт. Реакция — поперечная сила течения на весь корпус. Плюс направлен к правому борту."
	hide()

func update_section(report: Dictionary, angle: float, selected: int) -> void:
	var cells: Array = report.get("compartments", [])
	cell = {}
	if report.get("slosh_roll_knm") != null and report.get("total_water_m3",0.0) > 0.0:
		feedback = report.get("current_sway_kn") != null
		sway = report.current_sway_kn if feedback else 0.0
		custom_minimum_size.y = 134 if feedback else 114
		heel = angle
		moment = report.slosh_roll_knm
		if selected >= 0 and selected < cells.size():
			cell = cells[selected]
		else:
			for c in cells:
				if c.water_m3 > cell.get("water_m3",0.0):
					cell = c
	visible = not cell.is_empty()
	queue_redraw()

func _caption(at: Vector2, width: float, value: String, tint := Color.WHITE) -> void:
	draw_string(ThemeDB.fallback_font,at,value,HORIZONTAL_ALIGNMENT_CENTER,width,13,tint)

func _draw() -> void:
	if cell.is_empty():
		return
	var cyan := Color("78EDFF")
	var gold := Color("FFC677")
	var b: Array = cell.bounds_m
	var z: Array = cell.transverse_z_m
	var frame := Rect2(31,23,size.x-62,63)
	draw_rect(frame,Color("071D2D"))
	_caption(Vector2(0,15),size.x,"Ячейка №%d    ·    Крен %+.2f°" % [int(cell.index)+1,heel])
	_caption(Vector2(0,59),29,"ЛБ")
	_caption(Vector2(size.x-29,59),29,"ПБ")
	_caption(Vector2(0,107),size.x,"ΔM воды  %+.2f кН·м" % moment,gold)
	if feedback:
		var value := "%+.2f кН" % sway
		if absf(sway) < 0.1:
			value = "%+d Н" % roundi(sway * 1000.0) if absf(sway) >= 0.0005 else "0 Н"
		_caption(Vector2(0,126),size.x,"Реакция  " + value,cyan)
	# На схеме высота и ширина масштабируются независимо.
	var edges := PackedVector2Array()
	for i in 4:
		var y: float = frame.end.y-frame.size.y*(z[i]-b[2])/(b[5]-b[2])
		edges.append(Vector2(frame.position.x if i%2==0 else frame.end.x,y))
	var rect := PackedVector2Array([frame.position,Vector2(frame.end.x,frame.position.y),frame.end,Vector2(frame.position.x,frame.end.y)])
	if cell.water_m3>0.0:
		var bottom := maxf(frame.end.y,maxf(edges[0].y,edges[1].y))+1
		var water := PackedVector2Array([edges[0],edges[1],Vector2(frame.end.x,bottom),Vector2(frame.position.x,bottom)])
		for poly in Geometry2D.intersect_polygons(rect,water):
			if Geometry2D.triangulate_polygon(poly).size()>=3:
				draw_colored_polygon(poly,Color("167FA4"))
		for i in [0,2]:
			for line in Geometry2D.intersect_polyline_with_polygon(PackedVector2Array([edges[i],edges[i+1]]),rect):
				if line.size() < 2:
					continue
				if i==0:
					draw_line(line[0],line[-1],cyan,2.0,true)
				else:
					draw_dashed_line(line[0],line[-1],gold,1.3,5.0)
	draw_rect(frame,Color("6399AF"),false,1)
