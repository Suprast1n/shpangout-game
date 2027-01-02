extends Control
## План положения стоек вдоль листа. Все пролёты и давления даёт Rust.
const Parts := preload("res://scripts/bench/yard_parts.gd")
const GOLD := Color("f1c781")
const INK := Color("dbe6ed")
var yard
var part: Dictionary
var index: int
var along: int
var report: Dictionary
var weakest: Dictionary
var post: SpinBox
var threshold: Label
var apply: Button
var install: Button
var thickness: SpinBox
var position_hint: Label

func setup(y, i: int) -> void:
	yard = y
	index = i
	part = y.e.hull.parts[i]
	along = 1 if part.a[0]==part.b[0] else 0
	var text: String = y.e.ship.wall_support_report(y.e.canonical,i)
	if text.is_empty():
		y._note("Не удалось определить пролёты.")
		return
	report = JSON.parse_string(text)
	if report.bays.is_empty():
		return
	weakest = report.bays[0]
	for bay in report.bays:
		if bay.pitch_m>weakest.pitch_m or (bay.pitch_m==weakest.pitch_m and bay.end-bay.start>weakest.end-weakest.start):
			weakest = bay
	custom_minimum_size = Vector2(0,98)
	y._note("Стойки %d    ·    Рамы %d    ·    Балки %d"%[report.posts,report.ribs,report.beams])
	threshold = y._note("",GOLD)
	if report.assumed:
		y._note("У старого листа принят шаг до 60 см. После задания толщины или установки опоры учитываются фактические пролёты.")
	elif report.limited:
		y._note("Пределы расчётного пролёта 0,1–3 м. За ними оценка приближённая.")
	thickness = y._field("wall_mm","Лист",part.get("gauge_mm",4.),2.,40.,0.5)
	thickness.suffix = "мм"
	apply = y._button(y.form,"Применить толщину",func():
		y.e._edit_plan({"kind":"wall_gauge","index":index,"mm":thickness.value}),true)
	thickness.value_changed.connect(func(_value): _update(thickness.value))
	_update(thickness.value)
	y._note("НИЖНИЙ ШОВ",GOLD)
	y.fields.wall_seam=y._menu(["Сварной","Клёпка · 1 ряд","Клёпка · 2 ряда"],func(rows: int):
		y.e._edit_plan({"kind":"wall_seam","index":index,"rows":rows}),
		int(part.get("seam_rows",0)))
	y.fields.wall_seam.tooltip_text="Клёпка Ø12 мм с шагом до 200 мм. Второй ряд делит нагрузку с первым."
	if part.b[along]-part.a[along]<0.16 or part.b[2]-part.a[2]<0.2:
		return
	y._note("СТОЙКА НА ЛИСТЕ",GOLD)
	post = y._field("post","По оси "+"XY"[along],(weakest.start+weakest.end)*0.5,
		part.a[along]+0.08,part.b[along]-0.08,0.01)
	post.value_changed.connect(func(_v): _preview())
	position_hint = y._note("")
	install = y._button(y.form,"Установить стойку",_place)
	install.tooltip_text = "Указатель на схеме можно передвигать щелчком. Стойка появится в разделе «Набор»."
	y._button(y.form,"К переборке",_focus)
	_preview()

func _focus() -> void:
	var a := Vector3(part.a[0],part.a[1],part.a[2])
	var z := Vector3(part.b[0],part.b[1],part.b[2])
	yard.stage.yaw = 1.15 if along==1 else 0.4
	yard.stage.pitch = 0.24
	yard.stage.fit_blocks(AABB(100.*a,100.*(z-a)))

func _member(id: int) -> Dictionary:
	var pos := Vector2(part.a[0],part.a[1])
	pos[along] = post.value
	var m := Parts.item(id,"webframe",pos.x,pos.y,0.,[0.12,0.16,1.])
	var box := Vector4i(m.at[0],m.at[1],m.at[0]+m.size[0],m.at[1]+m.size[1])
	var seat: PackedInt32Array = yard.e.ship.wall_post_seat(yard.e.canonical,index,box)
	if seat.size()!=2 or seat[0]<0 or seat[1]-seat[0]<20:
		return {}
	m.at[2] = seat[0]
	m.size[2] = seat[1]-seat[0]
	return m

func _blocked(m: Dictionary) -> String:
	if m.is_empty():
		return "В этом месте стойка не помещается внутри корпуса."
	for p in yard.e.hull.parts:
		if p.kind not in ["door","window"] or p.a[1-along]!=part.a[1-along] or p.b[1-along]!=part.a[1-along]:
			continue
		if p.a[2]*100.>=m.at[2]+m.size[2] or p.b[2]*100.<=m.at[2]:
			continue
		if m.at[along]+m.size[along]>p.a[along]*100.+0.0001 and m.at[along]<p.b[along]*100.-0.0001:
			return "Стойка перекрывает проём. Сдвиньте её на схеме."
	for item in yard.b.data.blocks:
		if item.kind not in ["door","window","webframe","pillar"]:
			continue
		var crosses := true
		for k in 3:
			if item.at[k]+item.size[k]<=m.at[k] or item.at[k]>=m.at[k]+m.size[k]:
				crosses = false
		if crosses:
			return "Место занято деталью №%d."%item.id
	return ""

func _preview() -> void:
	queue_redraw()
	var m := _member(0)
	var warning := _blocked(m)
	install.disabled = not warning.is_empty()
	position_hint.text = warning
	if m.is_empty():
		yard.highlight.mesh = null
		return
	if warning.is_empty():
		position_hint.text = "Низ %.2f м    ·    Высота %.2f м"%[m.at[2]*0.01,m.size[2]*0.01]
	var pts := PackedVector3Array()
	var a := Vector3(m.at[0],m.at[1],m.at[2])
	var dims := Vector3(m.size[0],m.size[1],m.size[2])
	yard.stage._box(pts,AABB(a,dims))
	yard.stage._lines(yard.highlight,pts,Color("7ef4cc") if warning.is_empty() else Color("f58274"),true)

func _update(mm: float) -> void:
	apply.disabled = part.has("gauge_mm") and is_equal_approx(mm,float(part.gauge_mm))
	# Даже предпросмотр нового листа идёт через тот же расчёт, что и спуск.
	var limit: float = weakest.yield_pa
	if not apply.disabled:
		var candidate: String = yard.e.ship.edit_blueprint(yard.e.canonical,
			JSON.stringify({"kind":"wall_gauge","index":index,"mm":mm}))
		if candidate.is_empty():
			threshold.text = yard.e.ship.last_error()
			return
		var changed: Dictionary = JSON.parse_string(yard.e.ship.wall_support_report(candidate,index))
		limit = INF
		for bay in changed.bays:
			limit = minf(limit,bay.yield_pa)
	threshold.text = "Начало текучести   %.2f кПа"%(weakest.yield_pa/1000.)
	if not apply.disabled:
		threshold.text += "\nПосле правки   %.2f кПа"%(limit/1000.)
	threshold.tooltip_text = "Средний перепад давления, при котором в самом слабом пролёте начнёт накапливаться остаточный изгиб."

func _place() -> void:
	var model: Dictionary = yard.b.data.duplicate(true)
	var id := 1
	for item in model.blocks:
		id = maxi(id,int(item.id)+1)
	if not is_equal_approx(thickness.value,float(part.get("gauge_mm",4.))):
		yard.e._status.text = "Сначала примените новую толщину листа."
		return
	var member := _member(id)
	var warning := _blocked(member)
	if not warning.is_empty():
		yard.e._status.text = warning
		return
	model.blocks.append(member)
	yard.b._commit(model)

func _x(u: float) -> float:
	return 14.+(size.x-28.)*inverse_lerp(part.a[along],part.b[along],u)

func _gui_input(event: InputEvent) -> void:
	if post and event is InputEventMouseButton and event.pressed and event.button_index==MOUSE_BUTTON_LEFT:
		post.value = lerpf(part.a[along],part.b[along],clampf((event.position.x-14.)/(size.x-28.),0.,1.))
		accept_event()

func _draw() -> void:
	if weakest.is_empty():
		return
	var font := get_theme_default_font()
	draw_rect(Rect2(Vector2.ZERO,size),Color("0b1b25"))
	draw_string(font,Vector2(12,21),"Пролёт до %.2f м"%weakest.pitch_m,HORIZONTAL_ALIGNMENT_LEFT,-1,15,INK)
	for bay in report.bays:
		var a := _x(bay.start)
		var b := _x(bay.end)
		var ink := GOLD if bay.pitch_m==weakest.pitch_m else Color("69c5bc")
		draw_rect(Rect2(a,43,b-a,11),Color(ink,0.45))
		draw_line(Vector2(a,49),Vector2(b,49),ink,2.)
		draw_rect(Rect2(a-1.5,35,3,27),INK)
	draw_rect(Rect2(size.x-15.5,35,3,27),INK)
	if post:
		var x := _x(post.value)
		draw_colored_polygon(PackedVector2Array([Vector2(x-6,29),Vector2(x+6,29),Vector2(x,39)]),Color("7ef4cc"))
		draw_dashed_line(Vector2(x,40),Vector2(x,69),Color("7ef4cc"),1.5,4.)
	draw_string(font,Vector2(12,86),"%.2f"%part.a[along],HORIZONTAL_ALIGNMENT_LEFT,-1,13,INK)
	draw_string(font,Vector2(0,86),"XY"[along]+" · м",HORIZONTAL_ALIGNMENT_CENTER,size.x,13,INK)
	draw_string(font,Vector2(0,86),"%.2f"%part.b[along],HORIZONTAL_ALIGNMENT_RIGHT,size.x-12,13,INK)
