extends Control
const Units := preload("res://scripts/bench/length_units.gd")
## ПАКЕТ 011 (Фаза 3): 2D-вид чертежа на миллиметровке, скин blueprint-lite (v6/v7).
## GDScript только рисует JSON чертежа и передаёт правки мыши в редактор:
## вся геометрия/физика — в ядре (тонкий мост, AGENTS.md).
## Виды: «Сечение» (корпусной план), «Бок» (профиль), «Полуширота».

signal edit_started()                       ## начало перетаскивания точки (undo-снимок)
signal edit_finished()                      ## конец перетаскивания
signal point_dragged(frame_idx: int, point_idx: int, pos: Vector2, axis: int)  ## мировые coords сечения
signal profile_station_picked(station: float)
signal frame_clicked(frame_idx: int)        ## выбор шпангоута кликом
signal trace_changed(count: int)
signal trace_hint(message: String)

enum Mode { BODY, PROFILE, HALF_BREADTH }

const BG := Color("#F5F5F0")
const GRID_MINOR := Color("#E0E0E0")
const GRID_MAJOR := Color("#B0B0B0")
const FRAME_COLOR := Color("#C41E3A")
const FRAME_FAINT := Color(0.77, 0.12, 0.23, 0.35)
const WATER_COLOR := Color("#1E5AA8")
const INK := Color("#333333")

var mode: int = Mode.BODY
var hull: Dictionary = {}                 ## разобранный JSON чертежа
var selected_frame: int = 0
var design_draft: float = 0.0             ## проектная осадка из design_hydro_report
var waterline: Array = []                 ## [{station_m, half_breadth_m}]
var snap_step: float = 0.25               ## м (снап точек)
var symmetry: bool = true

var _scale: float = 20.0                  ## px/м
var _origin: Vector2 = Vector2.ZERO       ## экранные координаты мирового (0,0)
var underlay
var profile_underlay
var pick_profile_station := false
var first_profile_station := 0.0
var panning := false
var neighbors := false
var view_scales: Dictionary = {}
var view_centers: Dictionary = {}
const TRACE_POINTS := 6
var trace_active := false
var trace_points: Array[Vector2] = []
var _axis_drag := preload("res://scripts/bench/axis_drag.gd").new()
var _dragging := false
var _drag_point: int = -1


const DeckSurface := preload("res://scripts/deck_surface.gd")
signal deck_height_dragged(index: int, point: int, height: float)
var active_deck := -1
var deck_geometry: Node
var deck_tools := false
var _deck_handle := -1

func _ready() -> void:
	focus_mode = Control.FOCUS_CLICK
	mouse_filter = Control.MOUSE_FILTER_STOP
	custom_minimum_size = Vector2(320, 240)


func _active_underlay():
	match mode:
		Mode.BODY:
			return underlay
		Mode.PROFILE:
			return profile_underlay
	return null


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), BG)
	var frames: Array = hull.get("frames", [])
	_update_view_transform(frames)
	var image = _active_underlay()
	if image:
		image.paint()
	_draw_grid()
	if image and image.texture and image.shown.button_pressed:
		var axis := Color("995f20")
		draw_line(Vector2(_origin.x,0),Vector2(_origin.x,size.y),axis,1.5)
		draw_line(Vector2(0,_origin.y),Vector2(size.x,_origin.y),axis,1.5)
	if frames.is_empty():
		if mode==Mode.BODY:
			_draw_trace()
		elif mode==Mode.PROFILE and image and image.texture and image.shown.button_pressed:
			var x := _to_screen(Vector2(first_profile_station,0)).x
			draw_dashed_line(Vector2(x,26),Vector2(x,size.y-28),FRAME_COLOR,1.5,6.0)
			draw_string(ThemeDB.fallback_font,Vector2(x+5,44),"Первая станция: %s" % Units.length(first_profile_station),
				HORIZONTAL_ALIGNMENT_LEFT,-1,12,FRAME_COLOR)
		if not (mode==Mode.BODY and trace_active) and (not image or not image.texture):
			var empty_hint := "Загрузите подложку или начертите первое сечение." if mode==Mode.BODY else "Загрузите чертёж профиля через «Подложка»."
			draw_string(ThemeDB.fallback_font,Vector2(14,50),empty_hint,HORIZONTAL_ALIGNMENT_LEFT,-1,14,INK)
	else:
		match mode:
			Mode.BODY:
				_draw_body(frames)
			Mode.PROFILE:
				_draw_profile(frames)
			Mode.HALF_BREADTH:
				_draw_half_breadth(frames)
		_draw_decks(frames)
	if image:
		image.marks()
	var titles := ["Сечение (корпусной план)", "Бок (профиль)", "Полуширота"]
	draw_string(ThemeDB.fallback_font, Vector2(12, 20), titles[mode],
		HORIZONTAL_ALIGNMENT_LEFT, -1, 14, INK)
	var hint := "ЛКМ — выбрать шпангоут, тянуть точку"
	if mode==Mode.BODY and not frames.is_empty():
		hint += " · Shift — по одной оси"
	if frames.is_empty():
		hint="ЛКМ — поставить точку сечения" if mode==Mode.BODY and trace_active else "Пустой стапель"
	elif mode==Mode.BODY and neighbors:
		hint="Шп. №%d · Shift — по одной оси" % selected_frame
	draw_string(ThemeDB.fallback_font, Vector2(12, size.y - 10),
		"%s · шаг %s%s" % [hint,Units.length(snap_step),"" if Units.imperial else " · сетка в метрах"],
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11, INK)


## Масштаб/центр по границам вида (кэшируются для перевода мыши в мир).
func _fit(frames: Array) -> void:
	var xmin := INF
	var xmax := -INF
	var ymin := INF
	var ymax := -INF
	if mode == Mode.BODY:
		for f in frames:
			for p in f.section:
				xmin = minf(xmin, p.x)
				xmax = maxf(xmax, p.x)
				ymin = minf(ymin, p.y)
				ymax = maxf(ymax, p.y)
	else:
		for f in frames:
			xmin = minf(xmin, f.station)
			xmax = maxf(xmax, f.station)
			for p in f.section:
				if mode == Mode.PROFILE:
					ymin = minf(ymin, p.y)
					ymax = maxf(ymax, p.y)
				else:
					ymax = maxf(ymax, absf(p.x))
		if mode == Mode.HALF_BREADTH:
			ymin = 0.0
	if not is_finite(xmin):
		var bounds: Array = hull.get("workbench", {}).get("bounds", [4000, 2000, 1500])
		xmin=-float(bounds[0 if mode==Mode.PROFILE else 1])*0.005
		xmax=-xmin
		ymin=0.0
		ymax=float(bounds[2])*0.01
	xmin -= 0.75
	xmax += 0.75
	ymin -= 0.5
	ymax += 0.75
	var margin := 36.0
	var w := maxf(size.x - 2.0 * margin, 1.0)
	var h := maxf(size.y - 2.0 * margin, 1.0)
	_scale = minf(w / maxf(xmax - xmin, 1e-6), h / maxf(ymax - ymin, 1e-6))
	var cx := (xmin + xmax) * 0.5
	var cy := (ymin + ymax) * 0.5
	_origin = Vector2(size.x * 0.5 - cx * _scale, size.y * 0.5 + cy * _scale)


func _to_screen(p: Vector2) -> Vector2:
	return _origin + Vector2(p.x, -p.y) * _scale


func _to_world(s: Vector2) -> Vector2:
	return Vector2((s.x - _origin.x) / _scale, (_origin.y - s.y) / _scale)


func _draw_grid() -> void:
	# Миллиметровка: мелкий шаг подбирается так, чтобы клетка была ≥ 8 px.
	var minor := 0.1
	var steps := [0.01, 0.02, 0.05, 0.1, 0.25, 0.5, 1.0, 2.0, 5.0, 10.0]
	if Units.imperial:
		steps = [Units.INCH/4, Units.INCH, Units.INCH*2, Units.INCH*3, Units.INCH*6,
			Units.FOOT, Units.FOOT*2, Units.FOOT*5, Units.FOOT*10, Units.FOOT*20, Units.FOOT*50]
	for s in steps:
		minor = s
		if s * _scale >= 8.0:
			break
	var major := minor * 5.0
	var tl := _to_world(Vector2.ZERO)
	var br := _to_world(size)
	var x0 := floorf(tl.x / minor) * minor
	var x1 := ceilf(br.x / minor) * minor
	var y0 := floorf(br.y / minor) * minor
	var y1 := ceilf(tl.y / minor) * minor
	var x := x0
	while x <= x1:
		var is_major := absf(x / major - roundf(x / major)) < 1e-6
		var a := _to_screen(Vector2(x, y0))
		var b := _to_screen(Vector2(x, y1))
		draw_line(a, b, GRID_MAJOR if is_major else GRID_MINOR, 1.0)
		if is_major:
			draw_string(ThemeDB.fallback_font, Vector2(a.x + 2, size.y - 24), Units.length(x) if Units.imperial else String.num(x,2),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9, GRID_MAJOR.darkened(0.3))
		x += minor
	var y := y0
	while y <= y1:
		var is_major := absf(y / major - roundf(y / major)) < 1e-6
		var a := _to_screen(Vector2(x0, y))
		var b := _to_screen(Vector2(x1, y))
		draw_line(a, b, GRID_MAJOR if is_major else GRID_MINOR, 1.0)
		if is_major:
			draw_string(ThemeDB.fallback_font, Vector2(4, a.y - 2), Units.length(y) if Units.imperial else String.num(y,2),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9, GRID_MAJOR.darkened(0.3))
		y += minor


func _polyline_world(pts: Array, color: Color, width: float, closed: bool) -> void:
	var n := pts.size()
	if n < 2:
		return
	for i in range(n - 1):
		draw_line(_to_screen(_v2(pts[i])), _to_screen(_v2(pts[i + 1])), color, width)
	if closed:
		draw_line(_to_screen(_v2(pts[n - 1])), _to_screen(_v2(pts[0])), color, width)


func _v2(p: Dictionary) -> Vector2:
	return Vector2(p.x, p.y)


func _dashed_world(a: Vector2, b: Vector2, color: Color) -> void:
	var sa := _to_screen(a)
	var sb := _to_screen(b)
	var total := sa.distance_to(sb)
	if total < 1.0:
		return
	var dir := (sb - sa) / total
	var t := 0.0
	while t < total:
		var t2 := minf(t + 8.0, total)
		draw_line(sa + dir * t, sa + dir * t2, color, 1.5)
		t = t2 + 6.0


func set_projection(next_mode: int) -> void:
	panning=false
	mode=next_mode
	_update_view_transform(hull.get("frames", []))
	queue_redraw()


func fit_view() -> void:
	panning=false
	view_scales.erase(mode)
	view_centers.erase(mode)
	_update_view_transform(hull.get("frames", []))
	queue_redraw()


func reset_views() -> void:
	panning=false
	view_scales.clear()
	view_centers.clear()
	_update_view_transform(hull.get("frames", []))
	queue_redraw()


func _update_view_transform(frames: Array) -> void:
	if view_scales.has(mode):
		var center: Vector2 = view_centers[mode]
		_scale=view_scales[mode]
		_origin=size*0.5-Vector2(center.x,-center.y)*_scale
	else:
		_fit(frames)


func _remember_view() -> void:
	view_scales[mode]=_scale
	view_centers[mode]=_to_world(size*0.5)


func _zoom(cursor: Vector2, factor: float, frames: Array) -> void:
	var anchor := _to_world(cursor)
	var previous := _scale
	_fit(frames)
	_scale=clampf(previous*factor,_scale*0.5,_scale*128.0)
	_origin=cursor-Vector2(anchor.x,-anchor.y)*_scale
	_remember_view()
	queue_redraw()

func _draw_neighbors(frames: Array) -> void:
	for offset in [-1,1]:
		var index: int=selected_frame+offset
		if index<0 or index>=frames.size():
			continue
		var previous: bool=offset<0
		var ink := Color("23578a") if previous else Color("006b52")
		var points: Array=frames[index].section
		for i in points.size():
			var a := _to_screen(_v2(points[i]))
			var b := _to_screen(_v2(points[(i+1)%points.size()]))
			if previous:
				draw_dashed_line(a,b,Color(ink,0.55),2.0,7.0)
			else:
				draw_line(a,b,Color(ink,0.55),2.0)
		var y := 40.0 if previous else 62.0
		draw_rect(Rect2(8,y-11,182,21),Color(BG,0.9))
		if previous:
			draw_dashed_line(Vector2(14,y),Vector2(45,y),ink,2.0,6.0)
		else:
			draw_line(Vector2(14,y),Vector2(45,y),ink,2.0)
		var label := "Предыдущий" if previous else "Следующий"
		draw_string(ThemeDB.fallback_font,Vector2(52,y+5),"%s №%d" % [label,index],HORIZONTAL_ALIGNMENT_LEFT,-1,13,ink)

func _draw_body(frames: Array) -> void:
	if neighbors:
		_draw_neighbors(frames)
	else:
		for i in range(frames.size()):
			if i != selected_frame:
				_polyline_world(frames[i].section, FRAME_FAINT, 1.0, true)
	var f: Dictionary = frames[clampi(selected_frame, 0, frames.size() - 1)]
	_polyline_world(f.section, FRAME_COLOR, 1.5, true)
	# Ручки точек: при симметрии редактируется правая половина (x ≥ 0).
	for pi in range(f.section.size()):
		var p: Dictionary = f.section[pi]
		if symmetry and p.x < -1e-9:
			continue
		var s := _to_screen(_v2(p))
		draw_circle(s, 4.0, Color.WHITE)
		draw_arc(s, 4.0, 0.0, TAU, 16, FRAME_COLOR, 1.5)
	if design_draft > 0.0:
		var tl := _to_world(Vector2.ZERO)
		var br := _to_world(size)
		_dashed_world(Vector2(tl.x, design_draft), Vector2(br.x, design_draft), WATER_COLOR)
		draw_string(ThemeDB.fallback_font, _to_screen(Vector2(br.x - 1.2, design_draft)) + Vector2(0, -4),
			"ВЛ %s" % Units.length(design_draft), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, WATER_COLOR)


func _draw_profile(frames: Array) -> void:
	var keel: Array = []
	var deck: Array = []
	for i in frames.size():
		var f: Dictionary = frames[i]
		var zmin := INF
		var zmax := -INF
		for p in f.section:
			zmin = minf(zmin, p.y)
			zmax = maxf(zmax, p.y)
		keel.append({"x": f.station, "y": zmin})
		deck.append({"x": f.station, "y": zmax})
		var a := _to_screen(Vector2(f.station, zmin))
		var b := _to_screen(Vector2(f.station, zmax))
		draw_line(a,b,FRAME_COLOR if i==selected_frame else FRAME_FAINT,2.0 if i==selected_frame else 1.0)
	_polyline_world(keel, FRAME_COLOR, 1.5, false)
	_polyline_world(deck, FRAME_COLOR, 1.5, false)
	if design_draft > 0.0:
		var tl := _to_world(Vector2.ZERO)
		var br := _to_world(size)
		_dashed_world(Vector2(tl.x, design_draft), Vector2(br.x, design_draft), WATER_COLOR)
		draw_string(ThemeDB.fallback_font, _to_screen(Vector2(br.x - 1.2, design_draft)) + Vector2(0, -4),
			"ВЛ %s" % Units.length(design_draft), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, WATER_COLOR)


func _draw_half_breadth(frames: Array) -> void:
	var edge: Array = []
	for f in frames:
		var hb := 0.0
		for p in f.section:
			hb = maxf(hb, absf(p.x))
		edge.append({"x": f.station, "y": hb})
	_polyline_world(edge, FRAME_COLOR, 1.5, false)
	if waterline.size() >= 2:
		var wl: Array = []
		for w in waterline:
			wl.append({"x": w.station_m, "y": w.half_breadth_m})
		_polyline_world(wl, WATER_COLOR, 1.5, false)
	var tl := _to_world(Vector2.ZERO)
	var br := _to_world(size)
	_dashed_world(Vector2(tl.x, 0.0), Vector2(br.x, 0.0), INK)
	draw_string(ThemeDB.fallback_font, _to_screen(Vector2(br.x - 1.6, 0.0)) + Vector2(0, 14),
		"ДП", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, INK)


func _deck_handles(d: Dictionary, frames: Array) -> Array[Vector2]:
	var handles: Array[Vector2] = []
	if mode==Mode.PROFILE:
		for p in DeckSurface.controls(d):
			handles.append(Vector2(lerpf(d.x[0],d.x[1],p[0]),p[1]))
	elif mode==Mode.BODY:
		var x: float = frames[selected_frame].station
		if x>=d.x[0] and x<=d.x[1]:
			var center := 0.0
			if d.get("follow_hull",false) and deck_geometry:
				var span: Vector2 = deck_geometry.span_at(active_deck,x,d.width)
				center=(span.x+span.y)*0.5
			handles.append(Vector2(center,DeckSurface.height(d,x)))
	return handles

func _draw_decks(frames: Array) -> void:
	var decks: Array = hull.get("decks",[])
	if mode==Mode.HALF_BREADTH:
		if deck_geometry:
			for i in decks.size():
				if not decks[i].get("follow_hull",false) or i>=deck_geometry.outlines.size():
					continue
				var outline: PackedVector3Array = deck_geometry.outlines[i]
				var points := PackedVector2Array()
				for j in range(1,outline.size(),2):
					points.append(_to_screen(Vector2(outline[j].x,-outline[j].z)))
				if points.size()>=2:
					draw_polyline(points,Color("22704e") if i==active_deck else Color("567d9a"),1.8,true)
		return
	for i in decks.size():
		var d: Dictionary = decks[i]
		var line := PackedVector2Array()
		var samples: Array[float] = []
		for j in 33:
			samples.append(float(j)/32.0)
		if mode==Mode.PROFILE:
			for p in DeckSurface.controls(d):
				samples.append(p[0])
			samples.sort()
		for u in samples:
			if mode==Mode.PROFILE:
				var x := lerpf(d.x[0],d.x[1],u)
				line.append(_to_screen(Vector2(x,DeckSurface.height(d,x,d.width*0.5))))
			else:
				var x: float = frames[selected_frame].station
				if x<d.x[0] or x>d.x[1]:
					break
				var span := Vector2(-0.5*d.width,0.5*d.width)
				if d.get("follow_hull",false) and deck_geometry:
					span=deck_geometry.span_at(i,x,d.width)
				var y := lerpf(span.x,span.y,u)
				var z: float = DeckSurface.edge_height(d,x)+d.camber*(1.0-pow(2.0*u-1.0,2.0))
				line.append(_to_screen(Vector2(y,z)))
		if line.size()<2:
			continue
		var tint := Color("22704e") if i==active_deck else Color("567d9a")
		draw_polyline(line,tint,2.4 if i==active_deck else 1.5,true)
		draw_string(ThemeDB.fallback_font,line[7]+Vector2(3,-7),d.name,
			HORIZONTAL_ALIGNMENT_LEFT,-1,12,tint)
		if mode==Mode.PROFILE and i==active_deck and d.has("promenade"):
			var glazed: Array=d.promenade
			var x0:=lerpf(d.x[0],d.x[1],float(glazed[0])*0.01)
			var x1:=lerpf(d.x[0],d.x[1],float(glazed[1])*0.01)
			_draw_promenade_strip(d,d.x[0],x0,Color("#897047"))
			_draw_promenade_strip(d,x0,x1,Color("#3480a2"))
			_draw_promenade_strip(d,x1,d.x[1],Color("#897047"))
			if d.has("saloon"):
				var door_x:=lerpf(d.x[0],d.x[1],float(d.saloon.at)*0.01)
				var door:=_to_screen(Vector2(door_x,DeckSurface.edge_height(d,door_x)))+Vector2(0.,-23.)
				draw_circle(door,3.8,Color("#a05832"))
				draw_string(ThemeDB.fallback_font,door+Vector2(7.,-4.),"Салон",
					HORIZONTAL_ALIGNMENT_LEFT,-1,12,Color("#794b37"))

		if deck_tools and i==active_deck:
			for point in _deck_handles(d,frames):
				draw_circle(_to_screen(point),5.0,tint)
				draw_circle(_to_screen(point),3.0,Color.WHITE)

func _draw_promenade_strip(d: Dictionary,a: float,b: float,tint: Color) -> void:
	if b-a<0.0001:
		return
	var points:=PackedVector2Array()
	for k in 21:
		var x:=lerpf(a,b,float(k)/20.0)
		points.append(_to_screen(Vector2(x,DeckSurface.edge_height(d,x)+0.05))+Vector2(0,-12))
	draw_polyline(points,tint,3.3,true)


func set_trace(active: bool) -> void:
	trace_active=active
	trace_points.clear()
	trace_changed.emit(0)
	queue_redraw()


func undo_trace_point() -> void:
	if not trace_points.is_empty():
		trace_points.pop_back()
		trace_changed.emit(trace_points.size())
		queue_redraw()


func _trace_click(screen: Vector2) -> void:
	if trace_points.size()>=TRACE_POINTS:
		return
	var world := _to_world(screen).snapped(Vector2.ONE*snap_step)
	if trace_points.is_empty():
		world.x=0.
	if world.y<0. or (not trace_points.is_empty() and (world.x<=0. or world.y<trace_points[-1].y or world.is_equal_approx(trace_points[-1]))):
		trace_hint.emit("Ставьте точки от киля вверх по правому борту.")
		return
	trace_points.append(world)
	trace_changed.emit(trace_points.size())
	queue_redraw()


func _draw_trace() -> void:
	var right := PackedVector2Array()
	var left := PackedVector2Array()
	for point in trace_points:
		right.append(_to_screen(point))
		left.append(_to_screen(Vector2(-point.x,point.y)))
	if right.size()>1:
		draw_polyline(right,FRAME_COLOR,2.0,true)
		draw_polyline(left,Color(FRAME_COLOR,0.42),1.5,true)
	for i in right.size():
		draw_circle(right[i],4.5,FRAME_COLOR)
		draw_string(ThemeDB.fallback_font,right[i]+Vector2(7,-7),str(i+1),HORIZONTAL_ALIGNMENT_LEFT,-1,12,INK)


func _gui_input(event: InputEvent) -> void:
	var frames: Array = hull.get("frames", [])
	if frames.is_empty() and mode==Mode.HALF_BREADTH:
		return
	var editing := _dragging or _deck_handle>=0
	if event is InputEventMouseButton:
		if event.button_index in [MOUSE_BUTTON_WHEEL_UP,MOUSE_BUTTON_WHEEL_DOWN]:
			if event.pressed and not editing and not panning:
				_zoom(event.position,1.25 if event.button_index==MOUSE_BUTTON_WHEEL_UP else 0.8,frames)
			accept_event()
			return
		if event.button_index==MOUSE_BUTTON_MIDDLE:
			panning=event.pressed and not editing
			accept_event()
			return
	if panning and event is InputEventMouseMotion:
		if event.button_mask & MOUSE_BUTTON_MASK_MIDDLE:
			_origin+=event.relative
			_remember_view()
			queue_redraw()
			accept_event()
			return
		panning=false
	if panning:
		accept_event()
		return
	var image = _active_underlay()
	if not editing and image and image.consume(event):
		accept_event()
		return
	if mode==Mode.PROFILE and pick_profile_station and event is InputEventMouseButton and event.pressed and event.button_index==MOUSE_BUTTON_LEFT:
		profile_station_picked.emit(snappedf(_to_world(event.position).x,snap_step))
		accept_event()
		return
	if frames.is_empty():
		if mode==Mode.BODY and trace_active and event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_LEFT and event.pressed:
			_trace_click(event.position)
			accept_event()
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_press(event.position, frames)
		elif _deck_handle>=0:
			_deck_handle=-1
			edit_finished.emit()
		elif _dragging:
			_dragging = false
			_drag_point = -1
			edit_finished.emit()
	elif event is InputEventMouseMotion and _deck_handle>=0:
		deck_height_dragged.emit(active_deck,_deck_handle,_to_world(event.position).y)
	elif event is InputEventMouseMotion and _dragging:
		var current := _v2(frames[selected_frame].section[_drag_point])
		var target := _axis_drag.target(_to_world(event.position), current, event.shift_pressed,
			symmetry and absf(current.x)<1e-9, 3.0 / _scale)
		if not event.shift_pressed or _axis_drag.axis>=0:
			point_dragged.emit(selected_frame, _drag_point, target, _axis_drag.axis)


func _press(pos: Vector2, frames: Array) -> void:
	var decks: Array = hull.get("decks",[])
	if deck_tools and active_deck>=0 and active_deck<decks.size():
		var handles := _deck_handles(decks[active_deck],frames)
		for i in handles.size():
			if _to_screen(handles[i]).distance_to(pos)<=9.0:
				_deck_handle=DeckSurface.CAMBER_HANDLE if mode==Mode.BODY else i
				edit_started.emit()
				return
	if mode == Mode.BODY:
		var f: Dictionary = frames[clampi(selected_frame, 0, frames.size() - 1)]
		var nearest := 8.0
		_drag_point=-1
		for pi in range(f.section.size()):
			var p: Dictionary = f.section[pi]
			if symmetry and p.x < -1e-9:
				continue
			var distance := _to_screen(_v2(p)).distance_to(pos)
			if distance<=nearest:
				nearest=distance
				_drag_point=pi
		if _drag_point>=0:
			_dragging=true
			_axis_drag.begin(_to_world(pos), _v2(f.section[_drag_point]))
			edit_started.emit()
			return
		if neighbors:
			return
	# Клик мимо ручки — выбор ближайшего шпангоута.
	var best := -1
	var best_d := 24.0
	for i in range(frames.size()):
		for p in frames[i].section:
			var wp := Vector2(p.x, p.y) if mode == Mode.BODY else Vector2(frames[i].station, p.y)
			var d := _to_screen(wp).distance_to(pos)
			if d < best_d:
				best_d = d
				best = i
	if best >= 0:
		frame_clicked.emit(best)
