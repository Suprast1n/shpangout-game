extends "res://scripts/paired_plot.gd"
## Увеличенная схема. Положение конца надреза задаёт глубина из Rust.
## Ширина линии условна. Выносная размерная линия показывает толщину.
signal change_angle
var model
var zoom := false
const STEEL := Color("4a6474")
const INK := Color("0a1e2b")
const ALERT := Color("ff9475")

func build(trial,_rough: bool) -> void:
	model = trial
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND

func angle(close: bool) -> void:
	zoom = close
	refresh()

func refresh() -> void:
	queue_redraw()

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index==MOUSE_BUTTON_LEFT:
		change_angle.emit()
		accept_event()

func _draw() -> void:
	card(0,0,770,492)
	text(24,36,"Поперечный срез шва",21)
	text(388,35,"У вершины надреза" if zoom else "Вся толщина листа",16,BRASS,357,HORIZONTAL_ALIGNMENT_RIGHT)
	var low := 1.6 if zoom else 0.
	var width: float = model.thickness-low
	var right := 667.
	var left := 91.
	var scale_x: float = (right-left)/width
	var tip: float = right-scale_x*(model.thickness-model.depth)
	var wet: bool = model.length_mm>0.
	for i in 9:
		var x := left+(right-left)*i/8.
		draw_line(Vector2(x,93.),Vector2(x,109.),MUTED)
		if i%2==0:
			text(x-30.,83.,num(low+width*i/8.),15,MUTED,60,HORIZONTAL_ALIGNMENT_CENTER)
	text(712,83,"мм",15,MUTED)
	draw_rect(Rect2(24,109,left-24.,194),STEEL.darkened(.2) if zoom else Color("185464"))
	draw_rect(Rect2(left,109,right-left,194),STEEL)
	draw_rect(Rect2(right,109,78,194),INK)
	for i in range(-9,29):
		var x := left+i*20.
		var a := maxf(left,x)
		var b := minf(right,x+194.)
		draw_line(Vector2(a,109.+a-x),Vector2(b,109.+b-x),Color("577584"),1.,true)
	var path := PackedVector2Array()
	if zoom:
		path.append(Vector2(24.,206.))
		draw_dashed_line(Vector2(left,109),Vector2(left,303),MUTED,1.,6.)
	path.append(Vector2(left,206.))
	for i in range(1,13):
		var t := i/12.
		path.append(Vector2(lerpf(left,tip,t),206.+(1.-t)*sin(i*1.83)*6.))
	draw_polyline(path,INK,9.,true)
	draw_polyline(path,SEA if wet else BRASS,3.,true)
	draw_circle(path[-1],6.,ALERT if wet else BRASS,true,-1.,true)
	if wet:
		if absf(model.ml_s)>1e-8:
			var s := signf(model.ml_s)
			var end := Vector2(698.+24.*s,206.)
			draw_line(Vector2(698.-24.*s,206.),end,SEA,3.,true)
			draw_polyline(PackedVector2Array([end+Vector2(-13.*s,-9.),end,end+Vector2(-13.*s,9.)]),SEA,3.,true)
	else:
		draw_line(Vector2(tip,216.),Vector2(tip,269.),BRASS,1.)
		draw_line(Vector2(tip,263.),Vector2(right,263.),BRASS,2.)
		draw_line(Vector2(right,253.),Vector2(right,272.),BRASS,1.)
		text(tip-207.,269.,"Остаток   "+num((model.thickness-model.depth)*1000.,1)+" мкм",16,TEXT,193,HORIZONTAL_ALIGNMENT_RIGHT)
	text(24,333,"К левому трюму" if zoom else "Левый трюм",16,SEA)
	text(439,333,"Правый трюм",16,SEA if wet else MUTED,306,HORIZONTAL_ALIGNMENT_RIGHT)
	draw_line(Vector2(24,360),Vector2(746,360),LINE)
	if wet:
		text(24,395,"Сквозной участок   "+num(model.length_mm,4)+" мм",19,ALERT)
		text(24,429,"Поток меняется вместе с напором и раскрытием кромок.",16,TEXT)
	else:
		text(24,395,"Глубина   "+num(model.depth,4)+" мм",19,BRASS)
		text(24,429,"Между вершиной надреза и правым трюмом ещё есть сплошной металл.",16,TEXT)
	text(24,465,"Схема   /   По масштабу показана глубина. Ширина линии условна.",15,MUTED)
