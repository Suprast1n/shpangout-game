extends Control
## ПАКЕТ 011 (Фаза 3): 2D-вид чертежа на миллиметровке, скин blueprint-lite (v6/v7).
## GDScript только рисует JSON чертежа и передаёт правки мыши в редактор:
## вся геометрия/физика — в ядре (тонкий мост, AGENTS.md).
## Виды: «Сечение» (корпусной план), «Бок» (профиль), «Полуширота».

signal edit_started()                       ## начало перетаскивания точки (undo-снимок)
signal edit_finished()                      ## конец перетаскивания
signal point_dragged(frame_idx: int, point_idx: int, pos: Vector2)  ## мировые coords сечения
signal frame_clicked(frame_idx: int)        ## выбор шпангоута кликом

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
var _dragging := false
var _drag_point: int = -1


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	custom_minimum_size = Vector2(320, 240)


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), BG)
	var frames: Array = hull.get("frames", [])
	if frames.is_empty():
		draw_string(ThemeDB.fallback_font, Vector2(16, 32), "Чертёж не загружен",
			HORIZONTAL_ALIGNMENT_LEFT, -1, 14, INK)
		return
	_fit(frames)
	_draw_grid()
	match mode:
		Mode.BODY:
			_draw_body(frames)
		Mode.PROFILE:
			_draw_profile(frames)
		Mode.HALF_BREADTH:
			_draw_half_breadth(frames)
	var titles := ["Сечение (корпусной план)", "Бок (профиль)", "Полуширота"]
	draw_string(ThemeDB.fallback_font, Vector2(12, 20), titles[mode],
		HORIZONTAL_ALIGNMENT_LEFT, -1, 14, INK)
	draw_string(ThemeDB.fallback_font, Vector2(12, size.y - 10),
		"ЛКМ: выбрать шпангоут, тянуть точку · снап %s м · сетка в метрах" % String.num(snap_step,2),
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
		return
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
	for s in [0.1, 0.25, 0.5, 1.0, 2.0, 5.0, 10.0]:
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
			draw_string(ThemeDB.fallback_font, Vector2(a.x + 2, size.y - 24), String.num(x,2),
				HORIZONTAL_ALIGNMENT_LEFT, -1, 9, GRID_MAJOR.darkened(0.3))
		x += minor
	var y := y0
	while y <= y1:
		var is_major := absf(y / major - roundf(y / major)) < 1e-6
		var a := _to_screen(Vector2(x0, y))
		var b := _to_screen(Vector2(x1, y))
		draw_line(a, b, GRID_MAJOR if is_major else GRID_MINOR, 1.0)
		if is_major:
			draw_string(ThemeDB.fallback_font, Vector2(4, a.y - 2), String.num(y,2),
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


func _draw_body(frames: Array) -> void:
	for i in range(frames.size()):
		if i == selected_frame:
			continue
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
			"ВЛ %.2f м" % design_draft, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, WATER_COLOR)


func _draw_profile(frames: Array) -> void:
	var keel: Array = []
	var deck: Array = []
	for f in frames:
		var zmin := INF
		var zmax := -INF
		for p in f.section:
			zmin = minf(zmin, p.y)
			zmax = maxf(zmax, p.y)
		keel.append({"x": f.station, "y": zmin})
		deck.append({"x": f.station, "y": zmax})
		var a := _to_screen(Vector2(f.station, zmin))
		var b := _to_screen(Vector2(f.station, zmax))
		draw_line(a, b, FRAME_FAINT, 1.0)
	_polyline_world(keel, FRAME_COLOR, 1.5, false)
	_polyline_world(deck, FRAME_COLOR, 1.5, false)
	if design_draft > 0.0:
		var tl := _to_world(Vector2.ZERO)
		var br := _to_world(size)
		_dashed_world(Vector2(tl.x, design_draft), Vector2(br.x, design_draft), WATER_COLOR)
		draw_string(ThemeDB.fallback_font, _to_screen(Vector2(br.x - 1.2, design_draft)) + Vector2(0, -4),
			"ВЛ %.2f м" % design_draft, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, WATER_COLOR)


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


func _gui_input(event: InputEvent) -> void:
	var frames: Array = hull.get("frames", [])
	if frames.is_empty():
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_press(event.position, frames)
		elif _dragging:
			_dragging = false
			_drag_point = -1
			edit_finished.emit()
	elif event is InputEventMouseMotion and _dragging:
		point_dragged.emit(selected_frame, _drag_point, _to_world(event.position))


func _press(pos: Vector2, frames: Array) -> void:
	if mode == Mode.BODY:
		var f: Dictionary = frames[clampi(selected_frame, 0, frames.size() - 1)]
		for pi in range(f.section.size()):
			var p: Dictionary = f.section[pi]
			if symmetry and p.x < -1e-9:
				continue
			if _to_screen(_v2(p)).distance_to(pos) <= 8.0:
				_dragging = true
				_drag_point = pi
				edit_started.emit()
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
