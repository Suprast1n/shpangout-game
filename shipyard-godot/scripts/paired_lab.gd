extends Control
## Два спуска и общий такт. По оси времени сохраняем каждое измерение,
## даже когда один кадр экрана охватывает несколько тактов модели.
const RATE := 120
var trial_script: GDScript
var camera_script: GDScript
var desk
var stop_ticks: int
var previous := "res://scenes/panel_lab.tscn"
var gate_titles: Array
const SIZE := Vector2(1200,720)
var speeds := [0.125,0.25,1.]
var rate_names := ["×0,125","×0,25","×1"]
var view_title := "В трюм"
var step_ticks := 3
var step_title := "Шаг 0,025 с"
var trials := []
var play := Button.new()
var gate := Button.new()
var rate := Button.new()
var step := Button.new()
var clock := Label.new()
var view := Button.new()
var yard := Button.new()
var hold
var close := false
var variant := true
var running := false
var speed := 0
var ticks := 0
var fraction := 0.
var error := ""

func _ready() -> void:
	var bg := ColorRect.new()
	bg.color = Color("091722")
	add_child(bg)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(desk)
	desk.size = SIZE
	desk.lab = self
	resized.connect(fit)
	fit()
	for i in 2:
		var ship = ClassDB.instantiate("ShipSim")
		ship.process_mode = Node.PROCESS_MODE_DISABLED
		add_child(ship)
		trials.append(trial_script.new(ship))
	desk.add_child(clock)
	clock.position = Vector2(849,31)
	clock.size.x = 163.
	clock.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	clock.add_theme_font_size_override("font_size",29)
	clock.add_theme_color_override("font_color",desk.TEXT)
	button(yard,"На верфь",544,32,139)
	yard.tooltip_text = "Открыть сухую баржу как новый проект. Верфь пересчитает массу при спуске."
	yard.pressed.connect(func():
		var result: int = TrialSession.enter_editor(trials[1].drawing(),"")
		if result!=OK:
			fail(error_string(result)))
	button(view,view_title,693,32,144)
	view.pressed.connect(toggle_view)
	var back := Button.new()
	button(back,"Назад",1036,32,134)
	back.pressed.connect(func():get_tree().change_scene_to_file(previous))
	button(play,"Пауза",30,642,128,true)
	play.pressed.connect(func():
		if ticks==stop_ticks:
			restart()
		else:
			running = not running
			refresh())
	button(rate,rate_names[speed],168,642,110)
	rate.pressed.connect(func():
		speed = (speed+1)%speeds.size()
		rate.text = rate_names[speed])
	button(step,step_title,288,642,154)
	step.pressed.connect(func():
		running = false
		advance(step_ticks)
		refresh())
	var reset := Button.new()
	button(reset,"Сначала",452,642,124)
	reset.pressed.connect(restart)
	button(gate,"",939,642,231)
	gate.pressed.connect(switch_variant)
	restart()

func switch_variant() -> void:
	variant = not variant
	restart()

func fit() -> void:
	var k := minf(size.x/SIZE.x,size.y/SIZE.y)
	desk.scale = Vector2(k,k)
	desk.position = 0.5*(size-SIZE*k)

func button(b: Button, title: String, x: int, y: int, w: int, primary:=false) -> void:
	desk.add_child(b)
	b.position = Vector2(x,y)
	b.size = Vector2(w,44)
	b.text = title
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size",17)
	for state in ["normal","hover","pressed"]:
		var style := StyleBoxFlat.new()
		style.bg_color = Color("97622c") if primary else Color("20394a")
		if state=="hover":
			style.bg_color = style.bg_color.lightened(.13)
		elif state=="pressed":
			style.bg_color = style.bg_color.darkened(.15)
		style.set_corner_radius_all(6)
		b.add_theme_stylebox_override(state,style)

func toggle_view() -> void:
	if hold:
		hold.hide()
		hold.queue_free()
		hold = null
		view.text = view_title
	else:
		hold = camera_script.new()
		desk.add_child(hold)
		hold.position = Vector2(30,126)
		hold.size = Vector2(770,492)
		hold.build(trials[1],variant)
		hold.change_angle.connect(func():
			close = not close
			hold.angle(close))
		hold.angle(close)
		view.text = "Графики"
	refresh()

func restart() -> void:
	ticks = 0
	fraction = 0.
	error = ""
	desk.reset()
	gate.text = gate_titles[int(variant)]
	for i in 2:
		if not trials[i].start(i==1,variant):
			fail("Опыт не запущен. "+str(trials[i].ship.last_error()))
			return
	running = true
	advance(1)
	if hold:
		toggle_view()
		toggle_view()
	else:
		refresh()

func fail(reason: String) -> void:
	running = false
	error = reason
	push_error(reason)
	refresh()

func advance(count: int) -> void:
	if not error.is_empty():
		return
	for _i in mini(count,stop_ticks-ticks):
		for t in trials:
			if not t.step():
				fail("Нет данных от расчёта трюма. "+str(t.ship.last_error()))
				return
		ticks += 1
		desk.measure(trials[0],trials[1])
	if ticks>=stop_ticks:
		running = false

func refresh() -> void:
	clock.text = ("%.3f с"%(float(ticks)/RATE)).replace(".",",")
	play.text = "Повторить" if ticks==stop_ticks else ("Пауза" if running else "Пуск")
	play.disabled = not error.is_empty()
	step.disabled = play.disabled or ticks>=stop_ticks
	view.disabled = not error.is_empty()
	if hold and error.is_empty():
		hold.refresh()
	desk.queue_redraw()

func _process(dt: float) -> void:
	if not running:
		return
	fraction += minf(dt,.2)*speeds[speed]*RATE
	var count := int(fraction)
	if count>0:
		fraction -= count
		advance(count)
		refresh()

func _unhandled_key_input(event: InputEvent) -> void:
	if event.is_pressed() and not event.is_echo():
		if event.keycode==KEY_SPACE and not play.disabled:
			play.pressed.emit()
		elif event.keycode==KEY_ESCAPE:
			get_tree().change_scene_to_file(previous)
