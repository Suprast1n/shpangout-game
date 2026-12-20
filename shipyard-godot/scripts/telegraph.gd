extends VBoxContainer
## Управление временным приводом ходовой пробы, а не установка двигателя.
const COMMANDS := [-1.0,-0.5,-0.28,0.0,0.28,0.5,1.0]
const TEXT := ["Полный назад","Средний назад","Малый назад","Стоп",
	"Малый вперёд","Средний вперёд","Полный вперёд"]
const STATIONS := ["Левый борт","Средний вал","Правый борт"]
const STOP := 3
var ship: Node
var split := CheckButton.new()
var details := VBoxContainer.new()
var ports: Array[OptionButton] = []
var status_labels: Array[Label] = []
var to_port: Button
var to_starboard: Button
var active := false

func setup(source: Node) -> void:
	ship=source
	name="MachineTelegraph"
	add_theme_constant_override("separation",3)
	split.name="IndependentTelegraph"
	split.text="Раздельный телеграф"
	split.focus_mode=Control.FOCUS_NONE
	split.tooltip_text="Без галочки W/S подают общую тягу. Руль A/D работает в обоих режимах."
	split.toggled.connect(_toggle)
	add_child(split)
	add_child(details)
	for i in 3:
		var row:=HBoxContainer.new()
		details.add_child(row)
		var heading:=Label.new()
		heading.text=STATIONS[i]
		heading.custom_minimum_size.x=101
		heading.add_theme_font_size_override("font_size",13)
		row.add_child(heading)
		var lever:=OptionButton.new()
		lever.name=["PortOrder","CenterOrder","StarboardOrder"][i]
		lever.focus_mode=Control.FOCUS_NONE
		lever.fit_to_longest_item=false
		lever.custom_minimum_size.x=134
		lever.size_flags_horizontal=Control.SIZE_EXPAND_FILL
		for option in TEXT:
			lever.add_item(option)
		lever.select(STOP)
		lever.item_selected.connect(_orders_changed)
		row.add_child(lever)
		ports.append(lever)
		var readout:=Label.new()
		readout.horizontal_alignment=HORIZONTAL_ALIGNMENT_RIGHT
		readout.add_theme_font_size_override("font_size",12)
		readout.modulate=Color("#b7c9d4")
		details.add_child(readout)
		status_labels.append(readout)
	var buttons:=HFlowContainer.new()
	details.add_child(buttons)
	to_port=_button(buttons,"Влево",_preset.bind(0,5))
	to_port.name="TurnPort"
	to_starboard=_button(buttons,"Вправо",_preset.bind(5,0))
	to_starboard.name="TurnStarboard"
	var stop:=_button(buttons,"Стоп всем",_preset.bind(STOP,STOP))
	stop.name="StopAllShafts"
	var hint:=Label.new()
	hint.text="Разворот: один борт вперёд, другой назад. A/D — руль."
	hint.add_theme_font_size_override("font_size",12)
	hint.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	details.add_child(hint)
	_refresh()

func _button(box: Container,caption: String,cb: Callable) -> Button:
	var b:=Button.new()
	b.text=caption
	b.focus_mode=Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size",13)
	b.pressed.connect(cb)
	box.add_child(b)
	return b

func _toggle(on: bool) -> void:
	if not ship.set_telegraph(on,0.0,0.0,0.0):
		split.set_pressed_no_signal(false)
	_refresh()

func stop_all() -> void:
	_preset(STOP,STOP)


func _preset(port_index: int,starboard_index: int) -> void:
	# Полный задний соответствует половине номинальной тяги. Парный
	# средний передний компенсирует её по знаку на месте.
	ports[0].select(port_index)
	ports[1].select(STOP)
	ports[2].select(starboard_index)
	_orders_changed(STOP)

func _orders_changed(_index: int) -> void:
	if split.button_pressed:
		ship.set_telegraph(true,COMMANDS[ports[0].selected],COMMANDS[ports[1].selected],
			COMMANDS[ports[2].selected])
	_refresh()

func _refresh() -> void:
	var v: PackedFloat64Array=ship.telegraph_report()
	visible=v.size()==13 and v[4]+v[5]+v[6]>0.0
	if not visible:
		active=false
		details.hide()
		return
	active=v[0]>0.5
	split.set_pressed_no_signal(active)
	details.visible=active
	to_port.disabled=v[4]<1.0 or v[6]<1.0
	to_starboard.disabled=to_port.disabled
	for i in 3:
		ports[i].get_parent().visible=v[i+4]>0.0
		status_labels[i].visible=v[i+4]>0.0
		var option:=COMMANDS.find(v[i+1])
		ports[i].select(option if option>=0 else STOP)
		status_labels[i].text="%d вал(а) · %+.0f об/мин · %+.2f кН" % [
			int(v[i+4]),v[i+10],v[i+7]*0.001]
