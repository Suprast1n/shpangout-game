extends Control
## Высота нижней точки в долях высоты борта. Одна ручка на шпангоут.
const Units := preload("res://scripts/bench/length_units.gd")
var rise: Array[float] = []
var height_m := 0.0
var length_m := 0.0
var active := -1

func configure(seed: Dictionary) -> void:
	custom_minimum_size = Vector2(510,230)
	height_m = seed.height
	length_m = seed.length
	if rise.size()!=seed.count:
		rise.resize(seed.count)
		reset()
	active = -1
	queue_redraw()

func reset() -> void:
	rise.fill(0.0)
	queue_redraw()

func _at(i: int) -> Vector2:
	return Vector2(24+(size.x-48)*i/(rise.size()-1),size.y-42-rise[i]*(size.y-78))

func _draw() -> void:
	if rise.is_empty():
		return
	var font := get_theme_default_font()
	draw_rect(Rect2(Vector2.ZERO,size),Color("112333"))
	draw_string(font,Vector2(12,21),"Корма",HORIZONTAL_ALIGNMENT_LEFT,-1,14)
	draw_string(font,Vector2(size.x-55,21),"Нос",HORIZONTAL_ALIGNMENT_LEFT,-1,14)
	var line := PackedVector2Array([Vector2(24,36)])
	for i in rise.size():
		var p := _at(i)
		draw_line(Vector2(p.x,36),p,Color("3a6176"),1)
		line.append(p)
	line.append(Vector2(size.x-24,36))
	draw_line(line[0],line[-1],Color("72ebd1"),2)
	draw_polyline(line,Color("ffb55d"),3,true)
	for i in rise.size():
		draw_circle(_at(i),4,Color.WHITE if i==active else Color("ffb55d"))
	var hint := "Длина %s   ·   Высота борта %s" % [Units.length(length_m,0.01),Units.length(height_m,0.01)]
	if active>=0:
		hint = "Шпангоут %d   ·   Подъём %s" % [active,Units.length(rise[active]*height_m,0.01)]
	draw_string(font,Vector2(14,size.y-12),hint,HORIZONTAL_ALIGNMENT_LEFT,-1,14)

func _gui_input(event: InputEvent) -> void:
	if rise.is_empty():
		return
	if event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_LEFT:
		if not event.pressed:
			active = -1
			queue_redraw()
			return
	elif not (event is InputEventMouseMotion and active>=0 and event.button_mask&MOUSE_BUTTON_MASK_LEFT):
		return
	var i := clampi(roundi((event.position.x-24)/(size.x-48)*(rise.size()-1)),0,rise.size()-1)
	var value := clampf((size.y-42-event.position.y)/(size.y-78),0,0.95)
	if active>=0 and i!=active:
		var old := rise[active]
		for j in range(mini(active,i),maxi(active,i)+1):
			rise[j] = lerpf(old,value,float(j-active)/(i-active))
	rise[i] = value
	active = i
	queue_redraw()
