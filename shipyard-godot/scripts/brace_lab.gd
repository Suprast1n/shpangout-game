extends Control
## Сравнение двух вариантов одной переборки с парными измерениями.
const Trial = preload("res://scripts/brace_trial.gd")
const Diagram = preload("res://scripts/brace_diagram.gd")
const Hold = preload("res://scripts/brace_hold.gd")
const PAGE := Vector2(1200,720)
const SPEED := [1.,2.,0.25]
var desk := Control.new()
var trials := []
var plots := [Diagram.new(),Diagram.new()]
var yard := Button.new()
var view := Button.new()
var hint := Label.new()
var legend := [Label.new(),Label.new(),Label.new()]
var angle := Label.new()
var holds := []
var low := false
var play := Button.new()
var rate := Button.new()
var gauge := OptionButton.new()
var time := Label.new()
var note := Label.new()
var running := false
var speed := 0
var ticks := 0
var fraction := 0.

func _ready() -> void:
	var bg := ColorRect.new()
	add_child(bg)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.color = Color("091722")
	add_child(desk)
	desk.size = PAGE
	resized.connect(fit)
	fit()
	for i in 2:
		var ship = ClassDB.instantiate("ShipSim")
		ship.process_mode = Node.PROCESS_MODE_DISABLED
		add_child(ship)
		trials.append(Trial.new(ship))
		desk.add_child(plots[i])
		plots[i].position = Vector2(30+580*i,117)
		plots[i].size = Vector2(560,460)
		plots[i].picked.connect(select_post)
	_label(Label.new(),"Ш П А Н Г О У Т      /      Ж И В У Ч Е С Т Ь",32,14,500,15,Diagram.LIMIT)
	_label(Label.new(),"Как стойки держат переборку",30,34,720,30,Diagram.TEXT)
	_label(Label.new(),"Две баржи по 283 т    /    Лист 8 мм    /    Шаг 60 см",32,81,510,16,Diagram.MUTED)
	_label(legend[0],"▮  Нагрузка",647,81,130,16,Diagram.LIVE)
	_label(legend[1],"━  Предел",799,81,140,16,Diagram.LIMIT)
	_label(legend[2],"×  Отказ стойки",951,81,200,16,Diagram.LOSS)
	_label(angle,"",647,81,510,16,Diagram.LIMIT)
	angle.hide()
	_button(view,"В 3D",494,28,86)
	view.tooltip_text = "Переключить вид из трюма и график в тот же момент опыта."
	view.pressed.connect(toggle_view)
	_label(time,"",815,29,174,28,Diagram.TEXT)
	time.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_button(yard,"Правую баржу на верфь",594,28,234)
	yard.tooltip_text = "Открыть правую баржу без повреждений как новый чертёж. При спуске верфь рассчитает массу по проекту."
	yard.pressed.connect(func():
		var result := TrialSession.enter_editor(Trial.blueprint(gauge.selected+2),"")
		if result!=OK:
			_fail(error_string(result)))
	var back := Button.new()
	_button(back,"Назад",1036,28,134)
	back.pressed.connect(func():get_tree().change_scene_to_file("res://scenes/panel_lab.tscn"))
	_button(play,"Пауза",30,600,128,true)
	_button(rate,"×1",168,600,88)
	var reset := Button.new()
	_button(reset,"Сначала",266,600,142)
	_button(gauge,"",427,600,320)
	for mm in [2,3,4]:
		gauge.add_item("Справа    /    Стойка №5    %d мм"%mm)
	gauge.tooltip_text = "Толщина полок и стенки двутавра. После смены толщины обе баржи начинают опыт заново."
	var step := Button.new()
	_button(step,"Шаг 0,1 с",761,600,151)
	step.pressed.connect(func():
		running = false
		advance(12)
		refresh())
	_label(hint,"Щёлкните по стойке на схеме",926,611,263,15,Diagram.MUTED)
	_label(note,"",32,668,1130,17,Diagram.MUTED)
	play.pressed.connect(func():running = not running;refresh())
	reset.pressed.connect(restart)
	gauge.item_selected.connect(func(_i):restart())
	rate.pressed.connect(func():
		speed = (speed+1)%SPEED.size()
		rate.text = ["×1","×2","×0,25"][speed])
	restart()

func fit() -> void:
	var factor := minf(size.x/PAGE.x,size.y/PAGE.y)
	desk.scale = Vector2.ONE*factor
	desk.position = 0.5*(size-PAGE*factor)

func _label(l: Label, title: String, x: int, y: int, w: int, px: int, ink: Color) -> void:
	desk.add_child(l)
	l.text = title
	l.position = Vector2(x,y)
	l.size.x = w
	l.add_theme_font_size_override("font_size",px)
	l.add_theme_color_override("font_color",ink)

func _button(b: Button, title: String, x: int, y: int, w: int, primary := false) -> void:
	desk.add_child(b)
	b.text = title
	b.focus_mode = Control.FOCUS_NONE
	b.position = Vector2(x,y)
	b.size = Vector2(w,42)
	b.add_theme_font_size_override("font_size",17)
	for state in ["normal","hover","pressed"]:
		var style := StyleBoxFlat.new()
		style.bg_color = Color("97622c") if primary else Color("20394a")
		if state=="hover":
			style.bg_color = style.bg_color.lightened(0.13)
		elif state=="pressed":
			style.bg_color = style.bg_color.darkened(0.15)
		style.set_corner_radius_all(5)
		style.set_content_margin_all(7)
		b.add_theme_stylebox_override(state,style)

func select_post(i: int) -> void:
	for plot in plots:
		plot.selected = i
		plot.queue_redraw()

func toggle_view() -> void:
	if holds.is_empty():
		for i in 2:
			var hold := Hold.new()
			desk.add_child(hold)
			hold.position = plots[i].position+Vector2(0,55)
			hold.size = Vector2(560,321)
			hold.setup(trials[i],plots[i].mm)
			hold.change_angle.connect(change_angle)
			holds.append(hold)
		set_angle()
	else:
		clear_holds()
	var chart := holds.is_empty()
	view.text = "В 3D" if chart else "График"
	for label in legend:
		label.visible = chart
	angle.visible = not chart
	hint.text = "Щёлкните по стойке на схеме" if chart else "Щелчок по трюму меняет вид"
	refresh()

func change_angle() -> void:
	low = not low
	set_angle()

func set_angle() -> void:
	angle.text = "Из трюма    /    "+("Порог двери и нижний шов" if low else "Стойки и дверная рама")
	for hold in holds:
		hold.angle(low)

func clear_holds() -> void:
	for hold in holds:
		hold.hide()
		hold.queue_free()
	holds.clear()

func restart() -> void:
	ticks = 0
	fraction = 0.
	for i in 2:
		var mm := 4 if i==0 else gauge.selected+2
		plots[i].mm = mm
		if not trials[i].start(mm):
			_fail(trials[i].ship.last_error())
			return
	running = true
	advance(1)
	if holds.is_empty():
		refresh()
	else:
		clear_holds()
		toggle_view()

func _fail(reason: String) -> void:
	running = false
	note.text = "Опыт остановлен. "+reason
	push_error(note.text)

func advance(count: int) -> void:
	for trial in trials:
		if trial.ship.advance_ticks(count)!=count:
			_fail(trial.ship.last_error())
			return
	ticks += count

func refresh() -> void:
	time.text = ("%.2f с"%(ticks/120.)).replace(".",",")
	play.text = "Пауза" if running else "Пуск"
	for i in 2:
		var trial = trials[i]
		var plot = plots[i]
		plot.members = JSON.parse_string(trial.ship.brace_report())
		plot.panel = trial.ship.panel_sample(trial.door_panel)
		plot.litres = trial.behind_m3()*1000.
		plot.capacity_delta = 0.
		var changes: PackedFloat64Array = trial.ship.wall_volume_shifts()
		for room in trial.receivers:
			plot.capacity_delta += changes[room]*1000.
		if plot.members.size()!=9 or plot.panel.size()!=14:
			_fail("Нет данных об опорах или дверной раме.")
			return
		plot.queue_redraw()
		plot.inside = not holds.is_empty()
		if plot.inside:
			holds[i].refresh()
			var field: Image = holds[i].skin.sheets[0].image
			plot.displacement = field.get_pixel(field.get_width()>>1,field.get_height()>>1).r*1000.
	var right: Array = plots[1].members
	note.text = "Обе пробоины открыты. Сравните нагрузку на среднюю стойку и её соседей."
	if right[4].failed_at!=null:
		note.text = "Стойка №5 выбыла. Часть нагрузки перешла на №4 и №6, пролёт у двери увеличился."
	if right[3].failed_at!=null and right[5].failed_at!=null:
		note.text = "Соседние стойки тоже отказали. Теперь нагрузку принимают №3 и №7. Следите за дверью и швом."
	if not holds.is_empty():
		note.text = "Прогиб измерен у стойки №5. Знак минус у вместимости показывает, сколько места в отсеке занял металл."
		if plots[1].litres>0.:
			note.text = "Лист выгнулся в трюм. За дверью растёт уровень воды, а вместимость отсека уменьшается."

func _process(delta: float) -> void:
	if not running:
		return
	fraction += minf(delta,0.2)*Trial.RATE*SPEED[speed]
	var count := floori(fraction)
	if count>0:
		fraction -= count
		advance(count)
		refresh()
