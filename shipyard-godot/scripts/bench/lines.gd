extends Control
## Примерка продольной правки. Сцена получает временную геометрию от
## того же edit_blueprint, что и при окончательном применении.
const KEYS=["sheer","breadth","flare","bilge"]
const TITLES=["Седловатость палубы","Ширина корпуса","Развал бортов","Полнота скулы"]
const HINTS=[
	"Подъём кромки борта в метрах. Киль остаётся на месте.",
	"Оба борта смещаются от оси. Длина судна сохраняется.",
	"Меняется ширина сверху. Скула и днище сохраняются.",
	"Меняется нижняя часть борта. Ширина палубы сохраняется."]
const GOLD=Color("f1c781")
const MINT=Color("67dec9")
const PALE=Color("b3c9d6")
const NAMES=["Кормовой край","Ручка 1","Ручка 2","Носовой край"]
var yard
var saved: String
var original: Dictionary
var preview_data:Dictionary={}
var draft: String
var command: Dictionary
var mode: OptionButton
var handles: Array
var first:=0
var last:=0
var selected:=1
var dragging:=false
var limit:=1.
var timer:=Timer.new()
var pick: OptionButton
var height_field: SpinBox
var position_field: SpinBox
var hint: Label
var message: Label
var apply_button: Button
var compare: Button
var showing:=false
var home: Array
var original_status: String
var hydro:=Timer.new()

func setup(y):
	yard=y
	home=[y.stage.yaw,y.stage.pitch,y.stage.target,y.stage.extent]
	original_status=y.b.status.text
	original=y.e.hull
	saved=y.e.canonical
	last=original.frames.size()-1
	custom_minimum_size.x=360.
	custom_minimum_size.y=clampf(get_viewport_rect().size.y*0.28,172.,270.)
	mouse_default_cursor_shape=CURSOR_CROSS
	timer.one_shot=true
	timer.wait_time=0.075
	timer.timeout.connect(preview)
	add_child(timer)
	hydro.one_shot=true
	hydro.wait_time=0.25
	hydro.timeout.connect(_metrics)
	add_child(hydro)
	mode=y._menu(TITLES,_reset)
	hint=y._note("")
	y._field("from","От сечения",1,1,last-1,1.).value_changed.connect(_bounds)
	y._field("to","До сечения",last+1,3,last+1,1.).value_changed.connect(_bounds)
	pick=y._menu(NAMES,_select,selected)
	position_field=y._field("station","Положение X",0.)
	height_field=y._field("amount","Изменение",0.)
	position_field.value_changed.connect(_number)
	height_field.value_changed.connect(_number)
	var row=y._line()
	y._button(row,"Пример",_example).tooltip_text="Показать пример для выбранной кривой"
	y._button(row,"Сброс",_reset)
	compare=Button.new()
	compare.text="До · держать"
	row.add_child(compare)
	compare.button_down.connect(_compare.bind(true))
	compare.button_up.connect(_compare.bind(false))
	message=y._note("")
	apply_button=y._button(y.form,"Применить обводы",_apply,true)
	y._button(y.form,"Вернуться к корпусу",y._show_lines.bind(false))
	_reset()
	call_deferred("_frame_view")

func _frame_view():
	if not is_inside_tree(): return
	var stage=yard.stage
	var x0: float=original.frames[0].station
	var x1: float=original.frames[-1].station
	stage.pitch=[0.13,1.28,0.68,0.33][mode.selected]
	stage.yaw=-0.075 if mode.selected==0 else 0.
	stage.target=Vector3((x1+x0)*0.5,yard.e._depth()*1.08,0)
	stage.extent=maxf((x1-x0)*2.02*stage.size.y/maxf(stage.size.x,1.),yard.e._depth()*4.6)
	stage._camera()

func _reset(_kind: int=-1):
	dragging=false
	handles=[[0.,0.],[1./3.,0.],[2./3.,0.],[1.,0.]]
	hint.text=HINTS[mode.selected]
	limit=clampf(yard.e._depth()*0.32,0.3,40.) if mode.selected==0 else 40.
	_select(1)
	if _kind>=0: _frame_view()
	_changed()
	preview()

func _bounds(_n):
	first=int(yard._v("from"))-1
	last=int(yard._v("to"))-1
	yard.fields.from.max_value=last-1
	yard.fields.to.min_value=first+3
	if first>0: handles[0][1]=0.
	if last<original.frames.size()-1: handles[3][1]=0.
	_select(1)
	_changed()

func _example():
	var values: Array=[
		[0.4,-0.15,-0.23,0.62],[-0.2,0.45,0.3,-0.35],
		[0.08,0.05,0.45,0.85],[0.,0.5,0.5,0.]][mode.selected]
	for i in 4:
		if not _locked(i): handles[i][1]=snappedf(values[i]*limit,0.01)
	_select(1)
	_changed()

func _locked(i: int) -> bool:
	return (i==0 and first!=0) or (i==3 and last!=original.frames.size()-1)

func _x(i: int) -> float:
	return original.frames[i].station

func _select(i: int):
	selected=i
	pick.select(i)
	var inner:=i==1 or i==2
	var x0:=_x(first)
	var length:=_x(last)-x0
	position_field.editable=inner
	position_field.set_block_signals(true)
	position_field.step=0.001
	position_field.min_value=x0+length*(handles[i-1][0]+0.01) if inner else x0
	position_field.max_value=x0+length*(handles[i+1][0]-0.01) if inner else _x(last)
	position_field.value=x0+length*handles[i][0]
	position_field.set_block_signals(false)
	height_field.editable=not _locked(i)
	height_field.set_block_signals(true)
	height_field.step=0.01 if mode.selected==0 else 0.1
	height_field.suffix="м" if mode.selected==0 else "%"
	height_field.min_value=-limit
	height_field.max_value=limit
	height_field.value=handles[i][1]
	height_field.set_block_signals(false)
	queue_redraw()

func _number(_value: float):
	if selected in [1,2]:
		handles[selected][0]=clampf(inverse_lerp(_x(first),_x(last),position_field.value),handles[selected-1][0]+0.01,handles[selected+1][0]-0.01)
	if not _locked(selected): handles[selected][1]=height_field.value
	_changed()

func _changed():
	apply_button.disabled=true
	compare.disabled=true
	message.text="Обновление…"
	hydro.stop()
	if timer.is_stopped(): timer.start()
	queue_redraw()

func preview():
	timer.stop()
	if not is_inside_tree() or yard.e.canonical!=saved: return
	command={"kind":"lines","range":[first,last],"line":KEYS[mode.selected],"handles":handles.duplicate(true)}
	var clear:=handles.all(func(h):return h[1]==0.)
	draft=saved if clear else yard.e.ship.edit_blueprint(saved,JSON.stringify(command))
	var valid:=not draft.is_empty()
	var problem: String="" if valid else yard.e.ship.last_error()
	apply_button.disabled=not valid or draft==saved
	compare.disabled=apply_button.disabled
	if valid and draft!=saved:
		message.text="Примерка   ·   сечения %d–%d"%[first+1,last+1]
		message.add_theme_color_override("font_color",MINT)
		_show(draft)
	else:
		message.text="Потяните ручку или нажмите «Пример»." if valid else problem
		message.add_theme_color_override("font_color",PALE if valid else Color("ffac8b"))
		if showing: _show(saved)

func _show(json: String):
	var e=yard.e
	var shape: Dictionary=original if json==saved else JSON.parse_string(json)
	var stage=yard.stage
	stage.geometry(shape,e.ship.design_mesh(json),e.ship,json)
	stage.decks.rebuild(shape,json,e.ship)
	if not shape.get("bindings",[]).is_empty() and shape.has("workbench"):
		preview_data=yard.b._ints(shape.workbench) if json!=saved else {}
		stage.spans.rebuild(yard.b.data if preview_data.is_empty() else preview_data,e.ship,json)
		stage.spans.section(stage.cut,stage.xray)
	yard.layers()
	showing=json!=saved
	if showing:
		yard.b.status.text="Примерка    ·    геометрия изменена, проект пока прежний"
		stage.centers({})
		hydro.start()
	else:
		hydro.stop()
		yard.b.status.text=original_status
		stage.centers(e.design)

func _metrics():
	if not showing or saved!=yard.e.canonical or not original.get("lofted_shell",false): return
	var report: Dictionary=JSON.parse_string(yard.e.ship.design_hydro_report(draft))
	if report.is_empty():
		yard.b.status.text=yard.e.ship.last_error()
		return
	yard.stage.centers(report)
	yard.b.status.text="Примерка    ·    %.2f т    ·    Осадка %.3f м    ·    GM %.3f м"%[report.displacement_t,report.draft_m,report.gm_m]

func _compare(before: bool):
	if not compare.disabled and saved==yard.e.canonical:
		_show(saved if before else draft)

func _apply():
	if apply_button.disabled or saved!=yard.e.canonical or not timer.is_stopped(): return
	yard.curve_edit=false
	yard.e._edit_plan(command)

func close():
	timer.stop()
	if showing and yard.e.canonical==saved: _show(saved)
	if saved==yard.e.canonical or draft==yard.e.canonical:
		var stage=yard.stage
		stage.yaw=home[0]
		stage.pitch=home[1]
		stage.target=home[2]
		stage.extent=home[3]
		stage._camera.call_deferred()
	get_parent().remove_child(self)
	queue_free()

func _plot() -> Rect2:
	return Rect2(66,39,size.x-105,size.y-75)

func handle_at(i: int) -> Vector2:
	var box:=_plot()
	return box.position+box.size*Vector2(handles[i][0],0.5-0.5*handles[i][1]/limit)

func _text(at: Vector2, value: String, color:=PALE, align:=HORIZONTAL_ALIGNMENT_LEFT,w: float=-1.):
	draw_string(get_theme_default_font(),at,value,align,w,14,color)

func _draw():
	if handles.is_empty(): return
	var box:=_plot()
	draw_rect(Rect2(Vector2.ZERO,size),Color("0e1e2b"))
	_text(Vector2(15,22),"БЕЗЬЕ     /     "+TITLES[mode.selected],GOLD)
	var unit: String=" м" if mode.selected==0 else " %"
	_text(Vector2(0,22),"X   %.2f м      Δ   %+.2f%s"%[position_field.value,handles[selected][1],unit],MINT,HORIZONTAL_ALIGNMENT_RIGHT,size.x-18)
	for n in range(-1,2):
		var y:=box.get_center().y+n*box.size.y*0.5
		draw_line(Vector2(box.position.x,y),Vector2(box.end.x,y),Color("547183") if n==0 else Color("284155"))
		_text(Vector2(0,y+5),"0" if n==0 else "%.2f"%(-n*limit),PALE,HORIZONTAL_ALIGNMENT_RIGHT,box.position.x-12.)
	for i in range(first,last+1):
		var x:=lerpf(box.position.x,box.end.x,inverse_lerp(_x(first),_x(last),_x(i)))
		draw_line(Vector2(x,box.position.y),Vector2(x,box.end.y),Color("213a4b"))
	_text(Vector2(box.position.x-14,size.y-11),"№%d    %.2f м"%[first+1,_x(first)])
	_text(Vector2(0,size.y-11),"%.2f м    №%d"%[_x(last),last+1],PALE,HORIZONTAL_ALIGNMENT_RIGHT,box.end.x+14)
	var points:=PackedVector2Array()
	for i in 4: points.append(handle_at(i))
	draw_polyline(points,Color("537b8c"),1.5,true)
	var line:=PackedVector2Array()
	for i in 101:
		line.append(points[0].bezier_interpolate(points[1],points[2],points[3],i/100.))
	draw_polyline(line,GOLD,3.,true)
	for i in 4:
		if i==selected: draw_circle(points[i],11.,Color("3c676e"))
		draw_circle(points[i],6.5,PALE if _locked(i) else MINT)
		draw_circle(points[i],2.7,Color("122533"))

func _gui_input(event):
	if event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_LEFT:
		dragging=false
		if event.pressed:
			for i in 4:
				if event.position.distance_to(handle_at(i))<=16.:
					_select(i)
					dragging=not _locked(i)
					break
		elif not timer.is_stopped(): preview()
		accept_event()
	elif event is InputEventMouseMotion and dragging:
		if not event.button_mask&MOUSE_BUTTON_MASK_LEFT:
			dragging=false
			return
		var point: Vector2=(event.position-_plot().position)/_plot().size
		if selected in [1,2]:
			handles[selected][0]=clampf(point.x,handles[selected-1][0]+0.01,handles[selected+1][0]-0.01)
		handles[selected][1]=snappedf(clampf(1.-2.*point.y,-1.,1.)*limit,height_field.step)
		_select(selected)
		_changed()
		accept_event()
