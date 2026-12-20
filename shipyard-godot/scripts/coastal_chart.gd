extends Control
## План района из тех же метров X/Z, что и у 3D-берега.
var region: Node
var atlas: Node
var depth_ship: Node
var current_ship: Node
var cursor_point: Variant = null
var traffic_marker: Variant = null
var traffic_heading := Vector2.LEFT
var world_view := false
var local_center := Vector2.ZERO
var local_zoom := 0.30
var chart_button := Button.new()
var routes_button := CheckButton.new()
var strait_button := Button.new()
var marker_name := ""
var center := Vector2.ZERO
var zoom := 0.30
var marker: Variant = null
var point := Vector2.ZERO
var heading := Vector2.RIGHT
var close_button := Button.new()
var follow_button := Button.new()
var drag := false

signal close_requested


func setup(source: Node, ocean: Node) -> void:
	region=source
	atlas=ocean
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter=Control.MOUSE_FILTER_STOP
	focus_mode=Control.FOCUS_NONE
	close_button.text="Закрыть · M"
	follow_button.text="К судну"
	chart_button.text="Океан"
	routes_button.text="Линии"
	routes_button.button_pressed=true
	for b in [close_button,follow_button,chart_button,routes_button]:
		b.focus_mode=Control.FOCUS_NONE
		add_child(b)
		b.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
		b.offset_top=23.
		b.offset_bottom=64.
	close_button.offset_left=-156.
	close_button.offset_right=-24.
	follow_button.offset_left=-262.
	follow_button.offset_right=-167.
	chart_button.offset_left=-367.
	chart_button.offset_right=-274.
	routes_button.offset_left=-475.
	routes_button.offset_right=-379.
	routes_button.hide()
	strait_button.text="Пролив"
	strait_button.focus_mode=Control.FOCUS_NONE
	add_child(strait_button)
	strait_button.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	strait_button.offset_left=-475.
	strait_button.offset_right=-379.
	strait_button.offset_top=23.
	strait_button.offset_bottom=64.
	strait_button.visible=region.strait_enabled
	strait_button.pressed.connect(_focus_strait)
	chart_button.pressed.connect(func():show_world(not world_view))
	routes_button.toggled.connect(func(_value: bool):queue_redraw())
	close_button.pressed.connect(func():close_requested.emit())
	follow_button.pressed.connect(_focus_vessel)
	center=region.landmarks[0].point.lerp(region.landmarks[2].point,0.5)
	zoom=clampf(get_viewport_rect().size.x/3700.,0.17,0.52)
	hide()


func show_world(on: bool) -> void:
	if world_view==on:
		return
	if on:
		local_center=center
		local_zoom=zoom
		center=atlas.bounds.get_center()
		zoom=minf(size.x*0.84/atlas.bounds.size.x,(size.y-190.)/atlas.bounds.size.y)
	else:
		center=local_center if local_center.distance_to(point)<3500. else point
		zoom=local_zoom
	world_view=on
	chart_button.text="Район" if on else "Океан"
	routes_button.visible=on
	strait_button.visible=not on and region.strait_enabled
	queue_redraw()


func _focus_strait() -> void:
	if not region.strait_enabled:
		return
	if world_view:
		show_world(false)
	center=Vector2(region.strait_ports[0].point).lerp(region.strait_ports[1].point,0.5)+Vector2(0.,-220.)
	zoom=clampf(minf((size.x-90.)/3040.,(size.y-162.)/1070.),0.12,0.62)
	queue_redraw()


func _focus_vessel() -> void:
	if world_view:
		show_world(false)
	center=point
	queue_redraw()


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
				MOUSE_BUTTON_LEFT:
					marker=unproject(event.position)
					marker_name=""
					for port in atlas.ports:
						if project(port.point).distance_to(event.position)<13.0:
							marker=port.channel
							marker_name=port.name+" · "+port.description
							break
					if not world_view and region.strait_enabled:
						for port in region.strait_ports.slice(1):
							if project(port.point).distance_to(event.position)<13.0:
								marker=port.approach
								marker_name=port.name
								break
				MOUSE_BUTTON_RIGHT:
					marker=null
					marker_name=""
				MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN:
					var cursor := unproject(event.position)
					var factor := 1.24 if event.button_index==MOUSE_BUTTON_WHEEL_UP else 1.0/1.24
					zoom=clampf(zoom*factor,0.0025,4.0)
					center+=cursor-unproject(event.position)
		queue_redraw()
		accept_event()
	elif event is InputEventMouseMotion:
		if drag:
			center-=event.relative/zoom
		cursor_point=unproject(event.position)
		queue_redraw()
		accept_event()


func _draw() -> void:
	if not region or size.x<60.0 or size.y<145.0:
		return
	var font := ThemeDB.fallback_font
	var ink := Color("#d7e4dc")
	var gold := Color("#f0c983")
	draw_rect(Rect2(Vector2.ZERO,size),Color("#153944"))
	var lo := unproject(Vector2.ZERO)
	var hi := unproject(size)
	var step: float=1852.0 if zoom<0.17 else (500.0 if zoom<0.8 else (100.0 if zoom<2.1 else 50.0))
	if world_view:
		step=10000.0 if zoom<0.025 else 5000.0
	var grid := Color("#31535b")
	for i in range(floori(lo.x/step),ceili(hi.x/step)):
		var x := project(Vector2(i*step,0)).x
		draw_line(Vector2(x,0),Vector2(x,size.y),grid)
	for i in range(floori(lo.y/step),ceili(hi.y/step)):
		var y := project(Vector2(0,i*step)).y
		draw_line(Vector2(0,y),Vector2(size.x,y),grid)
	for mainland in atlas.polygons:
		_draw_shore(mainland,Color("#a8ae87"))
	if world_view and routes_button.button_pressed:
		_draw_routes(font)
	for port in atlas.ports:
		var anchor := project(port.point)
		if not Rect2(Vector2(15.,88.),size-Vector2(30.,144.)).has_point(anchor):
			continue
		var tint := Color("#88d6eb") if port.kind=="passenger" else Color("#f0be71")
		if port.kind=="passenger":
			draw_circle(anchor,7.0,tint,false,2.1,true)
		else:
			draw_rect(Rect2(anchor-Vector2(6,6),Vector2(12,12)),tint,false,2.1)
		var width := font.get_string_size(port.name,HORIZONTAL_ALIGNMENT_LEFT,-1,15).x
		var shift := 12.0 if anchor.x<size.x-width-24. else -width-12.0
		var title_pos := anchor+Vector2(shift,-8.)
		draw_rect(Rect2(title_pos+Vector2(-5.,-16.),Vector2(width+10.,21.)),Color("#14343e"))
		draw_string(font,title_pos,port.name,HORIZONTAL_ALIGNMENT_LEFT,-1,15,ink)
	if world_view and zoom<0.019:
		for m in atlas.names:
			var at := project(m.point)
			var w := font.get_string_size(m.label,HORIZONTAL_ALIGNMENT_LEFT,-1,16).x
			draw_string(font,at-Vector2(w*0.5,0),m.label,HORIZONTAL_ALIGNMENT_LEFT,-1,16,Color("#2b4543"))
	if not world_view and depth_ship:
		_draw_depth(font,region.depth_patch,region.channel_marks)
		if region.strait_enabled:
			_draw_depth(font,region.strait_bank,region.strait_marks)
	for shape in region.chart_land if not world_view else []:
		var points := PackedVector2Array()
		for p in shape:
			points.append(project(p))
		if points.size()<3:
			continue
		draw_colored_polygon(points,Color("#a6aa87"))
		points.append(points[0])
		draw_polyline(points,Color("#dece99"),1.8,true)
	if not world_view and region.strait_enabled:
		_draw_strait(font)

	if not world_view and current_ship:
		_draw_current()
	for m in region.landmarks if not world_view else [region.landmarks[0]]:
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
	if not world_view and traffic_marker is Vector2:
		var contact := project(traffic_marker)
		var ink_mark := Color("#f0a75c")
		var tangent:=traffic_heading.orthogonal()
		draw_colored_polygon(PackedVector2Array([contact+traffic_heading*7.0,
			contact-traffic_heading*5.0-tangent*3.0,
			contact-traffic_heading*5.0+tangent*3.0]),ink_mark)
	var boat := project(point)
	if marker!=null:
		var mark := project(marker)
		draw_dashed_line(boat,mark,gold,1.4,8.0)
		draw_circle(mark,7.0,gold,false,2.0,true)
	var side := heading.orthogonal()
	draw_colored_polygon(PackedVector2Array([boat+heading*13.,boat-heading*9.+side*7.,boat-heading*5.,boat-heading*9.-side*7.]),Color("#67e0f0"))
	draw_rect(Rect2(Vector2.ZERO,Vector2(size.x,84.)),Color("#0d242e"))
	draw_string(font,Vector2(27,39),"СЕВЕРНЫЙ ОКЕАН" if world_view else "ПРИБРЕЖНЫЙ РАЙОН",HORIZONTAL_ALIGNMENT_LEFT,-1,24,gold)
	draw_string(font,Vector2(28,66),"Вестмарк  /  Остэрн   ·   ○ пассажирские порты   □ грузовые порты" if world_view else "Охра — мелководье  ·  стрелки — течение  ·  «Пролив» — обе трассы",HORIZONTAL_ALIGNMENT_LEFT,-1,14,ink)
	var rose := Vector2(size.x-54.,116.)
	draw_string(font,rose+Vector2(-5.,8.),"С",HORIZONTAL_ALIGNMENT_LEFT,-1,15,ink)
	draw_colored_polygon(PackedVector2Array([rose-Vector2(0,24),rose+Vector2(5,-3),rose+Vector2(-5,-3)]),gold)
	draw_rect(Rect2(Vector2(0,size.y-55),Vector2(size.x,55)),Color("#102b34"))
	var meter := (10000.0 if zoom<0.015 else 5000.0) if world_view else (500.0 if zoom<=0.6 else (100.0 if zoom<=2.4 else 25.0))
	var bar := Vector2(26.,size.y-21.)
	draw_line(bar,bar+Vector2(meter*zoom,0),ink,2.)
	for dx in [0.,meter*zoom]:
		draw_line(bar+Vector2(dx,-4),bar+Vector2(dx,4),ink,1.4)
	draw_string(font,bar+Vector2(0,-8),("%d км" % (meter/1000.) if meter>=1000. else "%d м" % meter),HORIZONTAL_ALIGNMENT_LEFT,-1,13,ink)
	var status := "Колесо — масштаб · СКМ — сдвиг · ЛКМ — метка · ПКМ — убрать метку"
	if marker!=null:
		status="%s · %.2f мор. мили по прямой" % [marker_name if not marker_name.is_empty() else "Метка",point.distance_to(marker)/1852.]
	if not world_view:
		var at: Variant=marker if marker!=null else cursor_point
		if at is Vector2:
			var sounding: float=depth_ship.coastal_sounding(at.x,at.y) if depth_ship else -1.0
			var flow: Vector2=current_ship.water_current_at(at.x,at.y) if current_ship else Vector2.ZERO
			if sounding>0.0 or flow.length()>0.03:
				var sound_text := "Глубина %.2f м" % sounding if sounding>0.0 else "Нет отметки глубины"
				var flow_text := " течение %.1f уз на %03d°" % [
					flow.length()*1.943844,roundi(fposmod(rad_to_deg(atan2(flow.x,-flow.y)),360.0))%360]
				if flow.length()<0.03:
					flow_text="течение почти отсутствует"
				status="%s · %s · %s" % ["Метка" if marker!=null else "Курсор",sound_text,flow_text]
	draw_string(font,Vector2(350.,size.y-21.),status,HORIZONTAL_ALIGNMENT_LEFT,-1,14,ink)

func _draw_current() -> void:
	var field: Dictionary=region.current_patch
	var c:=Vector2(field.center[0],field.center[1])
	var extent:=Vector2(field.reach[0],field.reach[1])
	if zoom<0.16 or not Rect2(project(c-extent),extent*2.0*zoom).intersects(Rect2(Vector2.ZERO,size)):
		return
	var tint:=Color("#80d0b6")
	for ny: float in [-0.62,0.0,0.62]:
		for nx: float in [-0.78,-0.52,-0.26,0.0,0.26,0.52,0.78]:
			var p:=c+Vector2(nx,ny)*extent
			var flow: Vector2=current_ship.water_current_at(p.x,p.y)
			var speed:=flow.length()
			if speed<0.075:
				continue
			var pos:=project(p)
			var way:=flow/speed
			var tip:=pos+way*(7.0+speed*14.0)
			var side:=way.orthogonal()
			draw_line(pos,tip,tint,1.35,true)
			draw_colored_polygon(PackedVector2Array([tip,tip-way*5.0+side*2.8,
				tip-way*5.0-side*2.8]),tint)


func _draw_depth(font: Font,d: Dictionary,marks: Array[Vector2]) -> void:
	var c:=Vector2(d.center[0],d.center[1])
	var half:=Vector2(d.half[0],d.half[1])
	var apron:=Vector2(d.apron[0],d.apron[1])
	var zone:=Rect2(project(c-half-apron),(half+apron)*2.0*zoom)
	if not zone.intersects(Rect2(Vector2.ZERO,size)):
		return
	draw_rect(zone,Color("#6c754d"),false,1.0)
	var zy: float=c.y+d.channel[0]
	var width: float=d.channel[1]
	var channel:=Rect2(project(Vector2(c.x-half.x-apron.x,zy-width)),
		Vector2((half.x+apron.x)*2.0,width*2.0)*zoom)
	draw_rect(Rect2(project(c-half),half*2.0*zoom),Color("#76673e"))
	draw_rect(channel,Color("#28788e"))
	draw_line(Vector2(channel.position.x,channel.get_center().y),
		Vector2(channel.end.x,channel.get_center().y),Color("#8fd1de"),1.0,true)
	for i in marks.size():
		var marker_pos:=project(marks[i])
		draw_circle(marker_pos,3.8,Color("#ed6659") if i%2==0 else Color("#5ce5a0"),true,-1.0,true)
	draw_string(font,project(c+Vector2(-56.,39.)),"Банка %.2f м" % d.depths[1],
		HORIZONTAL_ALIGNMENT_LEFT,-1,14,Color("#f7d893"))
	draw_string(font,project(Vector2(c.x-88.,zy))+Vector2(-1.,-9.),"Фарватер %.1f м" % d.depths[2],
		HORIZONTAL_ALIGNMENT_LEFT,-1,13,Color("#bdeef4"))


func _draw_strait(font: Font) -> void:
	for route in region.strait_lines:
		var pts: PackedVector2Array=route.points
		var tint: Color=route.color
		for i in range(1,pts.size()):
			draw_dashed_line(project(pts[i-1]),project(pts[i]),tint,1.8,11.)
		var mid:=project(pts[2].lerp(pts[3],0.5))+Vector2(-94.,-15.)
		if Rect2(Vector2(15.,87.),size-Vector2(30.,148.)).has_point(mid):
			var label: String="%s · %.1f миль"%[route.name,float(route.length)/1852.]
			var width:=font.get_string_size(label,HORIZONTAL_ALIGNMENT_LEFT,-1,15).x
			draw_rect(Rect2(mid+Vector2(-5.,-16.),Vector2(width+10.,21.)),Color("#14343e"))
			draw_string(font,mid,label,HORIZONTAL_ALIGNMENT_LEFT,-1,15,tint)


func _draw_shore(shape: PackedVector2Array,fill: Color) -> void:
	var pts := PackedVector2Array()
	for p in shape:
		pts.append(project(p))
	draw_colored_polygon(pts,fill)
	pts.append(pts[0])
	draw_polyline(pts,Color("#d6c798"),1.7,true)


func _draw_routes(font: Font) -> void:
	for route in atlas.routes:
		var color := Color("#88d6eb") if route.kind=="passenger" else Color("#f0be71")
		var pts: PackedVector2Array=route.points
		for i in range(1,pts.size()):
			draw_dashed_line(project(pts[i-1]),project(pts[i]),color,1.8,11.)
		var at := project(pts[1].lerp(pts[2],0.5))
		var line := "%s · %.0f км" % [route.name,route.length/1000.]
		var width := font.get_string_size(line,HORIZONTAL_ALIGNMENT_LEFT,-1,15).x+18.
		draw_rect(Rect2(at-Vector2(width*0.5,26),Vector2(width,21)),Color("#14343e"))
		draw_string(font,at-Vector2(width*0.5-9.,11.),line,HORIZONTAL_ALIGNMENT_LEFT,-1,15,color)
