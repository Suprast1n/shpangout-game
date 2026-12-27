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
var controls:Dictionary={}
var headers:Dictionary={}
var pipes_button:=Button.new()
var pipe_scroll:=ScrollContainer.new()
var rows:=VBoxContainer.new()

func setup(source:Node,blocks:Node):
	ship=source
	model=blocks
	name="SteamPanel"
	expand.toggle_mode=true
	expand.button_pressed=true
	expand.focus_mode=Control.FOCUS_NONE
	expand.toggled.connect(func(on):
		details.visible=on
		if on: pipes_button.button_pressed=false)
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
	pipes_button.toggle_mode=true
	pipes_button.focus_mode=Control.FOCUS_NONE
	pipes_button.toggled.connect(func(on):
		pipe_scroll.visible=on
		if on: expand.button_pressed=false)
	add_child(pipes_button)
	pipe_scroll.horizontal_scroll_mode=ScrollContainer.SCROLL_MODE_DISABLED
	pipe_scroll.custom_minimum_size.y=158
	pipe_scroll.hide()
	add_child(pipe_scroll)
	rows.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	pipe_scroll.add_child(rows)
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
	_headers(state.get("headers",[]))
	_branches(state.get("pipes",[]))

func _stop_valve(engine:int):
	if ship.header_order(engine,not headers[engine].opened): refresh()

func _headers(items:Array):
	pipe_scroll.custom_minimum_size.y=158 if items.is_empty() else 222
	for h in items:
		var id:=int(h.engine)
		if model.pipes.headers.has(id):
			model.pipes.headers[id].readout(h.bar,h.open)
		if not headers.has(id):
			var gauge:=Label.new()
			gauge.add_theme_font_size_override("font_size",13)
			gauge.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
			gauge.modulate=Color("f6ce8c")
			rows.add_child(gauge)
			var stop_valve:=Button.new()
			stop_valve.focus_mode=Control.FOCUS_NONE
			stop_valve.add_theme_font_size_override("font_size",13)
			stop_valve.tooltip_text="Перекрывает подачу к машине. При разрыве закройте также вентиль повреждённой ветви."
			stop_valve.pressed.connect(_stop_valve.bind(id))
			rows.add_child(stop_valve)
			headers[id]={"gauge":gauge,"valve":stop_valve}
		var item:Dictionary=headers[id]
		item.opened=h.open
		item.bar=h.bar
		item.gauge.text="Коллектор №%d · %.2f бар · %.3f кг/с"%[id,h.bar,h.flow]
		item.valve.text="Стопорный клапан · закрыть" if h.open else "Стопорный клапан · открыть"

func _order(key:Vector2i,damage:bool):
	var branch:Dictionary=controls[key]
	var action:int=(3 if branch.broken else 2) if damage else (0 if branch.open else 1)
	if ship.pipe_order(key.x,key.y,action): refresh()

func _branches(lines:Array):
	model.pipes.refresh(lines)
	pipes_button.visible=not lines.is_empty()
	var leaking:=lines.filter(func(line):return line.open and line.broken and line.leak>0.).size()
	pipes_button.text="Паропроводы  ·  %d"%lines.size()
	if leaking>0: pipes_button.text+="  ·  Утечка!"
	pipes_button.modulate=Color("ffb276") if leaking>0 else Color.WHITE
	for line in lines:
		var key:=Vector2i(line.boiler,line.engine)
		if not controls.has(key):
			var label:=Label.new()
			label.add_theme_font_size_override("font_size",13)
			label.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
			rows.add_child(label)
			var row:=HBoxContainer.new()
			rows.add_child(row)
			var valve:=Button.new()
			var damage:=Button.new()
			for btn in [valve,damage]:
				btn.size_flags_horizontal=Control.SIZE_EXPAND_FILL
				btn.focus_mode=Control.FOCUS_NONE
				btn.add_theme_font_size_override("font_size",13)
				row.add_child(btn)
				btn.pressed.connect(_order.bind(key,btn==damage))
			controls[key]={"label":label,"valve":valve,"damage":damage}
		var branch:Dictionary=controls[key]
		branch.open=line.open
		branch.broken=line.broken
		var text:="№%d → №%d   ·   "%[key.x,key.y]
		if not line.open: text+="Вентиль закрыт"
		elif line.broken: text+="Утечка %.3f кг/с"%line.leak
		elif line.get("header",false) and headers.has(key.y) and line.flow==0. and line.bar<headers[key.y].bar:
			text+="Нет подачи · %.2f бар"%line.bar
		else: text+="%.2f бар   ·   %.3f кг/с"%[line.bar,line.flow]
		if line.escaped>0.: text+="\nПотеряно %.2f кг"%line.escaped
		branch.label.text=text
		branch.label.modulate=Color("ffb276") if line.broken else Color("94d9d3")
		branch.valve.text="Закрыть" if line.open else "Открыть"
		branch.damage.text="Ремонт" if line.broken else "Разрыв"
		branch.damage.disabled=line.broken and line.open
		branch.damage.tooltip_text="Закройте вентиль перед ремонтом" if branch.damage.disabled else ("Восстановить муфту" if line.broken else "Испытание разрыва у машины")
