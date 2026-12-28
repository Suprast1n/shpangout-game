extends Window
## Сравнение наблюдений двух запусков. Физика и журнал остаются в ShipSim.
const DURATION := 180
const TICKS := DURATION * 120
const PROTOCOL := "storm613-following-180-v1"
const Plot := preload("res://scripts/plot.gd")
const FIELDS := [
	["heel","Крен (пик)","°",0.5],
	["trim","Дифферент (пик)","°",0.5],
	["hits","Удары днищем","",1.0],
	["head","Сильнейший удар: скоростной напор"," кПа",2.0],
	["breaches","Пробоины от ударов","",1.0],
	["water_peak","Вода на судне (пик)"," м³",0.05],
	["water","Вода на судне (к концу)"," м³",0.05],
]
const END_FIELDS := [
	["bow_force","Удар в носу (пик)"," кН",0.5],
	["stern_force","Удар в корме (пик)"," кН",0.5],
	["bow_over","Гребень над бортом в носу"," м",0.05],
	["stern_over","Гребень над бортом в корме"," м",0.05],
	["bow_wet","Накрытие носа"," с",0.5],
	["stern_wet","Накрытие кормы"," с",0.5],
]
signal reference_changed(data: Dictionary)
var baseline := {}
var result := {}
var ship: Node
var source := ""
var ticks := 0
var active := false
var progress := ProgressBar.new()
var readout := Label.new()
var table := GridContainer.new()
var run := Button.new()
var pin := Button.new()
var review_a := Button.new()
var review_b := Button.new()
var note := Label.new()
var review: Window

static func valid_reference(data: Variant) -> bool:
	if not data is Dictionary or data.get("protocol")!=PROTOCOL:
		return false
	for k in ["name","stop","design_id","hash"]:
		if not data.get(k) is String:
			return false
	for k in ["length","breadth","draft","mass","seconds"]:
		if typeof(data.get(k)) not in [TYPE_FLOAT,TYPE_INT] or not is_finite(float(data[k])):
			return false
	var fields := FIELDS + END_FIELDS if data.has("bow_force") else FIELDS
	for row in fields:
		var v: Variant=data.get(row[0])
		if typeof(v) not in [TYPE_FLOAT,TYPE_INT] or not is_finite(float(v)) or v<0:
			return false
	return data.get("review") is Dictionary and data.seconds>0.0 and data.seconds<=DURATION

func _ready() -> void:
	title="Два корпуса, один шторм"
	initial_position=Window.WINDOW_INITIAL_POSITION_CENTER_MAIN_WINDOW_SCREEN
	size=Vector2i(890,620)
	min_size=Vector2i(690,485)
	transient=true
	exclusive=true
	wrap_controls=false
	close_requested.connect(_dismiss)
	ship=ClassDB.instantiate("ShipSim")
	var outer := MarginContainer.new()
	outer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for edge in ["left","right","top","bottom"]:
		outer.add_theme_constant_override("margin_"+edge,16)
	add_child(outer)
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation",10)
	outer.add_child(column)
	var heading := _label("Два корпуса, один шторм",Color("#a3e6dc"))
	heading.add_theme_font_size_override("font_size",24)
	column.add_child(heading)
	column.add_child(_label("180 с · JONSWAP · seed 613 · ветер 24 м/с · разгон 125 км\nПопутная волна · курс на старте +X · начало чертежа X=0, Y=0 · без тяги",
		Color("#acbdce")))
	progress.max_value=TICKS
	column.add_child(progress)
	column.add_child(readout)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical=Control.SIZE_EXPAND_FILL
	column.add_child(scroll)
	scroll.add_child(table)
	table.columns=4
	table.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	table.add_theme_constant_override("h_separation",15)
	table.add_theme_constant_override("v_separation",6)
	note.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	column.add_child(note)
	var buttons := HFlowContainer.new()
	column.add_child(buttons)
	for b in [run,pin,review_a,review_b]:
		buttons.add_child(b)
	run.text="Прогнать текущий корпус"
	pin.text="Сделать результат эталоном"
	review_a.text="Разбор эталона (F8)"
	review_b.text="Разбор текущего (F8)"
	run.pressed.connect(start)
	pin.pressed.connect(_confirm_pin)
	review_a.pressed.connect(func(): open_review(baseline))
	review_b.pressed.connect(func(): open_review(result))
	var back := Button.new()
	back.text="В редактор"
	back.pressed.connect(_dismiss)
	buttons.add_child(back)
	hide()
	set_process(false)

func _exit_tree() -> void:
	if is_instance_valid(ship):
		ship.free()

func show_for(json: String, reference: Dictionary) -> void:
	if source!=json:
		result={}
		progress.value=0.0
	source=json
	baseline=reference.duplicate(true) if valid_reference(reference) else {}
	_refresh()
	if DisplayServer.get_name()!="headless":
		popup_centered(Vector2i(890,620))

func _dismiss() -> void:
	active=false
	set_process(false)
	hide()

func start() -> bool:
	if active or not is_instance_valid(ship):
		return false
	result={}
	if not ship.begin_storm_comparison(source):
		_refresh()
		readout.text="Не удалось начать: "+ship.last_error()
		return false
	ticks=0
	progress.value=0.0
	var initial: PackedFloat64Array=ship.storm_comparison_initial()
	var parsed: Dictionary=JSON.parse_string(source)
	result={"protocol":PROTOCOL,"name":str(parsed.get("name","Корпус")),
		"length":initial[0],"breadth":initial[1],"draft":initial[2],
		"mass":initial[3],"design_id":source.sha256_text()}
	active=true
	set_process(true)
	_refresh()
	return true

func _process(_delta: float) -> void:
	pump(240,6500)

## Отсечка по времени кадра влияет только на размер порции, не на физический шаг.
func pump(chunk: int, budget_us: int) -> void:
	if not active:
		return
	ticks+=ship.advance_storm_comparison(mini(chunk,TICKS-ticks),budget_us)
	progress.value=ticks
	readout.text="Модельное время: %.1f / %d с"%[ticks/120.0,DURATION]
	if ticks>=TICKS or ship.storm_comparison_stopped():
		_finish()

func _finish() -> void:
	active=false
	set_process(false)
	var measured: Variant=JSON.parse_string(ship.storm_comparison_metrics())
	if not measured is Dictionary or measured.get("stop")=="invalid":
		result={}
		_refresh()
		readout.text="Прогон остановлен: модель вернула некорректное состояние."
		return
	result.merge(measured,true)
	var report: Variant=JSON.parse_string(ship.blackbox_report())
	result.review=report if report is Dictionary else {}
	var structure: Variant=JSON.parse_string(ship.structural_report())
	var gz: Variant=JSON.parse_string(ship.gz_curve_report(90.0,5.0))
	if structure is Dictionary:
		result.review.structure={"x":structure.get("x_m",[]),"m":structure.get("moment_knm",[])}
	if gz is Dictionary:
		result.review.gz={"x":gz.get("heel_deg",[]),"y":gz.get("gz_m",[])}
	_refresh()

func _confirm_pin() -> void:
	if not valid_reference(result):
		return
	if baseline.is_empty():
		pin_result()
		return
	var ask := ConfirmationDialog.new()
	ask.title="Заменить эталон?"
	ask.dialog_text="Старый эталон будет заменён текущим результатом. Исходный чертёж не изменится."
	add_child(ask)
	ask.confirmed.connect(func(): pin_result(); ask.queue_free())
	ask.canceled.connect(ask.queue_free)
	ask.popup_centered()

func pin_result() -> void:
	if active or not valid_reference(result):
		return
	baseline=result.duplicate(true)
	reference_changed.emit(baseline.duplicate(true))
	_refresh()

func _label(s: String, tint := Color("#e8f0f3")) -> Label:
	var l := Label.new()
	l.text=s
	l.add_theme_color_override("font_color",tint)
	return l

func _cell(s: String, tint := Color("#e8f0f3")) -> void:
	var l:=_label(s,tint)
	l.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	table.add_child(l)

static func conclusion(a: Dictionary,b: Dictionary) -> String:
	if a.is_empty() or b.is_empty():
		return ""
	if a.has("bow_force")!=b.has("bow_force"):
		return "Эталон записан в другой версии физики. Повтори исходный прогон для сравнения."
	if a.seconds!=b.seconds or a.stop!=b.stop:
		return "Прогоны закончились по-разному. Пики и объёмы измерены за разное время или при разных исходах."
	var statements: PackedStringArray=[]
	var heel:=float(b.heel)-float(a.heel)
	var hits:=int(b.hits)-int(a.hits)
	var water:=float(b.water_peak)-float(a.water_peak)
	var trim:=float(b.trim)-float(a.trim)
	var head:=float(b.head)-float(a.head)
	var breaches:=int(b.breaches)-int(a.breaches)
	if absf(heel)>=float(FIELDS[0][3]):
		statements.append("меньше кренился" if heel<0 else "сильнее кренился")
	if absi(hits)>=int(FIELDS[2][3]):
		statements.append("реже бился днищем" if hits<0 else "чаще бился днищем")
	if absf(water)>=maxf(float(FIELDS[5][3]),0.05*maxf(a.water_peak,b.water_peak)):
		statements.append("набрал меньше воды в пике" if water<0 else "набрал больше воды в пике")
	if statements.size()<3 and absf(trim)>=float(FIELDS[1][3]):
		statements.append("меньше раскачивался в продольном направлении" if trim<0 else "сильнее раскачивался в продольном направлении")
	if statements.size()<3 and absf(head)>=float(FIELDS[3][3]):
		statements.append("сильнейший удар был слабее по скоростному напору" if head<0 else "сильнейший удар был выше по скоростному напору")
	if statements.size()<3 and absi(breaches)>=int(FIELDS[4][3]):
		statements.append("получил меньше пробоин от ударов" if breaches<0 else "получил больше пробоин от ударов")
	if statements.size()<3 and statements.is_empty() and absf(float(b.water)-float(a.water))>=maxf(
			float(FIELDS[6][3]),0.05*maxf(a.water,b.water)):
		statements.append("в конце прогона удерживал меньше воды" if b.water<a.water else "в конце прогона удерживал больше воды")
	if a.has("bow_force"):
		for row in END_FIELDS:
			var change := float(b[row[0]]) - float(a[row[0]])
			if statements.size()<3 and absf(change)>=float(row[3]):
				statements.append("%s %+.2f%s" % [row[1],change,row[2]])
	return "Без заметной разницы по выбранным порогам." if statements.is_empty() else "Текущий корпус: "+", ".join(statements)+"."

func _caption(r: Dictionary) -> String:
	if r.is_empty():
		return "—"
	var status: String={"broken":"разлом","submerged":"под водой ≥5 с","":"завершён"}.get(r.stop,"остановлен")
	return "%s\n%.1f × %.1f м · %.1f т\nОсадка %.2f м · %s (%.1f с)"%[
		str(r.name).left(28),r.length,r.breadth,r.mass,r.draft,status,r.seconds]

func _refresh() -> void:
	for child in table.get_children():
		table.remove_child(child)
		child.queue_free()
	var a:=baseline if valid_reference(baseline) else {}
	var b:=result if valid_reference(result) else {}
	_cell("Показатель",Color("#a3e6dc"))
	_cell("Эталон\n"+_caption(a))
	_cell("Текущий чертёж\n"+_caption(b))
	_cell("Разница\nтекущий − эталон")
	var comparable := a.has("bow_force")==b.has("bow_force")
	for entry in FIELDS + END_FIELDS:
		var key: String=entry[0]
		var unit: String=entry[2]
		var integral: bool=unit.is_empty()
		var value := "%d" if integral else "%.2f"
		var delta := "%+d" if integral else "%+.2f"
		_cell(entry[1])
		_cell("—" if not a.has(key) else (value%a[key])+unit)
		_cell("—" if not b.has(key) else (value%b[key])+unit)
		_cell("—" if not comparable or not a.has(key) or not b.has(key) else (delta%(float(b[key])-float(a[key])))+unit)
	run.disabled=active
	pin.disabled=active or b.is_empty()
	review_a.disabled=a.is_empty()
	review_b.disabled=active or b.is_empty()
	readout.text="Готов к прогону." if b.is_empty() else "Прогон рассчитан."
	if not a.is_empty() and a.design_id!=source.sha256_text():
		readout.text+=" Эталон от предыдущей версии чертежа."
	note.text="Первый прогон можно закрепить как эталон. Сохрани проект, чтобы вернуться к нему позже." if a.is_empty() else (
		"Эталон запишется в файл при сохранении проекта." if b.is_empty() else conclusion(a,b))
	note.text+="\nНакрытие показывает время с гребнем выше кромки борта. Объём внутри учитывается отдельно."

func _unhandled_key_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode==KEY_F8:
		if not review_b.disabled:
			open_review(result)
		elif not review_a.disabled:
			open_review(baseline)
		set_input_as_handled()

func open_review(r: Dictionary) -> void:
	if not valid_reference(r):
		return
	if is_instance_valid(review):
		review.hide()
		remove_child(review)
		review.queue_free()
	review=Window.new()
	review.hide()
	review.name="StormComparisonReview"
	review.title="Почему это произошло? · "+str(r.name)
	review.size=Vector2i(760,590)
	review.transient=true
	review.exclusive=true
	add_child(review)
	review.close_requested.connect(review.queue_free)
	var scroll := ScrollContainer.new()
	scroll.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	review.add_child(scroll)
	var content := VBoxContainer.new()
	content.custom_minimum_size.x=700
	scroll.add_child(content)
	var bb: Dictionary=r.review
	var summary:=_label(str(bb.get("causal_chain","Нет записи")))
	summary.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	content.add_child(summary)
	var frames: Array=bb.get("frames",[])
	var time:=PackedFloat64Array()
	for f in frames:
		time.append(float(f.get("time_s",0.0)))
	for item in [["draft_m","Осадка","м"],["gm_fluid_m","GM с учётом воды","м"],
			["total_water_m3","Вода","м³"],["max_utilization","Использование прочности","доля"]]:
		var data:=PackedFloat64Array()
		for f in frames:
			data.append(float(f.get(item[0],0.0)))
		var plot:=Plot.new()
		plot.custom_minimum_size=Vector2(700,155)
		plot.set_data(time,data,item[1],item[2],Color("#1565C0"))
		content.add_child(plot)
	var structure: Dictionary=bb.get("structure",{})
	var gz: Dictionary=bb.get("gz",{})
	for chart in [[structure.get("x",[]),structure.get("m",[]),"Изгибающий момент в конце прогона","кН·м"],
			[gz.get("x",[]),gz.get("y",[]),"Кривая GZ в конце прогона","м"]]:
		if not chart[0].is_empty() and chart[0].size()==chart[1].size():
			var plot:=Plot.new()
			plot.custom_minimum_size=Vector2(700,155)
			plot.set_data(PackedFloat64Array(chart[0]),PackedFloat64Array(chart[1]),chart[2],chart[3],Color("#2E7D32"))
			content.add_child(plot)
	if DisplayServer.get_name()!="headless":
		review.popup_centered()
