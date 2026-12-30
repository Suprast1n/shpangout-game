extends Node
## Единое рабочее место. Панели отправляют те же транзакции редактора,
## что и правки на чертеже. Смена слоя не меняет проект.
const Parts=preload("res://scripts/bench/yard_parts.gd")
const Bindings=preload("res://scripts/bench/bindings.gd")
const BeamInspector=preload("res://scripts/bench/beam_inspector.gd")
const BeamRun=preload("res://scripts/bench/beam_run.gd")
const LongRun=preload("res://scripts/bench/long_run.gd")
const HatchFrame=preload("res://scripts/bench/hatch_frame.gd")
var opening:=false
var shaft_mode:=false
var longitudinal:=false
var series_tool: BeamRun
var series_edit:=false
var binding_tool: Bindings
var binding_edit:=false
const Lines=preload("res://scripts/bench/lines.gd")
var curve_edit:=false
var curve_tool: Lines
const Bow=preload("res://scripts/bench/bow.gd")
var bow_edit:=false
var bow_tool: Bow
var bow_seed: OptionButton
const Stern=preload("res://scripts/bench/stern.gd")
var stern_edit:=false
var stern_kind:=0
var counter:=100.
var rounding:=100.
var lift:=float(Stern.SHAPES[0][0])
var breadth:=float(Stern.SHAPES[0][1])
var stern_tool: Stern
var seed_style: OptionButton
const PAGES=["Корпус","Набор","Палубы","Переборки","Надстройка","Механизмы","Оснащение"]
const STEEL=["pillar","beam","girder","keel","webframe"]
const Plant=preload("res://scripts/bench/plant.gd")
var plant_tool:Plant
var pipe_edit:=false
var bilge_mode:=false
var pipe_tool
var plant_edit:=false
const PIPE_PARTS=["boiler","steamengine","condenser","pump","shaft","propeller"]
const ENGINE=["boiler","steamengine","condenser","pump","shaft","propeller","bunker","uptake","stack"]
const OUTFIT=["roof","funnel","funnel_top","mast","boat","winch","vent","door","stairs","light"]
const GOLD=Color("f1c781")
const MUTED=Color("a8bdca")
var e
var b
var stage
var inspector:=VBoxContainer.new()
var scroller:=ScrollContainer.new()
var tabs: Array[Button]=[]
var views: Array[Button]=[]
const WallSupport = preload("res://scripts/bench/wall_support.gd")
var wall_index := -1
var wall_view: WallSupport
var page:=0
var layer:=0
var fields:={}
var active_id:=-1
var chosen:=""
var form: VBoxContainer
var manual_panel

var current_project:=""
var selected_run:=-1
var caption:=Label.new()
var tool_bar:=HFlowContainer.new()
var highlight:=MeshInstance3D.new()
var refit:=Button.new()
var snap_toggle:CheckButton
var pending_sync:=false


func setup(editor) -> void:
	e=editor
	e.add_child(self)
	b=e.bench
	b.navigator=self
	stage=b.stage
	stage.visible_grid=false
	stage.update_grid()
	stage.viewport.add_child(highlight)
	stage.action.connect(_pick)
	# Вспомогательные действия не конкурируют с основной кнопкой установки.
	for item in editor.find_child("EditorBar",true,false).get_children():
		if item is Button and not item is OptionButton and item.name!="LaunchAndWalk" and not item.text.begins_with("Спуск"):
			_flat(item)

	b.choose(6)
	# Инструменты редактирования листов остаются поверх вида, только когда включены.
	var mid=b.get_node("WorkArea")
	var view=stage.get_parent()
	view.add_child(tool_bar)
	view.move_child(tool_bar,1)
	var modes:=ButtonGroup.new()
	for i in 4:
		var btn:=_button(tool_bar,["Снаружи","Каркас","Без палуб","Трюм"][i],show_layer.bind(i))
		_flat(btn)
		btn.toggle_mode=true
		btn.button_group=modes
		views.append(btn)
	views[0].button_pressed=true
	var camera:=OptionButton.new()
	camera.add_item("Орбита")
	camera.add_item("Дрон")
	camera.item_selected.connect(func(i):
		stage.orbit=i==0
		if stage.orbit: b._fit()
		_help())
	tool_bar.add_child(camera)
	_flat(_button(tool_bar,"Вписать",b._fit))
	refit.text="К машинам"
	refit.toggle_mode=true
	refit.tooltip_text="Оставить в кадре только механизмы и их фундаменты. Повторное нажатие вернёт корпус."
	refit.pressed.connect(func():
		layers()
		if refit.button_pressed:
			var engine=stage.blocks.filter(func(item):return item.kind not in ["stack","uptake","propeller","shaft"])
			if not engine.is_empty():
				stage.yaw=-1.12
				stage.pitch=0.46
				b._fit_boxes(engine))
	tool_bar.add_child(refit)
	var center:=CheckBox.new()
	center.text="Центры"
	center.toggled.connect(func(on): stage.marks.visible=on)
	tool_bar.add_child(center)
	var band:=HFlowContainer.new()
	b.add_child(band)
	b.move_child(band,0)
	band.add_theme_constant_override("h_separation",12)
	var nav:=ButtonGroup.new()
	for i in PAGES.size():
		var tab:=_button(band,"  %02d    %s  " % [i+1,PAGES[i]],open_page.bind(i))
		_flat(tab)
		tab.toggle_mode=true
		tab.button_group=nav
		tab.custom_minimum_size.y=37
		tab.add_theme_color_override("font_pressed_color",GOLD)
		var active:=StyleBoxFlat.new()
		active.bg_color=Color("213243")
		active.border_color=GOLD
		active.border_width_bottom=3
		active.set_content_margin_all(7)
		active.set_corner_radius_all(4)
		tab.add_theme_stylebox_override("pressed",active)
		tab.add_theme_stylebox_override("hover_pressed",active)
		tabs.append(tab)
	var panel:=PanelContainer.new()
	var bg:=StyleBoxFlat.new()
	bg.bg_color=Color("15293b")
	bg.set_content_margin_all(12)
	bg.set_corner_radius_all(6)
	panel.add_theme_stylebox_override("panel",bg)
	panel.custom_minimum_size.x=316
	mid.add_child(panel)
	mid.move_child(panel,0)
	panel.add_child(scroller)
	scroller.horizontal_scroll_mode=ScrollContainer.SCROLL_MODE_DISABLED
	scroller.add_child(inspector)
	inspector.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	inspector.add_theme_constant_override("separation",9)
	inspector.add_child(caption)
	caption.add_theme_color_override("font_color",GOLD)
	caption.add_theme_font_size_override("font_size",19)
	caption.clip_text=true
	caption.text_overrun_behavior=TextServer.OVERRUN_TRIM_ELLIPSIS
	manual_panel=b.groups["Свободный каркас"]
	manual_panel.reparent(inspector)
	manual_panel.hide()
	b.help.clip_text=true
	_help()

func _flat(btn: Button):
	var flat:=StyleBoxEmpty.new()
	flat.set_content_margin_all(7)
	btn.add_theme_stylebox_override("normal",flat)
	btn.add_theme_color_override("font_color",MUTED)

func _help():
	b.help.text="ПКМ  вращать     ·     СКМ  сдвинуть     ·     Колесо  приблизить     ·     ЛКМ  выбрать деталь" if stage.orbit else "ПКМ  обзор     ·     WASD  полёт     ·     Q / E  высота     ·     Shift  быстрее"

func _button(parent, title: String, fn: Callable, primary:=false) -> Button:
	var btn:=Button.new()
	btn.text=title
	btn.pressed.connect(fn)
	parent.add_child(btn)
	if primary:
		var style:=StyleBoxFlat.new()
		style.bg_color=Color("167567")
		style.set_content_margin_all(10)
		style.set_corner_radius_all(5)
		btn.add_theme_stylebox_override("normal",style)
	return btn

func _note(title: String, color:=MUTED) -> Label:
	var label:=Label.new()
	label.text=title
	label.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_color_override("font_color",color)
	form.add_child(label)
	return label

func _line() -> HBoxContainer:
	var row:=HBoxContainer.new()
	form.add_child(row)
	return row

func _field(key: String,title: String,v: float,minimum:=-1500.,maximum:=1500.,step:=0.01) -> SpinBox:
	var row:=_line()
	var txt:=Label.new()
	txt.text=title
	txt.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	row.add_child(txt)
	var s:=SpinBox.new()
	s.custom_minimum_size.x=122
	s.min_value=minimum
	s.max_value=maximum
	s.step=step
	s.value=v
	if step<1.: s.suffix="м"
	row.add_child(s)
	fields[key]=s
	return s

func _menu(entries: Array, fn: Callable, pick:=0) -> OptionButton:
	var m:=OptionButton.new()
	m.fit_to_longest_item=false
	m.clip_text=true
	form.add_child(m)
	for entry in entries:
		m.add_item(str(entry))
	m.select(pick)
	if fn.is_valid(): m.item_selected.connect(fn)
	return m

func _v(key: String) -> float:
	return fields[key].value

func sync():
	if not stage: return
	if series_tool and series_tool.saved!=e.canonical: series_edit=false
	if curve_tool and curve_tool.saved!=e.canonical: curve_edit=false
	if current_project!=e.hull.name:
		current_project=e.hull.name
		wall_index=-1
		binding_edit=false
		stern_edit=false
		bow_edit=false
		page=0
		layer=0
		selected_run=-1
		active_id=-1
	caption.text=e.hull.name
	caption.tooltip_text=e.hull.name
	if e.hull.frames.is_empty(): page=0
	for i in tabs.size():
		tabs[i].disabled=i>0 and e.hull.frames.is_empty()
	tabs[page].button_pressed=true
	views[layer].button_pressed=true
	layers()
	# Не удаляем поле ввода внутри его сигнала.
	if not pending_sync:
		pending_sync=true
		_refresh.call_deferred()

func _refresh():
	pending_sync=false
	_rebuild()

func _sync_machines(model:Dictionary):
	stage.model.sync(stage.blocks,stage.cut,{},model.links)
	if pipe_tool and pipe_tool.saved==e.canonical and is_instance_valid(pipe_tool.apply):
		pipe_tool._preview()

func layers():
	if not stage or e.hull.is_empty(): return
	var shaped: bool=e.hull.has("lofted_shell")
	stage.visible_grid=false
	stage.grid.hide()
	stage.guides.visible=false
	stage.shell.visible=layer==0 and not e.hull.get("block_hull",false)
	stage.fittings.visible=stage.shell.visible
	stage.decks.visible=layer==0 or layer==3
	for i in e.hull.get("decks",[]).size():
		var surface=stage.decks.get_node_or_null("Deck%d"%i)
		var lid=stage.decks.get_node_or_null("DeckHatch%d"%i)
		var show_deck:bool=layer==0 or (layer==3 and e.hull.decks[i].edge_z[1]<e._depth()*0.5)
		if surface: surface.visible=show_deck
		if lid: lid.visible=show_deck
	stage.frame_profiles.visible=shaped and (layer!=0 or not e.hull.lofted_shell or stage.handles.toggle.button_pressed)
	for child in stage.frame_profiles.get_children():
		child.visible=layer!=1 if child==stage.frame_profiles.walls else layer!=3
	stage.spans.visible=layer in [0,2]
	stage.model.visible=true
	var model:Dictionary=b.data
	if curve_tool and curve_tool.saved==e.canonical and not curve_tool.preview_data.is_empty():
		model=curve_tool.preview_data
	if plant_tool and plant_tool.saved==e.canonical and not plant_tool.proposed.is_empty():
		model=plant_tool.command.data
		if plant_tool.isolate.button_pressed:
			stage.blocks=plant_tool.proposed
			for n in [stage.shell,stage.fittings,stage.decks,stage.frame_profiles,stage.spans,stage.handles]: n.hide()
			_sync_machines(model)
			return
	refit.visible=page==5 and not plant_edit and b.data.blocks.any(func(item):return item.kind in ["boiler","condenser","steamengine","pump","bunker"])
	if refit.visible and refit.button_pressed:
		stage.blocks=model.blocks.filter(func(item):return item.kind in ENGINE or item.name.begins_with("Фундамент ·"))
		for n in [stage.shell,stage.fittings,stage.decks,stage.frame_profiles,stage.spans,stage.handles]: n.hide()
		_sync_machines(model)
		return
	stage.blocks=model.blocks
	if layer in [1,3]:
		var deck_z:float=e._depth()*100
		stage.blocks=model.blocks.filter(func(item):return item.kind in STEEL if layer==1 else item.at[2]<deck_z)
		if layer==1 and series_tool is HatchFrame and series_tool.isolated():
			var level:float=series_tool.upper_level()*100.
			stage.blocks=stage.blocks.filter(func(item):return item.at[2]<level)
			stage.frame_profiles.hide()
	_sync_machines(model)
	stage.handles.visible=shaped and page==0 and not curve_edit

func show_layer(i: int):
	refit.set_pressed_no_signal(false)
	if plant_tool and is_instance_valid(plant_tool.isolate):
		plant_tool.isolate.set_pressed_no_signal(false)
	layer=i
	views[i].button_pressed=true
	layers()

func open_page(i: int):
	if tabs[i].disabled: return
	page=i
	pipe_edit=false
	plant_edit=false
	series_edit=false
	binding_edit=false
	curve_edit=false
	stern_edit=false
	bow_edit=false
	tabs[i].button_pressed=true
	stage.placement=Callable()
	stage.handles.toggle.button_pressed=false
	stage.handles.plating.button_pressed=false
	b.ids.clear()
	active_id=-1
	chosen=""
	selected_run=-2
	b.choose(6)
	_help()
	show_layer([0,1,2,2,0,3,0][page])
	_rebuild()
	scroller.scroll_vertical=0

func _rebuild():
	if not is_inside_tree() or e.hull.is_empty(): return
	if pipe_tool:
		if pipe_tool.saved!=e.canonical: pipe_edit=false
		pipe_tool=null
		layers()
	if plant_tool:
		var restore:bool=plant_tool.saved==e.canonical
		plant_tool.close(restore)
		plant_tool=null
		if not restore: plant_edit=false
		layers()
	if curve_tool:
		curve_tool.close()
		curve_tool=null
		layers()
		_help()
	binding_tool=null
	if series_tool is HatchFrame: series_tool.close()
	series_tool=null
	if form:
		inspector.remove_child(form)
		form.queue_free()
	fields.clear()
	wall_view=null
	stage.placement=Callable()
	highlight.mesh=null
	form=VBoxContainer.new()
	form.add_theme_constant_override("separation",7)
	inspector.add_child(form)
	manual_panel.visible=page==4
	if page==4:
		manual_panel.folded=false
	else:
		manual_panel.folded=true
	var h: Dictionary=e.hull
	if h.frames.is_empty():
		_note("Новый корпус   /   размеры в метрах",GOLD)
		_field("l","Длина",48.,1.,1000.)
		_field("w","Ширина",8.4,0.5,200.)
		_field("h","Высота борта",4.6,0.7,100.)
		_field("n","Сечений",17,3,128,1.)
		_note("Форштевень")
		bow_seed=_menu(Bow.NAMES,Callable())
		_note("Форма кормы")
		seed_style=_menu(["По исходным обводам"]+Stern.NAMES,Callable())
		_button(form,"Заложить киль",_seed,true)
		_button(form,"Начать с чертежа",func():e.start_blueprint.pressed.emit())
		return
	var a:float=h.frames[0].station
	var z:float=h.frames[-1].station
	var height:float=e._depth()
	var count:int=stage.frame_profiles.stations.size()
	_note("%.2f м    /    %d сеч.    /    %d рам"%[z-a,h.frames.size(),count if count else h.frames.size()])
	form.add_child(HSeparator.new())
	match page:
		0:
			if curve_edit and _can_curve():
				_note("ПРОДОЛЬНЫЕ ОБВОДЫ",GOLD)
				curve_tool=Lines.new()
				var view=stage.get_parent()
				view.add_child(curve_tool)
				view.move_child(curve_tool,1)
				curve_tool.setup(self)
				b.help.text="Ручки меняют изгиб   ·   Esc — отменить примерку   ·   Удерживайте «До» для сравнения"
				return
			if bow_edit and _can_bow():
				_note("НОС    /    золотом — новый контур",GOLD)
				bow_tool=Bow.new()
				bow_tool.setup(self)
				return
			if stern_edit and h.has("lofted_shell"):
				_note("КОРМА    /    золотом — новый контур",GOLD)
				stern_tool=Stern.new()
				if Stern.join(h.frames)>0:
					stern_tool.setup(self)
				else:
					stern_tool.free()
					_note("Добавьте опорное сечение между кормой и миделем.")
					_button(form,"К корпусу",_show_stern.bind(false))
				return
			_note("ОБВОДЫ",GOLD)
			_button(form,"Редактировать сечение",e._set_mode.bind(0),true)
			if h.has("lofted_shell"):
				if _can_curve(): _button(form,"Кривые Безье…",_show_lines.bind(true))
				var ends:=_line()
				var nose:=_button(ends,"Форма носа…",_show_bow.bind(true))
				nose.disabled=not _can_bow()
				nose.tooltip_text="Нужно четыре сечения и два носовых пролёта" if nose.disabled else "Форштевень, полнота и подъём палубы"
				_button(ends,"Форма кормы…",_show_stern.bind(true))
			var row:=_line()
			for i in [1,2]:
				_button(row,["","Вид сбоку","Полуширота"][i],e._set_mode.bind(i))
			if h.has("lofted_shell"):
				_button(form,"Выровнять станции",e.fair_frames.pressed.emit)
				_button(form,"Сгладить обводы",e.fair_hull.pressed.emit)
				_note("ОБШИВКА",GOLD)
				_button(form,e.plate_button.text,e.plate_button.pressed.emit)
				var colors:=_line()
				colors.add_child(_small("Цвет"))
				for k in 2:
					var pick:=ColorPickerButton.new()
					pick.edit_alpha=false
					pick.color=Color(h.get("shell_paint",["41464b","41464b"])[k])
					pick.custom_minimum_size.x=72
					pick.tooltip_text="Надводная часть" if k==0 else "Подводная часть"
					colors.add_child(pick)
					pick.popup_closed.connect(func():b.palette.color=pick.color;b._paint_hull(k))
				_note("Для правки отдельных листов включите «Листы» в окне модели.")
		1:
			if h.has("lofted_shell"):
				if series_edit:
					series_tool=HatchFrame.new() if opening else (LongRun.new() if longitudinal else BeamRun.new())
					series_tool.setup(self)
					return
				if binding_edit:
					binding_tool=Bindings.new()
					binding_tool.setup(self)
					return
				if active_id>=0 and BeamInspector.show_beam(self,active_id): return
				if active_id>=0 and LongRun.show_member(self,active_id): return
				_button(form,"Бимсы по рамам…",_show_beam_run.bind(true),true)
				_button(form,"Продольный набор…",_show_beam_run.bind(true,true),true)
				var cuts:=_line()
				_button(cuts,"Обрамить люк…",_show_beam_run.bind(true,false,true))
				_button(cuts,"Шахта…",_show_beam_run.bind(true,false,true,true))
				_button(form,"Привязки к корпусу…   ·   %d"%h.get("bindings",[]).size(),_show_bindings.bind(true))
				_runs(a,z)
			_catalogue(STEEL,height)
		2:
			_note("НАСТИЛ ПО ОБВОДАМ",GOLD)
			var decks: Array=h.get("decks",[])
			for i in decks.size():
				_button(form,"%s   ·   %.2f м"%[decks[i].name,decks[i].edge_z[1]],_deck.bind(i))
			var low:=snappedf(height*0.15,0.01)
			var bottom: Array=h.frames.filter(func(frame):return frame.section.any(func(p):return p.y<low-0.01))
			_field("a","От X",bottom.front().station if bottom.size()>1 else a)
			_field("b","До X",bottom.back().station if bottom.size()>1 else z)
			_field("level","Отметка Z",low,0.,height)
			_button(form,"Добавить второе дно",_add_deck.bind("Второе дно"),true)
			_button(form,"Добавить палубу",_add_deck.bind("Палуба"))
			_button(form,"Профиль, люки и отделка",_deck.bind(-1))
			_note("У оконечностей с подъёмом киля укоротите второе дно.")
		3:
			_walls(a,z,height)
		4:
			_field("level","Основание Z",height,0.).value_changed.connect(func(v):stage.plane=roundi(v*100.))
			stage.plane=roundi(height*100.)
			_note("Стойки можно поставить и в разделе «Набор» по номеру рамы.")
		5:
			if pipe_edit:
				if bilge_mode: pipe_tool=preload("res://scripts/bench/bilge_tool.gd").new()
				else: pipe_tool=preload("res://scripts/bench/pipe_tool.gd").new()
				pipe_tool.setup(self)
				return
			if plant_edit:
				plant_tool=Plant.new()
				plant_tool.setup(self)
				return
			_button(form,"Котельная и фундаменты…",_show_plant.bind(true),true)
			_button(form,"Паропроводы…",_show_pipes.bind(true))
			_button(form,"Осушение трюма…",_show_pipes.bind(true,true))
			_catalogue(ENGINE,_inner_height())
			_pipes()
		6:
			_catalogue(OUTFIT,height)

func _small(text: String) -> Label:
	var l:=Label.new()
	l.text=text
	return l

func _inner_height() -> float:
	var z:=0.
	for d in e.hull.get("decks",[]):
		if d.edge_z[1]<e._depth()*0.5: z=maxf(z,d.edge_z[1])
	return z

func _can_curve() -> bool:
	var h: Dictionary=e.hull
	return h.has("lofted_shell") and h.frames.size()>=3 and h.frames[0].section.size()==(11<<int(h.get("lofted_refinements",0)))

func _show_pipes(on:bool,bilge:=false):
	bilge_mode=bilge
	pipe_edit=on
	active_id=-1
	b.ids.clear()
	if on and not refit.button_pressed:
		refit.button_pressed=true
		refit.pressed.emit()
	_rebuild()
	scroller.scroll_vertical=0

func _show_plant(on:bool):
	plant_edit=on
	refit.set_pressed_no_signal(false)
	refit.visible=false
	active_id=-1
	b.ids.clear()
	_rebuild()
	scroller.scroll_vertical=0

func _show_beam_run(enabled:bool,along:=false,hatch:=false,shaft:=false):
	shaft_mode=shaft
	opening=hatch
	longitudinal=along
	series_edit=enabled
	if enabled: show_layer(1)
	else: e._status.text="Примерка закрыта. Набор не изменён."
	_rebuild()
	scroller.scroll_vertical=0

func _show_bindings(enabled:bool):
	binding_edit=enabled
	_rebuild()
	scroller.scroll_vertical=0

func _show_lines(enabled: bool):
	curve_edit=enabled
	stern_edit=false
	bow_edit=false
	if enabled:
		stage.handles.toggle.button_pressed=false
		stage.handles.plating.button_pressed=false
		stage.cancel_drag()
		show_layer(0)
	_rebuild()
	scroller.scroll_vertical=0

func _can_bow() -> bool:
	var h: Dictionary=e.hull
	return h.has("lofted_shell") and h.frames.size()>=4 \
		and h.frames[-1].section.size()==(11<<int(h.get("lofted_refinements",0))) \
		and h.frames[-1].station-h.frames[-3].station>=0.1

func _show_bow(enabled: bool):
	bow_edit=enabled
	stern_edit=false
	if enabled:
		var frames: Array=e.hull.frames
		var length: float=frames[-1].station-frames[-3].station
		stage.cancel_drag()
		stage.target=Vector3(frames[-1].station-length*0.37,e._depth()*0.55,0.)
		stage.yaw=0.6
		stage.pitch=0.44
		stage.extent=maxf(length*1.76,e._depth()*2.2)
		stage._camera()
	_rebuild()
	scroller.scroll_vertical=0

func _show_stern(enabled: bool):
	bow_edit=false
	stern_edit=enabled
	if enabled:
		var frames: Array=e.hull.frames
		var length: float=frames[Stern.join(frames)].station-frames[0].station
		stage.cancel_drag()
		stage.target=Vector3(frames[0].station+length*0.25,e._depth()*0.5,0)
		stage.yaw=-0.98
		stage.pitch=0.31
		stage.extent=maxf(length*1.6,e._depth()*3.)
		stage._camera()
	_rebuild()
	scroller.scroll_vertical=0

func _seed():
	var kind:=seed_style.selected-1
	var follow:=Bow.initial.bind(kind,bow_seed.selected) if kind>=0 or bow_seed.selected!=2 else Callable()
	e._edit_plan(Parts.seed(_v("l"),_v("w"),_v("h"),int(_v("n"))),follow)
	if not e.hull.frames.is_empty():
		e._set_mode(4)
		open_page(1)

func _deck(index: int):
	e._set_mode(1)
	e.deck_panel.visible=true
	e._view.deck_tools=true
	if index>=0: e.deck_panel._pick(index)

func _add_deck(title: String):
	e._edit_plan(Parts.deck(e.hull.get("decks",[]).size(),title,_v("a"),_v("b"),_v("level"),title=="Палуба"))

func _runs(a: float,z: float):
	_note("СЕРИИ ШПАНГОУТОВ",GOLD)
	var entries:=["Новая серия"]
	var runs:Array=e.hull.get("rib_runs",[])
	if selected_run==-2 and not runs.is_empty(): selected_run=runs.size()/2
	for run in runs: entries.append("%.2f … %.2f м   /   шаг %.2f"%run)
	if selected_run<0 or selected_run>=runs.size(): selected_run=-1
	_menu(entries,_run_select,selected_run+1)
	var values:Array=runs[selected_run] if selected_run>=0 else [a,z,0.75]
	_field("from","Начало X",values[0])
	_field("to","Конец X",values[1])
	_field("pitch","Шпация",values[2],0.05)
	_button(form,"Изменить серию" if selected_run>=0 else "Установить серию",_runs_apply.bind(false),true)
	if selected_run>=0: _button(form,"Снять серию",_runs_apply.bind(true))
	_button(form,e.stringer_button.text,e.stringer_button.pressed.emit)
	_note("Для одной рамы задайте одинаковые начало и конец.")
	if selected_run>=0: _highlight_range(values[0],values[1])

func _highlight_range(first:float,last:float):
	var pts:=PackedVector3Array()
	for line in stage.frame_profiles.lines:
		if line[0][0]>=first-1e-6 and line[0][0]<=last+1e-6:
			for v in line: pts.append(Vector3(v[0],v[2],-v[1]))
	stage._lines(highlight,pts,GOLD,true)

func _run_select(i: int):
	selected_run=i-1
	_rebuild()

func _runs_apply(remove: bool):
	var runs:Array=e.hull.get("rib_runs",[]).duplicate(true)
	if selected_run>=0: runs.remove_at(selected_run)
	var run:=[_v("from"),_v("to"),_v("pitch")]
	if not remove: runs.append(run)
	runs.sort_custom(func(x,y):return x[0]<y[0])
	var previous:String=e.canonical
	e._edit_plan({"kind":"yard_layout","runs":runs})
	if previous!=e.canonical: selected_run=-1 if remove else runs.find(run)

func _frame_binding(key: String):
	var stations: Array=stage.frame_profiles.stations
	if stations.is_empty(): return
	var entries:=["Привязать X к раме…"]
	for i in stations.size(): entries.append("№ %d     X = %.3f м"%[i+1,stations[i]])
	_menu(entries,func(i):
		if i>0:
			fields[key].value=stations[i-1]
			_highlight_range(stations[i-1],stations[i-1])
		else: highlight.mesh=null)

func _walls(a: float,z: float,height: float):
	var entries := ["＋  Новая переборка"]
	var indices := [-1]
	var parts: Array = e.hull.get("parts",[])
	for i in parts.size():
		var p: Dictionary = parts[i]
		if p.kind!="wall": continue
		indices.append(i)
		entries.append("Стена %d   ·   "%[i+1]+("X %.2f м"%p.a[0] if p.a[0]==p.b[0] else "Y %.2f м"%p.a[1]))
	if not indices.has(wall_index):
		wall_index = -1
	fields.walls = _menu(entries,func(i):
		wall_index = indices[i]
		_refresh.call_deferred()
		scroller.scroll_vertical=0,indices.find(wall_index))
	if wall_index>=0:
		var w: Dictionary = parts[wall_index]
		if w.material=="steel":
			_note("ОПОРЫ ПЕРЕБОРКИ",GOLD)
			wall_view = WallSupport.new()
			form.add_child(wall_view)
			wall_view.setup(self,wall_index)
		else:
			_note("Расчёт прогиба доступен для стальных стен.")
		_button(form,"План помещений и проёмы",e._set_mode.bind(3))
		_button(form,"Снять стену",func():
			var index := wall_index
			wall_index = -1
			e._edit_plan({"kind":"erase","index":index}))
		return
	_note("СТЕНА ПО ОБВОДАМ",GOLD)
	var half:=0.
	for frame in e.hull.frames:
		for p in frame.section: half=maxf(half,absf(p.x))
	half=ceilf(half*100.)/100.
	var axis:=_menu(["Поперечная","Продольная"],Callable())
	_field("pos","Положение X",0.,-1500.,1500.,0.001)
	var binding:Control=null
	if not stage.frame_profiles.stations.is_empty():
		_frame_binding("pos")
		binding=form.get_child(-1)
	_field("a","От Y",-half)
	_field("b","До Y",half)
	_field("bottom","Низ Z",0.,0.)
	_field("top","Верх Z",height,0.)
	axis.item_selected.connect(func(i):
		for k in ["pos","a","b"]:
			var row=fields[k].get_parent()
			var text:String={"pos":"Положение ","a":"От ","b":"До "}[k]
			row.get_child(0).text=text+("XY"[i] if k=="pos" else "YX"[i])
		fields.a.value=a if i else -half
		fields.b.value=z if i else half
		fields.pos.value=0.
		highlight.mesh=null
		if binding: binding.visible=i==0)
	var material:=_menu(["Сталь","Дерево","Алюминий"],Callable())
	var gauge := _field("wall_mm","Лист",4.,2.,40.,0.5)
	gauge.suffix = "мм"
	material.item_selected.connect(func(i): gauge.get_parent().visible = i==0)
	_button(form,"Установить стену",func():
		if (axis.selected==0 and (_v("pos")<a or _v("pos")>z)) or (axis.selected==1 and absf(_v("pos"))>=half) or _v("bottom")>=height:
			e._status.text="Стена должна пересекать корпус."
			return
		if _v("top")<=_v("bottom") or _v("b")<=_v("a"):
			e._status.text="Проверьте границы стены."
			return
		var cmd := Parts.wall(axis.selected==0,_v("pos"),_v("a"),_v("b"),_v("bottom"),_v("top"),b.STOCK[material.selected])
		if material.selected==0:
			cmd.part.gauge_mm = gauge.value
		wall_index = parts.size()
		e._edit_plan(cmd)
		if e.hull.get("parts",[]).size()==parts.size(): wall_index = -1,true)
	_button(form,"План помещений и проёмы",e._set_mode.bind(3))

func _catalogue(kinds: Array,level: float):
	_note("МОНТАЖ   /   МЕТРЫ",GOLD)
	var items:=["Новая деталь"]
	var ids:=[-1]
	for part in b.data.blocks:
		if part.get("decor_profile",part.kind) in kinds:
			ids.append(int(part.id))
			items.append("№ %d    %s"%[part.id,part.name])
	if not ids.has(active_id): active_id=-1
	_menu(items,func(i):_inspect(ids[i]),ids.find(active_id))
	var old:Dictionary=b._find(active_id)
	if active_id>=0 and e.hull.get("bindings",[]).any(func(link):return link.get("id",-1)==active_id):
		_note("Размеры зависят от обводов или палубы. Снять связь можно в «Привязках к корпусу».",GOLD)
	if not old.is_empty(): chosen=old.get("decor_profile",old.kind)
	if not kinds.has(chosen): chosen=kinds[0]
	var pick:=_menu(kinds.map(func(k):return Parts.TYPES[k][0]),func(i):
		chosen=kinds[i]
		var spec:Array=Parts.TYPES[chosen]
		for k in 3: fields["xyz"[k]].value=spec[k+1]
		if chosen=="beam": fields.Z.value=level-spec[3]
		if fields.has("stock"):
			fields.stock.disabled=chosen in ["bunker","stack","uptake"]
			if fields.stock.disabled: fields.stock.select(0)
		_drive_fields(),kinds.find(chosen))
	pick.disabled=active_id>=0
	var spec:Array=Parts.TYPES[chosen]
	_field("X","Центр X",0. if old.is_empty() else (old.at[0]+old.size[0]*0.5)*0.01,-1500.,1500.,0.005)
	_frame_binding("X")
	_field("Y","Центр Y",0. if old.is_empty() else (old.at[1]+old.size[1]*0.5)*0.01,-1500.,1500.,0.005)
	_field("Z","Основание Z",level if old.is_empty() else old.at[2]*0.01)
	_button(form,"Указать место в 3D",_aim)
	if not stage.frame_profiles.stations.is_empty():
		snap_toggle=CheckButton.new()
		snap_toggle.text="К ближайшей раме"
		snap_toggle.button_pressed=page==1
		form.add_child(snap_toggle)
	for k in 3:
		_field("xyz"[k],["Длина","Ширина","Высота"][k],spec[k+1] if old.is_empty() else old.size[k]*0.01,0.01)
	if page==5:
		_field("coal","Уголь",old.get("coal_pct",75),0.,100.,1.).suffix="%"
	_drive_fields()
	if page==1:
		_button(form,"Бимс по ширине рамы",_fit_beam)
	var mat:=_menu(["Сталь","Дерево","Алюминий"],Callable(),b.STOCK.find(old.get("material","steel")))
	if page==5:
		fields.stock=mat
		mat.disabled=chosen in ["bunker","stack","uptake"]
	_button(form,"Применить" if active_id>=0 else "Установить",_put.bind(mat),true)
	if active_id>=0:
		var row:=_line()
		_button(row,"К детали",func():b._fit_boxes([old]))
		_button(row,"Удалить",func():
			b.ids=[active_id]
			b.erase()
			active_id=-1)
		_button(form,"Новая деталь",_inspect.bind(-1))
		if page==1 and not b.report.text.is_empty() and b.report.visible: _note(b.report.text)
	if page==5:
		_note("Для хода соедините котёл и конденсатор с машиной по пару, их же с насосом по воде. Машину соедините с валом.")

func _drive_fields():
	if fields.has("coal"): fields.coal.get_parent().visible=chosen=="bunker"
	fields.x.get_parent().visible=chosen not in ["propeller","uptake","stack"]
	fields.z.get_parent().visible=chosen not in ["shaft","propeller"]
	fields.y.get_parent().get_child(0).text="Диаметр" if chosen in ["propeller","shaft","uptake","stack"] else "Ширина"

func _fit_beam():
	var x:=_v("X")
	var z:=_v("Z")
	var lo:=-INF
	var hi:=INF
	for h in [z,z+_v("z")]:
		var left:=INF
		var right:=-INF
		for line in stage.frame_profiles.lines:
			if absf(line[0][0]-x)>0.005: continue
			var p:Array=line[0]
			var q:Array=line[1]
			if p[2]==q[2] or h<minf(p[2],q[2]) or h>maxf(p[2],q[2]): continue
			var y:=lerpf(p[1],q[1],(h-p[2])/(q[2]-p[2]))
			right=maxf(right,y)
			left=minf(left,y)
		lo=maxf(lo,left)
		hi=minf(hi,right)
	if chosen!="beam" or hi<=lo:
		e._status.text="Выберите бимс, привяжите его к раме и задайте высоту внутри корпуса."
		return
	fields.Y.value=(hi+lo)/2.
	fields.y.value=floorf((hi-lo)*100.)/100.

func _aim():
	stage.handles.toggle.button_pressed=false
	stage.handles.plating.button_pressed=false
	e._status.text="Щёлкните в модели на плоскости Z = %.2f м. Esc — выход."%_v("Z")
	stage.placement=func(pixel):
		var hit=stage._point(pixel,2,_v("Z")*100.)
		if hit==null: return
		var x:float=hit.x*0.01
		if is_instance_valid(snap_toggle) and snap_toggle.button_pressed and not stage.frame_profiles.stations.is_empty():
			var best:=INF
			for station in stage.frame_profiles.stations:
				var dist:=absf(station-hit.x*0.01)
				if dist<best:
					best=dist
					x=station
			_highlight_range(x,x)
		fields.X.value=x
		fields.Y.value=hit.y*0.01
		stage.placement=Callable()
		e._status.text="Координаты перенесены. Нажмите «Установить» или «Применить»."

func _input(event):
	if pipe_edit and b.is_visible_in_tree() and event is InputEventKey and event.pressed and event.keycode==KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		_show_pipes(false)
		return
	if plant_edit and b.is_visible_in_tree() and event is InputEventKey and event.pressed and event.keycode==KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		_show_plant(false)
		return
	if series_edit and b.is_visible_in_tree() and event is InputEventKey and event.pressed and event.keycode==KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		_show_beam_run(false)
		return
	if binding_edit and b.is_visible_in_tree() and event is InputEventKey and event.pressed and event.keycode==KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		_show_bindings(false)
		return
	if curve_edit and b.is_visible_in_tree() and event is InputEventKey and event.pressed and event.keycode==KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		_show_lines(false)
		return
	if stage and stage.placement.is_valid() and event is InputEventKey and event.pressed and event.keycode==KEY_ESCAPE:
		stage.placement=Callable()
		e._status.text="Установка отменена."

func _put(mat: OptionButton):
	var d:Dictionary=b.data.duplicate(true)
	var id:=active_id
	if id<0:
		id=1
		for part in d.blocks: id=maxi(id,int(part.id)+1)
	var item:=Parts.item(id,chosen,_v("X"),_v("Y"),_v("Z"),[_v("x"),_v("y"),_v("z")],b.STOCK[mat.selected])
	if chosen=="bunker": item.coal_pct=int(_v("coal"))
	if chosen in ["uptake","stack"]:
		item.size[0]=item.size[1]
		item.at[0]=roundi(100.*_v("X")-0.5*item.size[0])
	if active_id<0: d.blocks.append(item)
	else:
		for part in d.blocks:
			if int(part.id)==active_id:
				part.at=item.at
				part.size=item.size
				part.material=item.material
				if chosen=="bunker": part.coal_pct=item.coal_pct
				if item.has("drive"):
					part.drive.diameter_cm=item.drive.diameter_cm
					part.drive.length_cm=item.drive.length_cm
	b._commit(d)
	if not b._find(id).is_empty(): _inspect(id)

func _pick(_mouse,hit,_shift):
	if pipe_edit or plant_edit or series_edit or curve_edit or b.mode!=6 or hit.id<0: return
	if binding_edit and binding_tool:
		binding_tool.focus_member(int(hit.id))
		return
	var item:Dictionary=b._find(hit.id)
	if item.is_empty(): return
	var kind=item.get("decor_profile",item.kind)
	var i:=1 if kind in STEEL else (5 if kind in ENGINE else 6)
	if i==6 and kind not in OUTFIT: return
	if page!=i:
		var before:=layer
		open_page(i)
		show_layer(before)
	_inspect(int(hit.id))

func _inspect(id: int):
	active_id=id
	b.ids=[] if id<0 else [id]
	b._update()
	_rebuild()
	if stage.model.beams.has(str(id)) or fields.has("rail_width"): scroller.scroll_vertical=0

func _pipes():
	var items:=[]
	var ids:=[]
	for part in b.data.blocks:
		if part.kind in PIPE_PARTS:
			ids.append(int(part.id))
			items.append("№ %d    %s"%[part.id,part.name])
	if ids.size()<2: return
	_note("СВЯЗИ МЕХАНИЗМОВ",GOLD)
	var left:=_menu(items,Callable())
	var right:=_menu(items,Callable(),1)
	var mode:=_menu(["Пар","Вода","Вал"],Callable())
	_button(form,"Соединить / разъединить",func():
		if left.selected==right.selected: return
		var d:Dictionary=b.data.duplicate(true)
		var link:={"a":ids[left.selected],"b":ids[right.selected],"channel":["steam","fluid","torque"][mode.selected]}
		for existing in d.links:
			if existing.channel==link.channel and existing.a in [link.a,link.b] and existing.b in [link.a,link.b]:
				d.links.erase(existing)
				b._commit(d)
				return
		d.links.append(link)
		b._commit(d))
	for link in b.data.links:
		if link.channel in ["steam","fluid","torque"]:
			_note("№ %d    —    %s    —    № %d"%[link.a,{"steam":"Пар","fluid":"Вода","torque":"Вал"}[link.channel],link.b])
