extends Control
## ПАКЕТ 010 (Фаза 5): простой график для отчёта «Почему это произошло?».
## Рисует ТОЛЬКО числа из DTO ядра (эпюры M/V, кривая GZ, ряды самописца) —
## никакой физики GDScript не считает (AGENTS.md, v9).

var x_data: PackedFloat64Array = PackedFloat64Array()
var y_data: PackedFloat64Array = PackedFloat64Array()
var title: String = ""
var y_unit: String = ""
var line_color: Color = Color("#1565C0")
var zero_line: bool = true

const MARGIN_L := 56.0
const MARGIN_R := 12.0
const MARGIN_T := 24.0
const MARGIN_B := 28.0
const BG := Color("#F5F5F0")
const GRID := Color("#E0E0E0")
const AXIS := Color("#B0B0B0")
const TEXT := Color("#37474F")

func set_data(x: PackedFloat64Array, y: PackedFloat64Array, p_title: String, p_unit: String, p_color: Color) -> void:
	x_data = x
	y_data = y
	title = p_title
	y_unit = p_unit
	line_color = p_color
	queue_redraw()

func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), BG)
	var plot := Rect2(MARGIN_L, MARGIN_T, size.x - MARGIN_L - MARGIN_R, size.y - MARGIN_T - MARGIN_B)
	if plot.size.x <= 0.0 or plot.size.y <= 0.0:
		return
	var font := ThemeDB.fallback_font
	draw_string(font, Vector2(MARGIN_L, 16), title, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, TEXT)
	if x_data.is_empty() or y_data.is_empty() or x_data.size() != y_data.size():
		draw_string(font, plot.position + plot.size * 0.5, "нет данных", HORIZONTAL_ALIGNMENT_LEFT, -1, 13, AXIS)
		return
	var x_min: float = x_data[0]
	var x_max: float = x_data[0]
	var y_min: float = 0.0
	var y_max: float = 0.0
	for i in range(x_data.size()):
		x_min = minf(x_min, x_data[i])
		x_max = maxf(x_max, x_data[i])
		y_min = minf(y_min, y_data[i])
		y_max = maxf(y_max, y_data[i])
	if x_max - x_min < 1e-12:
		x_max = x_min + 1.0
	if y_max - y_min < 1e-12:
		y_max = y_min + 1.0
	var pad := (y_max - y_min) * 0.08
	y_min -= pad
	y_max += pad
	# Сетка: 4 горизонтали + 5 вертикалей с подписями.
	for g in range(5):
		var fy := float(g) / 4.0
		var py := plot.position.y + plot.size.y * (1.0 - fy)
		draw_line(Vector2(plot.position.x, py), Vector2(plot.end.x, py), GRID, 1.0)
		var val := lerpf(y_min, y_max, fy)
		draw_string(font, Vector2(4, py + 4), _fmt(val), HORIZONTAL_ALIGNMENT_LEFT, MARGIN_L - 8, 10, TEXT)
	for g in range(6):
		var fx := float(g) / 5.0
		var px := plot.position.x + plot.size.x * fx
		draw_line(Vector2(px, plot.position.y), Vector2(px, plot.end.y), GRID, 1.0)
		var valx := lerpf(x_min, x_max, fx)
		draw_string(font, Vector2(px - 14, plot.end.y + 16), _fmt(valx), HORIZONTAL_ALIGNMENT_LEFT, 40, 10, TEXT)
	draw_rect(plot, AXIS, false, 1.0)
	# Нулевая линия (для эпюр M/V и GZ знак важен).
	if zero_line and y_min < 0.0 and y_max > 0.0:
		var zy := plot.position.y + plot.size.y * (1.0 - (0.0 - y_min) / (y_max - y_min))
		draw_line(Vector2(plot.position.x, zy), Vector2(plot.end.x, zy), AXIS, 1.5)
	# Ломаная данных.
	var pts := PackedVector2Array()
	for i in range(x_data.size()):
		var fx := (x_data[i] - x_min) / (x_max - x_min)
		var fy := (y_data[i] - y_min) / (y_max - y_min)
		pts.append(Vector2(plot.position.x + plot.size.x * fx, plot.position.y + plot.size.y * (1.0 - fy)))
	if pts.size() >= 2:
		draw_polyline(pts, line_color, 2.0, true)
	elif pts.size() == 1:
		draw_circle(pts[0], 3.0, line_color)
	draw_string(font, Vector2(plot.end.x - 60, plot.position.y + 12), y_unit, HORIZONTAL_ALIGNMENT_LEFT, 60, 11, TEXT)

func _fmt(v: float) -> String:
	if absf(v) >= 1000.0:
		return "%.0f" % v
	if absf(v) >= 10.0:
		return "%.1f" % v
	return "%.2f" % v
