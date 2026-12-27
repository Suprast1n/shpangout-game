extends VBoxContainer
## Показания только из того же мира Rust, который приводит вал.
var ship:Node
var model:Node
var expand:=Button.new()
var details:=VBoxContainer.new()
var quick:=Button.new()
var start:=Button.new()
var hard:=Button.new()
var stop:=Button.new()
var summary:=Label.new()
var gauges:=Label.new()
var inspect:=Button.new()
var viewer

func setup(source:Node,blocks:Node):
	ship=source
	model=blocks
	name="SteamPanel"
	expand.toggle_mode=true
	expand.button_pressed=true
	expand.focus_mode=Control.FOCUS_NONE
	expand.toggled.connect(func(on):details.visible=on)
	add_child(expand)
	add_child(details)
	summary.add_theme_color_override("font_color",Color("72ddd0"))
	for label in [summary,gauges]:
		label.add_theme_font_size_override("font_size",13)
		label.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
		details.add_child(label)
	var row:=HBoxContainer.new()
	details.add_child(row)
	_action(row,start,"Розжиг",1,"Поддерживать огонь с автоматической регулировкой. Холодный пуск занимает несколько минут.")
	_action(row,hard,"Форсаж",3,"Полная подача угля. Избыток пара уйдёт через клапан вместе с запасом воды.")
	_action(row,stop,"Погасить",0,"Закрыть подачу угля. Запас пара продолжит питать машину.")
	_action(details,quick,"Начать под парами · 180 °C",2,"Однократный выбор прогретой установки до первого розжига.")
	if not model.rounded.engines.is_empty():
		inspect.text="Осмотреть машину"
		inspect.focus_mode=Control.FOCUS_NONE
		inspect.pressed.connect(_inspect)
		details.add_child(inspect)
	else:
		inspect.free()
	refresh()

func _inspect():
	if is_instance_valid(viewer): return
	viewer=preload("res://scripts/engine_view.gd").new()
	add_child(viewer)
	viewer.setup(model.rounded.engines)

func _action(row:Container,button:Button,title:String,mode:int,hint:String):
	button.text=title
	button.tooltip_text=hint
	button.focus_mode=Control.FOCUS_NONE
	button.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	button.add_theme_font_size_override("font_size",13)
	button.pressed.connect(func():
		ship.stoke(mode)
		refresh())
	row.add_child(button)

func refresh():
	var state:Dictionary=JSON.parse_string(ship.steam_report())
	visible=not state.is_empty()
	if not visible:
		if is_instance_valid(viewer): viewer.queue_free()
		return
	var lines:=PackedStringArray()
	var vented:=0.
	var flow:=0.
	var feed:=0.
	var burn:=0.
	var kw:=0.
	var bar:=0.
	var can_light:=false
	var firing:=false
	for boiler in state.boilers:
		var condition:="Огонь" if boiler.lit else "Погашен"
		if boiler.relief: condition="Сброс пара"
		if not boiler.ready: condition="Блокировка"
		if boiler.wet: condition="Топка залита"
		if not boiler.connected: condition+=" · без вала"
		lines.append("№%d  ·  %.1f °C  ·  %.2f бар  ·  %s"%[boiler.id,boiler.temp,boiler.bar,condition])
		vented+=boiler.vented
		flow+=boiler.flow
		feed+=boiler.feed
		burn+=boiler.burn
		kw+=boiler.kw
		bar=maxf(bar,boiler.bar)
		can_light=can_light or boiler.ready
		firing=firing or boiler.lit
		model.rounded.set_fire(int(boiler.id),boiler.lit and boiler.burn>0.)
	expand.text="Котельная  ·  %.2f бар  ·  %.1f кВт"%[bar,kw]
	summary.text="Уголь %.1f кг   ·   %.0f кг/ч\nПар %.3f   ·   возврат %.3f кг/с"%[state.coal,burn*3600.,flow,feed]
	if vented>0.: summary.text+="\nСброшено за борт  %.2f кг"%vented
	quick.visible=state.fresh
	start.disabled=not can_light or state.coal<=0.
	quick.disabled=start.disabled
	hard.disabled=start.disabled
	stop.disabled=not firing
	if state.coal<=0.: lines.append("Уголь закончился")
	gauges.text="\n".join(lines)
