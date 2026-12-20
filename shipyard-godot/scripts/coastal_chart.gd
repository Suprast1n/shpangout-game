extends Control
## План района из тех же метров X/Z, что и у 3D-берега.
var region: Node
var center := Vector2.ZERO
var zoom := 0.30
var marker: Variant = null
var point := Vector2.ZERO
var heading := Vector2.RIGHT
var close_button := Button.new()
var follow_button := Button.new()
var drag := false

signal close_requested


func setup(source: Node) -> void:
	region=source
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter=Control.MOUSE_FILTER_STOP
	focus_mode=Control.FOCUS_NONE
	close_button.text="Закрыть · M"
	follow_button.text="К судну"
	for b in [close_button,follow_button]:
		b.focus_mode=Control.FOCUS_NONE
		add_child(b)
		b.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
		b.offset_top=23.
		b.offset_bottom=64.
	close_button.offset_left=-156.
	close_button.offset_right=-24.
	follow_button.offset_left=-262.
	follow_button.offset_right=-167.
	close_button.pressed.connect(func():close_requested.emit())
	follow_button.pressed.connect(func():center=point; queue_redraw())
	center=region.landmarks[0].point.lerp(region.landmarks[2].point,0.5)
	zoom=clampf(get_viewport_rect().size.x/3700.,0.17,0.52)
	hide()


func track(pose: Transform3D) -> void:
	point=Vector2(pose.origin.x,pose.origin.z)
	var x := pose.basis.x
	var current := Vector2(x.x,x.z)
	if current.length_squared()>0.01:
		heading=current.normalized()
	if visible:
		queue_redraw()


func project(world: Vector2) -> Vector2:
	return size*0.5+(world-center)*zoom


func unproject(screen: Vector2) -> Vector2:
	return center+(screen-size*0.5)/zoom


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.button_index==MOUSE_BUTTON_MIDDLE:
			drag=event.pressed
		elif event.pressed:
			match event.button_index:
				MOUSE_BUTTON_LEFT: marker=unproject(event.position)
				MOUSE_BUTTON_RIGHT: marker=null
				MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN:
					var cursor := unproject(event.position)
					var factor := 1.24 if event.button_index==MOUSE_BUTTON_WHEEL_UP else 1.0/1.24
					zoom=clampf(zoom*factor,0.075,4.0)
					center+=cursor-unproject(event.position)
		queue_redraw()
		accept_event()
	elif event is InputEventMouseMotion and drag:
		center-=event.relative/zoom
		queue_redraw()
		accept_event()


func _draw() -> void:
	if not region:
		return
	var font := ThemeDB.fallback_font
	var ink := Color("#d7e4dc")
	var gold := Color("#f0c983")
	draw_rect(Rect2(Vector2.ZERO,size),Color("#153944"))
	var lo := unproject(Vector2.ZERO)
	var hi := unproject(size)
	var step: float=1852.0 if zoom<0.17 else (500.0 if zoom<0.8 else (100.0 if zoom<2.1 else 50.0))
	var grid := Color("#31535b")
	for i in range(floori(lo.x/step),ceili(hi.x/step)):
		var x := project(Vector2(i*step,0)).x
		draw_line(Vector2(x,0),Vector2(x,size.y),grid)
	for i in range(floori(lo.y/step),ceili(hi.y/step)):
		var y := project(Vector2(0,i*step)).y
		draw_line(Vector2(0,y),Vector2(size.x,y),grid)
	for shape in region.chart_land:
		var points := PackedVector2Array()
		for p in shape:
			points.append(project(p))
		if points.size()<3:
			continue
		draw_colored_polygon(points,Color("#a6aa87"))
		points.append(points[0])
		draw_polyline(points,Color("#dece99"),1.8,true)
	for m in region.landmarks:
		var at := project(m.point)
		if m.kind=="light":
			draw_circle(at,10.0,Color("#1c424b"),true)
			draw_circle(at,9.0,gold,false,1.3,true)
			draw_line(at+Vector2(-13,0),at+Vector2(13,0),gold,1.5,true)
			draw_line(at+Vector2(0,-13),at+Vector2(0,13),gold,1.5,true)
		else:
			draw_rect(Rect2(at-Vector2(6,6),Vector2(12,12)),Color("#233e3d"))
			draw_rect(Rect2(at-Vector2(6,6),Vector2(12,12)),gold,false,1.7)
		draw_rect(Rect2(at+Vector2(13,-19),Vector2(font.get_string_size(m.name,HORIZONTAL_ALIGNMENT_LEFT,-1,15).x+13,23)),Color("#14343e"))
		draw_string(font,at+Vector2(19,-2),m.name,HORIZONTAL_ALIGNMENT_LEFT,-1,15,ink)
	var boat := project(point)
	if marker!=null:
		var mark := project(marker)
		draw_dashed_line(boat,mark,gold,1.4,8.0)
		draw_circle(mark,7.0,gold,false,2.0,true)
	var side := heading.orthogonal()
	draw_colored_polygon(PackedVector2Array([boat+heading*13.,boat-heading*9.+side*7.,boat-heading*5.,boat-heading*9.-side*7.]),Color("#67e0f0"))
	draw_rect(Rect2(Vector2.ZERO,Vector2(size.x,84.)),Color("#0d242e"))
	draw_string(font,Vector2(27,39),"ПРИБРЕЖНЫЙ РАЙОН",HORIZONTAL_ALIGNMENT_LEFT,-1,24,gold)
	draw_string(font,Vector2(28,66),"Верфь  /  Седой мыс  /  Мысовой причал",HORIZONTAL_ALIGNMENT_LEFT,-1,14,ink)
	var rose := Vector2(size.x-54.,116.)
	draw_string(font,rose+Vector2(-5.,8.),"С",HORIZONTAL_ALIGNMENT_LEFT,-1,15,ink)
	draw_colored_polygon(PackedVector2Array([rose-Vector2(0,24),rose+Vector2(5,-3),rose+Vector2(-5,-3)]),gold)
	draw_rect(Rect2(Vector2(0,size.y-55),Vector2(size.x,55)),Color("#102b34"))
	var meter := 500.0 if zoom<=0.6 else (100.0 if zoom<=2.4 else 25.0)
	var bar := Vector2(26.,size.y-21.)
	draw_line(bar,bar+Vector2(meter*zoom,0),ink,2.)
	for dx in [0.,meter*zoom]:
		draw_line(bar+Vector2(dx,-4),bar+Vector2(dx,4),ink,1.4)
	draw_string(font,bar+Vector2(0,-8),"%d м" % meter,HORIZONTAL_ALIGNMENT_LEFT,-1,13,ink)
	var status := "Колесо — масштаб · СКМ — сдвиг · ЛКМ — метка · ПКМ — убрать метку"
	if marker!=null:
		status="До метки: %.2f мили · линия по прямой, не фарватер" % (point.distance_to(marker)/1852.)
	draw_string(font,Vector2(350.,size.y-21.),status,HORIZONTAL_ALIGNMENT_LEFT,-1,14,ink)
