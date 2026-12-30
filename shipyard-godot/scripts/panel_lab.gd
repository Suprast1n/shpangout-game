extends Control
## Синхронный опыт. Давление, изгиб и обе течи берутся из двух миров Rust.
const Trial := preload("res://scripts/panel_trial.gd")
const Diagram := preload("res://scripts/panel_diagram.gd")
const SHEET := Vector2(1200,680)
var desk := Control.new()
var ships := [ClassDB.instantiate("ShipSim"),ClassDB.instantiate("ShipSim")]
var plots := [Diagram.new(),Diagram.new()]
var pitch := OptionButton.new()
var play := Button.new()
var pump := Button.new()
var doors := Button.new()
var speed := Button.new()
var clock := Label.new()
var note := Label.new()
var running := false
var draining := false
var want_open := false
var factor := 1
var ticks := 0
var fraction := 0.

func _ready() -> void:
	var bg := ColorRect.new()
	add_child(bg)
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.color = Color("091722")
	add_child(desk)
	desk.size = SHEET
	resized.connect(fit)
	fit()
	for i in 2:
		var ship = ships[i]
		ship.process_mode = Node.PROCESS_MODE_DISABLED
		add_child(ship)
		desk.add_child(plots[i])
		plots[i].position = Vector2(32+i*578,121)
		plots[i].size = Vector2(558,435)
	_label(Label.new(),"Ш П А Н Г О У Т      /      Ж И В У Ч Е С Т Ь",34,14,450,15,Color("d9a964"))
	_label(Label.new(),"Переборка под напором",32,34,720,32,Color("f1eee5"))
	_label(Label.new(),"Две одинаковые баржи    /    Сталь 4 мм    /    В начале опыта по 19,2 м³ воды",34,80,900,17,Color("a9c1cf"))
	_label(clock,"",866,38,151,27,Color("f1eee5"))
	clock.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	var pulse := Button.new()
	_button(pulse,"Волна в трюме",457,36,154)
	pulse.pressed.connect(func():get_tree().change_scene_to_file("res://scenes/squeeze_lab.tscn"))
	var braces := Button.new()
	_button(braces,"Опоры под нагрузкой",620,36,232)
	braces.pressed.connect(func():get_tree().change_scene_to_file("res://scenes/brace_lab.tscn"))
	var back := Button.new()
	_button(back,"Назад",1045,36,123)
	back.pressed.connect(func():get_tree().change_scene_to_file("res://scenes/breach_lab.tscn"))
	_button(play,"Пауза",32,578,112,true)
	_button(speed,"×1",154,578,67)
	var reset := Button.new()
	_button(reset,"Сначала",231,578,120)
	_button(doors,"Открыть двери",371,578,190)
	_button(pump,"Включить откачку",571,578,241)
	_button(pitch,"",841,578,327)
	for step in Trial.RIGHT_PITCH:
		pitch.add_item("Справа    /    Шаг стоек  %d см"%roundi(step*100.))
	pitch.select(2)
	pitch.tooltip_text = "Изменение пролёта заново запускает оба расчёта."
	doors.tooltip_text = "Один приказ для двух барж. Заклинившее полотно остаётся на месте."
	pump.tooltip_text = "Откачка из исходного трюма за борт. Если уровень за дверью выше, течение меняет направление."
	_label(note,"",34,633,1130,16,Color("afc8d6"))
	pitch.item_selected.connect(func(_i):restart())
	play.pressed.connect(func():running = not running; refresh())
	reset.pressed.connect(restart)
	speed.pressed.connect(func():factor = 4 if factor==1 else 1; refresh())
	pump.pressed.connect(func():_order(true))
	doors.pressed.connect(func():_order(false))
	restart()

func fit() -> void:
	var s := minf(size.x/SHEET.x,size.y/SHEET.y)
	desk.scale = Vector2(s,s)
	desk.position = 0.5*(size-SHEET*s)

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

func _order(drain: bool) -> void:
	for ship in ships:
		var ok: bool = ship.order_pump(0,not draining,0.) if drain else ship.order_opening(0,not want_open,0.)
		if not ok:
			_fail(ship.last_error())
			return
	if drain:
		draining = not draining
	else:
		want_open = not want_open
	refresh()

func _fail(reason: String) -> void:
	running = false
	note.text = "Опыт остановлен. "+reason
	push_error(reason)

func restart() -> void:
	ticks = 0
	fraction = 0.
	draining = false
	want_open = false
	for i in 2:
		var step: float = Trial.RIGHT_PITCH[pitch.selected] if i else 0.6
		if not Trial.start(ships[i],step):
			_fail(ships[i].last_error())
			return
		plots[i].pitch = step
	running = true
	advance(1)
	refresh()

func advance(count: int) -> void:
	for ship in ships:
		if ship.advance_ticks(count)!=count:
			_fail(ship.last_error())
			return
	ticks += count

func refresh() -> void:
	clock.text = ("%.2f с"%(ticks/120.)).replace(".",",")
	play.text = "Пауза" if running else "Пуск"
	speed.text = "×%d"%factor
	doors.text = "Закрыть двери" if want_open else "Открыть двери"
	pump.text = "Остановить откачку" if draining else "Включить откачку"
	note.text = "Меняйте расстояние между стойками справа. После открытия шва включите откачку и проследите за прогибом."
	if draining:
		note.text = "Откачка из трюма до 1 м³/с. Знак минус у расхода означает, что вода возвращается из соседнего помещения."
	if not running:
		note.text = "Пауза. Приказы исполняются на следующем шаге после пуска."
	for i in 2:
		var d: PackedFloat64Array = ships[i].panel_sample(0)
		if d.size()!=14:
			_fail("Нет данных о состоянии переборки")
			return
		plots[i].data = d
		plots[i].queue_redraw()
		if i==1 and running and want_open and d[13]==0. and d[5]>0.:
			note.text = "Дверь справа заклинило. Повторный приказ не устраняет перекос рамы."

func _process(delta: float) -> void:
	if not running:
		return
	fraction += minf(delta,0.2)*Trial.RATE*factor
	var count := floori(fraction)
	if count>0:
		fraction -= count
		advance(count)
		refresh()
