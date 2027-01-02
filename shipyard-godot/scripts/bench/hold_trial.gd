extends ConfirmationDialog
## Начальные условия отдельного рейса. В проект не записываются.
signal chosen(index: int, cubic_m: float, full: bool)

var room := OptionButton.new()
var amount := SpinBox.new()
var full := CheckBox.new()
var capacity := Label.new()
var volumes: PackedFloat64Array

func _ready() -> void:
	theme=get_parent().theme.duplicate()
	var body:=StyleBoxFlat.new()
	body.bg_color=Color("122435")
	body.set_content_margin_all(18.)
	theme.set_stylebox("panel","AcceptDialog",body)
	var border:=StyleBoxFlat.new()
	border.bg_color=Color("20394c")
	border.expand_margin_top=32.
	border.set_corner_radius_all(5)
	theme.set_stylebox("embedded_border","Window",border)
	theme.set_stylebox("embedded_unfocused_border","Window",border)
	var action: StyleBoxFlat=theme.get_stylebox("normal","Button").duplicate()
	action.bg_color=Color("147c70")
	get_ok_button().add_theme_stylebox_override("normal",action)

func _init() -> void:
	title="Рейс с водой в трюме"
	ok_button_text="На стапель"
	cancel_button_text="Отмена"
	var box:=VBoxContainer.new()
	box.add_theme_constant_override("separation",10)
	box.custom_minimum_size.x=420
	add_child(box)
	var caption:=Label.new()
	caption.text="Помещение по плану F4"
	box.add_child(caption)
	room.fit_to_longest_item=true
	box.add_child(room)
	var row:=HBoxContainer.new()
	box.add_child(row)
	amount.min_value=0.
	amount.step=.001
	amount.suffix="м³"
	amount.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	row.add_child(amount)
	full.text="До потолка"
	full.button_pressed=true
	row.add_child(full)
	capacity.modulate=Color("9bdfe5")
	box.add_child(capacity)
	var note:=Label.new()
	note.modulate=Color("bdcfdc")
	note.text="Вода добавится только в текущий рейс.\nПосле спуска она может уйти через открытые проёмы."
	box.add_child(note)
	room.item_selected.connect(func(_i): _update())
	full.toggled.connect(func(_on): _update())
	confirmed.connect(func():
		amount.apply()
		chosen.emit(room.get_selected_id(),amount.value,full.button_pressed))
	visibility_changed.connect(func():
		if not visible: queue_free())

func populate(ship) -> bool:
	volumes=ship.hold_capacities()
	var rooms: Array=JSON.parse_string(ship.flooding_report()).compartments
	for i in volumes.size():
		if volumes[i]<=0.:
			continue
		var b: Array=rooms[i].bounds_m
		room.add_item("№%d     X %.2f … %.2f    Y %.2f … %.2f    Z %.2f м" % [i+1,b[0],b[3],b[1],b[4],b[2]],i)
	if room.item_count==0:
		return false
	room.select(0)
	_update()
	return true

func _update() -> void:
	var v:=volumes[room.get_selected_id()]
	amount.max_value=floor(v*1000.)/1000.
	amount.editable=not full.button_pressed
	amount.visible=not full.button_pressed
	capacity.text="Вместимость  %.3f м³" % v
