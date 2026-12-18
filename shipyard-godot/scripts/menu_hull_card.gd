extends Control
## Живая схема из шпангоутов, не картинка с нарисованными кнопками.
const RECENT := "user://menu_hull_preview.json"
const SAMPLE := "res://blueprints/liner_lesson.json"
const CHALK := Color("#d3e2e1")
const DIM := Color("#8aa7b5")
const COPPER := Color("#d5976a")
var lines: Array[PackedVector2Array] = []
var status_caption := ""
var is_recent := false
var plated := false
var bounds := Rect2()
var _length := 0.0


static func remember(hull: Dictionary) -> void:
	var frames: Array=hull.get("frames",[])
	var brief: Array=[]
	if frames.size()>1:
		var count := mini(frames.size(),42)
		for i in count:
			var frame: Dictionary=frames[roundi(float(i)*(frames.size()-1)/float(count-1))]
			var section: Array=frame.get("section",[])
			if section.size()<2:
				continue
			var compact: Array=[]
			var knots := mini(section.size(),22)
			for k in knots:
				var p: Dictionary=section[roundi(float(k)*(section.size()-1)/float(knots-1))]
				compact.append({"x":float(p.x),"y":float(p.y)})
			brief.append({"station":float(frame.station),"section":compact})
	if brief.size()<2:
		return
	var f := FileAccess.open(RECENT,FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify({"name":str(hull.get("name","Корпус")).left(64),"frames":brief,
			"lofted_shell":bool(hull.get("lofted_shell",false))}))
		f.close()


func _ready() -> void:
	resized.connect(queue_redraw)
	load_card()


func load_card() -> void:
	var recent: Variant
	if FileAccess.file_exists(RECENT):
		var f := FileAccess.open(RECENT,FileAccess.READ)
		if f and f.get_length()<160000:
			recent=JSON.parse_string(f.get_as_text())
	is_recent=recent is Dictionary and _geometry(recent)
	if not is_recent:
		_geometry(JSON.parse_string(FileAccess.get_file_as_string(SAMPLE)))
		status_caption="Учебный корпус"
	queue_redraw()


func _geometry(model: Variant) -> bool:
	lines.clear()
	if not model is Dictionary or not model.get("frames") is Array:
		return false
	var all: Array=model.frames
	if all.size()<2 or all.size()>120:
		return false
	if not all[0] is Dictionary or not all[-1] is Dictionary:
		return false
	var first := float(all[0].get("station",0))
	_length=float(all[-1].get("station",0))-first
	if not is_finite(_length) or _length<=0.01:
		return false
	var count := mini(all.size(),42)
	for i in count:
		var station: Variant=all[roundi(float(i)*(all.size()-1)/float(count-1))]
		if not station is Dictionary or not station.get("section") is Array:
			return false
		var right := PackedVector2Array()
		var left := PackedVector2Array()
		var x := float(station.get("station",0))-first
		var section: Array=station.section
		var knots := mini(section.size(),22)
		if knots<2 or not is_finite(x):
			return false
		for k in knots:
			var p: Variant=section[roundi(float(k)*(section.size()-1)/float(knots-1))]
			if not p is Dictionary:
				return false
			var beam := absf(float(p.get("x",0.0)))
			var height := float(p.get("y",0.0))
			if not is_finite(beam) or not is_finite(height):
				return false
			right.append(Vector2(x+beam*1.73,-x*0.145-height*2.85+beam*0.65))
			left.append(Vector2(x-beam*1.73,-x*0.145-height*2.85-beam*0.65))
		right.reverse()
		right.append_array(left)
		lines.append(right)
	bounds=Rect2(lines[0][0],Vector2.ZERO)
	for line in lines:
		for p in line:
			bounds=bounds.expand(p)
	status_caption=str(model.get("name","Корпус")).left(64).replace("\n"," ")
	plated=bool(model.get("lofted_shell",false))
	return bounds.size.x>0.0 and bounds.size.y>0.0


func _draw() -> void:
	if size.x<40.0 or size.y<120.0:
		return
	var canvas := Rect2(Vector2(1,1),size-Vector2(2,2))
	draw_rect(canvas,Color("#142938"))
	for x in range(0,int(size.x),23):
		draw_line(Vector2(x,0),Vector2(x,size.y),Color(0.39,0.59,0.69,0.13 if x%92==0 else 0.072))
	for y in range(0,int(size.y),23):
		draw_line(Vector2(0,y),Vector2(size.x,y),Color(0.39,0.59,0.69,0.13 if y%92==0 else 0.072))
	for corner: Vector2 in [Vector2.ZERO,Vector2(size.x,0),Vector2(0,size.y),size]:
		var p := corner.clamp(Vector2.ONE,size-Vector2.ONE)
		var d := Vector2(1 if p.x<2 else -1,1 if p.y<2 else -1)
		draw_line(p,p+Vector2(d.x*23,0),DIM,1.4,true)
		draw_line(p,p+Vector2(0,d.y*23),DIM,1.4,true)
	var font := get_theme_default_font()
	draw_string(font,Vector2(23,32),"ЛИСТ 01   /   ВЕРФЬ",HORIZONTAL_ALIGNMENT_LEFT,size.x-46,15,CHALK)
	draw_string(font,Vector2(23,54),"Последний проект: "+status_caption if is_recent else "Теоретический чертёж · учебный корпус",
		HORIZONTAL_ALIGNMENT_LEFT,size.x-46,13,DIM)
	draw_line(Vector2(22,size.y-40),Vector2(size.x-22,size.y-40),Color("#446273"))
	draw_string(font,Vector2(24,size.y-19),"ПРОЕКТНЫЙ СТАПЕЛЬ",HORIZONTAL_ALIGNMENT_LEFT,size.x-48,11,DIM)
	draw_string(font,Vector2(24,size.y-19),"СХЕМА БЕЗ МАСШТАБА",HORIZONTAL_ALIGNMENT_RIGHT,size.x-48,11,DIM)
	if lines.size()<2:
		return
	var space := Vector2(size.x-96,maxf(80,size.y-168))
	var ratio := minf(space.x/bounds.size.x,space.y/bounds.size.y)
	var origin := Vector2(size.x*0.50,size.y*0.51)-bounds.get_center()*ratio
	var previous := PackedVector2Array()
	var accent := mini(lines.size()-1,roundi(lines.size()*0.27))
	for i in lines.size():
		var visual := PackedVector2Array()
		for p in lines[i]:
			visual.append(p*ratio+origin)
		if not previous.is_empty():
			if plated and visual.size()>2 and previous.size()>2:
				draw_colored_polygon(PackedVector2Array([previous[0],visual[0],visual[visual.size()>>2],previous[previous.size()>>2]]),
					Color(0.33,0.50,0.58,0.17))
			for j in 5:
				var v := float(j)/4.0
				draw_line(previous[roundi(v*(previous.size()-1))],visual[roundi(v*(visual.size()-1))],
					Color(0.49,0.67,0.73,0.63 if j%2==0 else 0.31),1.2,true)
		draw_polyline(visual,COPPER if i==accent else Color(0.76,0.86,0.87,0.48),2.3 if i==accent else 1.0,true)
		if i==accent:
			var anchor := visual[visual.size()>>1]
			draw_circle(anchor,3.2,COPPER)
			var mark := anchor+Vector2(34,31)
			draw_polyline(PackedVector2Array([anchor,mark,mark+Vector2(18,0)]),COPPER,1,true)
			draw_string(font,mark+Vector2(22,4),"ШПАНГОУТ %02d" % (i+1),HORIZONTAL_ALIGNMENT_LEFT,136,11,COPPER)
		previous=visual
