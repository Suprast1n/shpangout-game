extends CanvasLayer
## Приборы читают фактический руль и ход судна, не имитируют их движением рычага.
const WHEEL_LIMIT := 0.35 # Команда перекладки, рад; та же для клавиш.
const BRASS := Color("#ebc78e")
const INK := Color("#a5c9d8")

class WheelDial extends Control:
	var angle := 0.0
	var available := false

	func _draw() -> void:
		var c:=Vector2(size.x*0.5,26.0)
		var brass:=Color("#e9c38b") if available else Color("#7994a5")
		draw_circle(c,23.5,Color("#091824"),true,-1.0,true)
		draw_arc(c,23.0,0.0,TAU,48,Color("#47667b"),1.0,true)
		for a in [-0.95,0.0,0.95]:
			var v:=Vector2.UP.rotated(a)
			draw_line(c+v*25.0,c+v*31.0,Color("#a3bbcc"),1.25,true)
		# Видимая спица поворачивается в сторону фактического отклонения руля.
		var turn:=clampf(angle/20.0,-1.0,1.0)*0.95
		for i in 6:
			var v:=Vector2.UP.rotated(turn+float(i)*TAU/6.0)
			draw_line(c+v*4.0,c+v*20.8,brass,1.3,true)
		draw_arc(c,18.3,0.0,TAU,42,brass,2.0,true)
		draw_circle(c,3.8,brass,true,-1.0,true)
		draw_circle(c+Vector2.UP.rotated(turn)*19.0,3.0,Color("#fff4d8"),true,-1.0,true)

var panel := PanelContainer.new()
var readout := Label.new()
var speed_caption: Label
var order_status := Label.new()
var rudder_readout := Label.new()
var dial := WheelDial.new()
var gear := VBoxContainer.new()
var common := HBoxContainer.new()
var rudder_buttons := HBoxContainer.new()
var lever := OptionButton.new()
var split_mount := VBoxContainer.new()
var port := Button.new()
var starboard := Button.new()
var _deck := false
var _source
var _telegraph
var _trial: Node


func setup(source, telegraph, trial: Node) -> void:
	_source=source
	_telegraph=telegraph
	_trial=trial
	layer=3
	name="HelmStation"
	panel.name="HelmPanel"
	panel.custom_minimum_size.x=306.0
	add_child(panel)
	panel.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT)
	panel.offset_left=-322.0
	panel.offset_right=-16.0
	panel.offset_top=-16.0
	panel.offset_bottom=-16.0
	panel.grow_horizontal=Control.GROW_DIRECTION_BEGIN
	panel.grow_vertical=Control.GROW_DIRECTION_BEGIN
	var skin:=StyleBoxFlat.new()
	skin.bg_color=Color("#101e2bf4")
	skin.border_color=Color("#557888")
	skin.set_border_width_all(1)
	skin.border_width_top=2
	skin.set_corner_radius_all(8)
	skin.set_content_margin_all(12.0)
	panel.add_theme_stylebox_override("panel",skin)
	var column:=VBoxContainer.new()
	column.add_theme_constant_override("separation",7)
	panel.add_child(column)
	var head:=HBoxContainer.new()
	column.add_child(head)
	var title:=_label("ПОСТ УПРАВЛЕНИЯ",13,INK)
	title.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	head.add_child(title)
	var head_speed:=VBoxContainer.new()
	head_speed.add_theme_constant_override("separation",0)
	head.add_child(head_speed)
	readout=_label("0.0 уз",23,Color("#f8f1df"))
	readout.name="SpeedKnots"
	readout.horizontal_alignment=HORIZONTAL_ALIGNMENT_RIGHT
	head_speed.add_child(readout)
	speed_caption=_label("СКОРОСТЬ ПО ВОДЕ",10,INK)
	speed_caption.horizontal_alignment=HORIZONTAL_ALIGNMENT_RIGHT
	head_speed.add_child(speed_caption)
	column.add_child(HSeparator.new())
	var row:=HBoxContainer.new()
	row.add_theme_constant_override("separation",10)
	column.add_child(row)
	gear.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	row.add_child(gear)
	gear.add_child(_label("ТЕЛЕГРАФ",11,INK))
	order_status=_label("Стоп",15,BRASS)
	order_status.name="CurrentOrder"
	gear.add_child(order_status)
	gear.add_child(common)
	for option: String in source.TITLES:
		lever.add_item(option)
	lever.fit_to_longest_item=false
	lever.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	lever.focus_mode=Control.FOCUS_NONE
	lever.tooltip_text="Приказ машине · стрелки ↑/↓, End — стоп"
	lever.item_selected.connect(_order)
	common.add_child(lever)
	var wheel := VBoxContainer.new()
	wheel.custom_minimum_size.x=96.0
	wheel.add_theme_constant_override("separation",0)
	row.add_child(wheel)
	var side_heading:=_label("ШТУРВАЛ",11,INK)
	side_heading.horizontal_alignment=HORIZONTAL_ALIGNMENT_CENTER
	wheel.add_child(side_heading)
	dial.custom_minimum_size=Vector2(70.0,53.0)
	dial.mouse_filter=Control.MOUSE_FILTER_IGNORE
	wheel.add_child(dial)
	rudder_readout=_label("Прямо",13,BRASS)
	rudder_readout.name="RudderDegrees"
	rudder_readout.horizontal_alignment=HORIZONTAL_ALIGNMENT_CENTER
	wheel.add_child(rudder_readout)
	column.add_child(rudder_buttons)
	rudder_buttons.add_child(port)
	rudder_buttons.add_child(starboard)
	_button(port,"◀ Влево","Удерживай, чтобы переложить руль влево (← / A)")
	_button(starboard,"Вправо ▶","Удерживай, чтобы переложить руль вправо (→ / D)")
	column.add_child(split_mount)
	if telegraph:
		telegraph.reparent(split_mount)
	# Пока не на плаву, пост не перекрывает управление спуском.
	hide()


func _button(button: Button, caption: String, help: String) -> void:
	button.text=caption
	button.tooltip_text=help
	button.focus_mode=Control.FOCUS_NONE
	button.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	button.add_theme_font_size_override("font_size",13)


func _label(caption: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text=caption
	label.mouse_filter=Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size",font_size)
	label.add_theme_color_override("font_color",color)
	return label


func _order(index: int) -> void:
	_source.selected=index
	_trial._update_hud()


func mouse_rudder() -> float:
	if not visible or _deck or not panel.is_visible_in_tree():
		return 0.0
	return WHEEL_LIMIT*(float(starboard.button_pressed)-float(port.button_pressed))


func sync(afloat: bool, on_deck: bool, chart: bool, own_speed: float, actual: PackedFloat64Array, running: bool,
	manual_order: int) -> void:
	visible=afloat and not chart
	panel.visible=visible
	if not visible:
		return
	var independent: bool=_telegraph!=null and _telegraph.active
	_deck=on_deck
	lever.select(_source.selected)
	var command: int=manual_order if manual_order>=0 else _source.selected
	order_status.text="Раздельно" if independent else _source.TITLES[command]
	if not running:
		order_status.text+=" · пауза"
	common.visible=not _deck and not independent
	split_mount.visible=not _deck
	rudder_buttons.visible=not _deck
	port.disabled=not running
	starboard.disabled=not running
	var speed:=absf(own_speed)*1.943844
	readout.text="%.1f уз" % speed
	speed_caption.text="ЗАДНИЙ ХОД ПО ВОДЕ" if speed>=0.05 and own_speed<0.0 else "СКОРОСТЬ ПО ВОДЕ"
	dial.available=actual.size()==3
	dial.angle=actual[0] if dial.available else 0.0
	dial.queue_redraw()
	var degrees:=roundi(absf(dial.angle))
	rudder_readout.text="Нет руля" if not dial.available else ("Прямо" if degrees==0 else "%s %d°" % [
		"Лево" if dial.angle<0.0 else "Право",degrees])
	if not panel.get_parent() is Container:
		panel.reset_size()
