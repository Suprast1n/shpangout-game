extends Node3D
## Поперечная качка под действием регулярной волны. Время и вода из ShipSim.
const Trial := preload("res://scripts/wide_hold_trial.gd")
const Volume := preload("res://scripts/loft_volume.gd")
const PERIODS := [4., 5., 5.5, 6.1, 6.6, 7., 8., 9.]
var ship = ClassDB.instantiate("ShipSim")
var room := preload("res://scripts/wide_hold_room.gd").new()
var camera := Camera3D.new()
var pool := MeshInstance3D.new()
var paint := ShaderMaterial.new()
var hud := CanvasLayer.new()
var contact := preload("res://scripts/wide_hold_contact.gd").new()
var cases := OptionButton.new()
var period := OptionButton.new()
var pause := Button.new()
var calm := Button.new()
var view := Button.new()
var follow := Button.new()
var message := Label.new()
var reading := Label.new()
var running := false
var gates := Button.new()
var window_button := Button.new()
var speed := Button.new()
var flow := Label.new()
var capsize_time := -1.
var multiplier := 1
var close_up := false
var elapsed := 0.
var peak := 0.

func _ready() -> void:
	add_child(ship)
	ship.process_mode = Node.PROCESS_MODE_DISABLED
	ship.add_child(room)
	ship.add_child(pool)
	pool.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	paint.shader = preload("res://shaders/inside_surface.gdshader")
	paint.set_shader_parameter("hold_base",0.)
	paint.set_shader_parameter("surface_only",false)
	var rings: Array[PackedVector3Array] = []
	var hull: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://blueprints/barge.json"))
	for frame in hull.frames:
		var ring := PackedVector3Array()
		for p in frame.section:
			ring.append(Vector3(frame.station,p.y,-p.x))
		rings.append(ring)
	Volume.bind(rings,[paint])
	pool.material_override = paint
	add_child(camera)
	camera.current = true
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color("101e28")
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color("cce1ec")
	env.ambient_light_energy = 0.43
	camera.environment = env
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-35,65,0)
	light.light_energy = 0.8
	add_child(light)
	_controls()
	restart()

func restart() -> void:
	contact.reset()
	running = false
	peak = 0.
	elapsed = 0.
	if not Trial.start(ship,cases.selected) or not ship.set_beam_wave(PERIODS[period.selected], Trial.AMPLITUDE):
		message.text = "Опыт не запущен. " + ship.last_error()
		return
	room.configure(cases.selected)
	gates.visible = Trial.has_ports(cases.selected)
	flow.visible = gates.visible
	window_button.visible = cases.selected==Trial.Layout.ACCIDENT
	follow.visible = window_button.visible
	gates.disabled = false
	window_button.disabled = false
	capsize_time = -1.
	calm.disabled = false
	running = true
	refresh()

func _process(delta: float) -> void:
	if not running:
		return
	elapsed += minf(delta,0.15)*120.*multiplier
	var count := floori(elapsed)
	if count > 0:
		elapsed -= count
		advance(count)
		refresh()

func advance(count: int) -> void:
	for i in count:
		ship.advance_ticks(1)
		if cases.selected==Trial.Layout.ACCIDENT:
			contact.sample(ship.turning_contacts(),(ship.tick()-Trial.SETTLE)/120.)
		var d: PackedFloat64Array = ship.transverse_water()
		peak = maxf(peak,absf(d[3]))
		if capsize_time<0. and absf(d[0])>=PI/2.:
			capsize_time = (ship.tick()-Trial.SETTLE)/120.
	if count>0:
		gates.disabled = false
		window_button.disabled = false

func refresh() -> void:
	pool.mesh = ship.flood_mesh()
	paint.set_shader_parameter("sim_time",ship.simulation_time())
	var d: PackedFloat64Array = ship.transverse_water()
	var accident := cases.selected==Trial.Layout.ACCIDENT
	if close_up and accident:
		camera.position = ship.to_global(Vector3(1.82,1.8,1.18))
		camera.look_at(ship.to_global(Vector3(0,1.76,2.88)),ship.global_basis.y)
		camera.fov = 69.
	elif accident and follow.button_pressed:
		# В осях корпуса потолок остаётся сверху, поворот зеркала виден целиком.
		var target: Vector3 = ship.to_global(Vector3(0.,1.5,0.))
		camera.position = target + ship.global_basis.x*9.35
		camera.look_at(target,ship.global_basis.y)
		camera.fov = 37.
	elif close_up and Trial.has_ports(cases.selected):
		camera.position = ship.to_global(Vector3(1.64,0.92,-0.52))
		camera.look_at(ship.to_global(Vector3(0.13,0.25,1.03)),ship.global_basis.y)
		camera.fov = 50.
	elif close_up:
		camera.position = ship.to_global(Vector3(1.86,1.08,1.96))
		camera.look_at(ship.to_global(Vector3(-0.74,0.52,-2.14)),ship.global_basis.y)
		camera.fov = 43.
	else:
		var target: Vector3 = ship.to_global(Vector3(0,1.28,0))
		if accident:
			target = ship.to_global(Vector3(0,1.51,0))
			var front: Vector3 = ship.global_basis.x
			front.y = 0.
			var radius := 1.6*absf(cos(d[0])) + 3.12*absf(sin(d[0]))
			camera.position = target + front.normalized()*(2.5+4.4*maxf(1.6,radius)) + Vector3.UP*0.44
		else:
			camera.position = target + Vector3(8.6,1.17,0)
		camera.look_at(target,Vector3.UP)
		camera.fov = 37.
	pause.text = "Пауза" if running else "Пуск"
	view.text = "Разрез" if close_up else "Из трюма"
	if gates.visible:
		_show_ports()
		if not close_up:
			view.text = "У окна" if accident else "У вырезов"
	var side := "ПБ" if d[0] > 0. else "ЛБ"
	var weather := "Штиль" if calm.disabled else "Боковая волна 0,56 м"
	message.text = "%s     /     %.2f с     /     Крен %.2f° %s" % [
		weather,(ship.tick()-Trial.SETTLE)/120.,absf(rad_to_deg(d[0])),side if absf(d[0])>0.00009 else ""]
	if accident:
		contact.refresh(ship,camera,not close_up)
		follow.disabled = close_up
		message.text += "     /     В трюме %.2f м³" % (d[1]+d[2])
	reading.text = "ЛБ    %.2f м³      ·      Центр воды    %+.2f м      ·      Макс. сдвиг    %.2f м      ·      ПБ    %.2f м³" % [
		d[1],d[3],peak,d[2]]
	if accident:
		reading.text = "ЛБ   %.2f м³     /     Центр воды   %+.2f м от оси  ·  %.2f м от настила     /     ПБ   %.2f м³" % [
			d[1],d[3],d[6],d[2]]

func _panel(bottom: bool) -> VBoxContainer:
	var panel := PanelContainer.new()
	hud.add_child(panel)
	panel.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE if bottom else Control.PRESET_TOP_WIDE)
	if bottom:
		panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	var bg := StyleBoxFlat.new()
	bg.bg_color = Color("0d1925ed")
	bg.border_color = Color("906e45")
	bg.set_border_width(SIDE_TOP if bottom else SIDE_BOTTOM,1)
	for i in 4:
		bg.set_content_margin(i,9.)
	panel.add_theme_stylebox_override("panel",bg)
	var stack := VBoxContainer.new()
	panel.add_child(stack)
	return stack

func _controls() -> void:
	add_child(hud)
	hud.add_child(contact)
	var top := _panel(false)
	var row := HFlowContainer.new()
	row.alignment = FlowContainer.ALIGNMENT_CENTER
	top.add_child(row)
	for title in ["Широкий трюм","Две продольные переборки","Цистерна без зазора",
			"Переборки с вырезами","Низкие переборки","Авария · высокий груз"]:
		cases.add_item(title)
	cases.tooltip_text = "В начале каждого опыта 9,6 м³ воды. При смене варианта опыт начинается заново.\nНизкие переборки позволяют воде переливаться через кромку на высоте 41 см.\nВ аварии центр массы сухой баржи поднят до 3,10 м. Бортовое окно открыто."
	cases.item_selected.connect(func(_i): restart())
	for seconds in PERIODS:
		period.add_item("Период %.1f с" % seconds)
	period.select(3)
	period.tooltip_text = "Период внешней волны. Собственный период воды в открытом трюме около 6,1 с."
	period.item_selected.connect(func(_i): restart())
	var reset := Button.new()
	reset.text = "Сначала"
	reset.pressed.connect(restart)
	var back := Button.new()
	back.text = "Назад"
	back.pressed.connect(func(): get_tree().change_scene_to_file("res://scenes/breach_lab.tscn"))
	calm.text = "Штиль"
	calm.tooltip_text = "Остановить внешнее волнение и наблюдать затухание колебаний."
	calm.pressed.connect(func():
		ship.clear_wave_field()
		calm.disabled = true
		refresh())
	pause.pressed.connect(func(): running = not running; refresh())
	view.pressed.connect(func(): close_up = not close_up; refresh())
	follow.text = "С корпусом"
	follow.toggle_mode = true
	follow.tooltip_text = "Камера поворачивается вместе с баржей. Нажми ещё раз, чтобы вернуться к горизонту."
	follow.toggled.connect(func(_pressed): refresh())
	gates.pressed.connect(_toggle.bind(0,gates))
	gates.tooltip_text = "Управление шестью нижними вырезами. Открытая кромка низких переборок останется свободной."
	window_button.pressed.connect(_toggle.bind(Trial.WINDOW,window_button))
	window_button.tooltip_text = "Окно левого борта. Приказ действует с первого шага после нажатия или снятия паузы."
	speed.text = "×1"
	speed.tooltip_text = "Скорость опыта. Шаг расчёта остаётся 1/120 с."
	speed.pressed.connect(func():
		multiplier = 4 if multiplier==1 else 1
		speed.text = "×%d" % multiplier)
	for control in [cases,period,pause,speed,gates,window_button,calm,reset,view,follow,back]:
		control.focus_mode = Control.FOCUS_NONE
		row.add_child(control)
	message.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	message.add_theme_color_override("font_color",Color("edc689"))
	top.add_child(message)
	reading.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	reading.add_theme_color_override("font_color",Color("d2eef5"))
	reading.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	reading.tooltip_text = "Сдвиг от оси в метрах. Знак плюс соответствует правому борту."
	var bottom := _panel(true)
	flow.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	flow.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	flow.add_theme_color_override("font_color",Color("edc689"))
	flow.tooltip_text = "Стрелка показывает направление суммарного расхода через каждую переборку."
	bottom.add_child(flow)
	bottom.add_child(reading)
	contact.attach(bottom)

func _toggle(index: int, button: Button) -> void:
	var sample: PackedFloat64Array = ship.opening_sample(index)
	if sample.is_empty() or not ship.order_opening(index,sample[1]==0.,0.):
		message.text = "Команда не принята. " + ship.last_error()
		return
	# Приказ исполняется на следующем физическом шаге, в том числе после паузы.
	button.disabled = true
	button.text = "Приказ принят"

func _rate(q: float) -> String:
	if absf(q)<0.00005:
		return "0 л/с"
	return "%s %.1f л/с" % ["→" if q>0. else "←",absf(q)*1000.]

func _through(start: int, count: int) -> float:
	var q := 0.
	for i in range(start,start+count):
		q += ship.opening_sample(i)[0]
	return q

func _show_ports() -> void:
	var open: bool = ship.opening_sample(0)[1]>0.
	room.shutters.visible = not open
	if not gates.disabled:
		gates.text = "Закрыть вырезы" if open else "Открыть вырезы"
	var display := "Вырезы     ЛБ   %s   середина   %s   ПБ" % [_rate(_through(0,3)),_rate(_through(3,3))]
	if cases.selected==Trial.Layout.LOW:
		var n := Trial.STRIPS
		display += "       /       Через верх     ЛБ   %s   середина   %s   ПБ" % [_rate(_through(6,n)),_rate(_through(6+n,n))]
	elif cases.selected==Trial.Layout.ACCIDENT:
		var port: PackedFloat64Array = ship.opening_sample(Trial.WINDOW)
		room.cover.visible = port[1]==0.
		if not window_button.disabled:
			window_button.text = "Открыть окно" if room.cover.visible else "Закрыть окно"
		var status := "закрыто" if room.cover.visible else "открыто"
		if absf(port[0])>=0.00005:
			status = "%s %.1f л/с" % ["приток" if port[0]>0. else "сток",absf(port[0])*1000.]
		display += "       /       Окно ЛБ    " + status
		if capsize_time>=0.:
			display += "       /       Крен 90° на %.1f с" % capsize_time
		elif absf(ship.transverse_water()[0])>PI/3.:
			display += "       /       Большой крен"
	flow.text = display
