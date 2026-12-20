extends CanvasLayer
## Раскладка интерфейса — пользовательская настройка, не часть рейса или replay.
const SETTINGS := "user://voyage_panels.cfg"
const EDGE := 14.0
const HEADER := 30.0
const CLEAN := 100
const RESET := 101
var settings_path := SETTINGS
var entries: Dictionary = {}
var clean := false
var toolbar := MenuButton.new()
var _spec := ConfigFile.new()
var _drag := ""
var _grab := Vector2.ZERO
var _ready_to_show := false
var _deck := false
var _layout_pending := false


func setup() -> void:
	layer=4
	name="VoyagePanels"
	toolbar.text="Панели · H"
	toolbar.name="PanelMenu"
	toolbar.focus_mode=Control.FOCUS_NONE
	toolbar.tooltip_text="Показать, скрыть или сбросить панели. H — чистый вид."
	toolbar.add_theme_stylebox_override("normal",_bar_style())
	toolbar.add_theme_color_override("font_color",Color("#d4e6ed"))
	add_child(toolbar)
	toolbar.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	toolbar.offset_left=-130.0
	toolbar.offset_right=-EDGE
	toolbar.offset_top=EDGE
	toolbar.offset_bottom=EDGE+29.0
	toolbar.get_popup().about_to_popup.connect(_menu)
	toolbar.get_popup().id_pressed.connect(_menu_action)
	get_viewport().size_changed.connect(queue_layout)
	_load()


func register(key: String, caption: String, panel: PanelContainer, width: float, body_height := 0.0, body_cap := 1.0) -> void:
	var frame := VBoxContainer.new()
	frame.name="Float"+key.capitalize()
	frame.add_theme_constant_override("separation",1)
	frame.mouse_filter=Control.MOUSE_FILTER_IGNORE
	add_child(frame)
	var bar := PanelContainer.new()
	bar.custom_minimum_size.y=HEADER
	bar.add_theme_stylebox_override("panel",_bar_style())
	frame.add_child(bar)
	var row := HBoxContainer.new()
	bar.add_child(row)
	var title := Label.new()
	title.text="≡  "+caption
	title.add_theme_font_size_override("font_size",13)
	title.add_theme_color_override("font_color",Color("#b7dae8"))
	title.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	title.mouse_filter=Control.MOUSE_FILTER_STOP
	title.mouse_default_cursor_shape=Control.CURSOR_MOVE
	title.tooltip_text="Перетащи заголовок мышью"
	title.gui_input.connect(_title_input.bind(key))
	row.add_child(title)
	var fold := Button.new()
	fold.text="−"
	fold.name="Collapse"
	fold.focus_mode=Control.FOCUS_NONE
	fold.custom_minimum_size.x=29.0
	fold.pressed.connect(toggle_fold.bind(key))
	row.add_child(fold)
	var body := ScrollContainer.new()
	body.name="PanelBody"
	body.horizontal_scroll_mode=ScrollContainer.SCROLL_MODE_AUTO
	body.vertical_scroll_mode=ScrollContainer.SCROLL_MODE_AUTO
	body.follow_focus=true
	frame.add_child(body)
	panel.reparent(body,false)
	panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
	panel.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	panel.size_flags_vertical=Control.SIZE_EXPAND_FILL
	entries[key]={
		"frame":frame,"bar":bar,"body":body,"panel":panel,"title":title,"fold":fold,"caption":caption,
		"width":width,"body_height":body_height,"body_cap":body_cap,"folded":false,"hidden":false,"placed":false,"relative":Vector2.ZERO,
	}
	panel.minimum_size_changed.connect(queue_layout)
	panel.visibility_changed.connect(_source_visibility.bind(key))
	_restore_entry(key)
	queue_layout()


func _bar_style() -> StyleBoxFlat:
	var style:=StyleBoxFlat.new()
	style.bg_color=Color("#142d40f7")
	style.border_color=Color("#588094")
	style.set_border_width_all(1)
	style.set_corner_radius_all(5)
	style.content_margin_left=8.0
	style.content_margin_right=3.0
	return style


func _load() -> void:
	_spec=ConfigFile.new()
	_spec.load(settings_path)


func load_settings() -> void:
	_load()
	for key: String in entries:
		_restore_entry(key)
	queue_layout()


func _restore_entry(key: String) -> void:
	var e: Dictionary=entries[key]
	e.folded=_spec.get_value(key,"folded",false)==true
	e.hidden=_spec.get_value(key,"hidden",false)==true
	var stored: Variant=_spec.get_value(key,"position",Vector2(INF,INF))
	e.placed=stored is Vector2 and stored.is_finite()
	e.relative=stored.clamp(Vector2.ZERO,Vector2.ONE) if e.placed else Vector2.ZERO


func _store() -> void:
	for key: String in entries:
		var e: Dictionary=entries[key]
		_spec.set_value(key,"folded",e.folded)
		_spec.set_value(key,"hidden",e.hidden)
		_spec.set_value(key,"position",e.relative if e.placed else null)
	_spec.save(settings_path)


func _source_visibility(_key: String) -> void:
	queue_layout()


func sync(active: bool, on_deck: bool) -> void:
	if active==_ready_to_show and on_deck==_deck:
		return
	_ready_to_show=active
	_deck=on_deck
	_refresh_visibility()
	queue_layout()


func toggle_clean() -> void:
	clean=not clean
	_refresh_visibility()
	queue_layout()


func toggle_fold(key: String) -> void:
	var e: Dictionary=entries[key]
	e.folded=not e.folded
	_store()
	_refresh_visibility()
	queue_layout()


func toggle_hidden(key: String) -> void:
	var e: Dictionary=entries[key]
	e.hidden=not e.hidden
	if not e.hidden:
		e.frame.move_to_front()
		toolbar.move_to_front()
	_store()
	_refresh_visibility()
	queue_layout()


func restore_all() -> void:
	for key: String in entries:
		var e: Dictionary=entries[key]
		e.placed=false
		e.hidden=false
		e.folded=false
		e.relative=Vector2.ZERO
	clean=false
	_store()
	_refresh_visibility()
	queue_layout()


func _refresh_visibility() -> void:
	var visible_now:=_ready_to_show and not clean
	toolbar.visible=visible_now and not _deck
	for key: String in entries:
		var e: Dictionary=entries[key]
		var permitted:=not _deck or key=="helm"
		e.frame.visible=visible_now and permitted and not e.hidden and e.panel.visible
		e.body.visible=not e.folded
		e.fold.text="+" if e.folded else "−"
		e.fold.tooltip_text="Развернуть панель" if e.folded else "Свернуть до заголовка"
		e.title.mouse_filter=Control.MOUSE_FILTER_IGNORE if _deck else Control.MOUSE_FILTER_STOP
		e.fold.disabled=_deck
	if not visible_now and not _drag.is_empty():
		_finish_drag()


func queue_layout() -> void:
	if not is_inside_tree() or _layout_pending:
		return
	_layout_pending=true
	_layout.call_deferred()


func _viewport_size() -> Vector2:
	var viewport:=get_viewport()
	return viewport.get_visible_rect().size if viewport else Vector2.ZERO


func _travel(size_m: Vector2, height: float) -> Vector2:
	return (_viewport_size()-Vector2(size_m.x,height)-Vector2.ONE*EDGE*2.0).max(Vector2.ZERO)


func _layout() -> void:
	_layout_pending=false
	if not is_inside_tree():
		return
	_refresh_visibility()
	var screen:=_viewport_size()
	for key: String in entries:
		var e: Dictionary=entries[key]
		var panel: Control=e.panel
		var frame: Control=e.frame
		var natural:=panel.get_combined_minimum_size()
		var width:=minf(maxf(float(e.width),natural.x),maxf(180.0,screen.x-EDGE*2.0))
		var bar_height: float=e.bar.get_combined_minimum_size().y
		var limit:=maxf(40.0,minf(screen.y*float(e.body_cap),screen.y-EDGE*2.0-bar_height-1.0))
		var height:=minf(natural.y+3.0,limit)
		if float(e.body_height)>0.0:
			height=minf(limit,maxf(natural.y+3.0,screen.y*float(e.body_height)))
		e.body.custom_minimum_size=Vector2(width,height)
		var full_height:=bar_height+height+1.0
		var shown_height:=bar_height if e.folded else full_height
		frame.size=Vector2(width,shown_height)
		var travel:=_travel(frame.size,shown_height)
		var default_pos:=Vector2.ZERO
		match key:
			"voyage":
				default_pos=Vector2(minf(380.0,travel.x),0.0)
			"helm":
				default_pos=travel
			"strength":
				default_pos=Vector2(0.0,minf(342.0,travel.y))
			"damage":
				default_pos=Vector2(travel.x,minf(37.0,travel.y))
		var available: Vector2=(screen-Vector2.ONE*EDGE*2.0).max(Vector2.ZERO)
		var place: Vector2=(available*e.relative).clamp(Vector2.ZERO,travel) if e.placed else default_pos
		if _drag!=key:
			frame.position=Vector2.ONE*EDGE+place


func _menu() -> void:
	var popup:=toolbar.get_popup()
	popup.clear()
	var i:=0
	for key: String in entries:
		var e: Dictionary=entries[key]
		popup.add_check_item(e.caption,i)
		popup.set_item_checked(i,not e.hidden)
		i+=1
	popup.add_separator()
	popup.add_item("Скрыть все · H",CLEAN)
	popup.add_item("Сбросить раскладку",RESET)


func _menu_action(id: int) -> void:
	match id:
		CLEAN: toggle_clean()
		RESET: restore_all()
		_:
			if id>=0 and id<entries.size():
				toggle_hidden(entries.keys()[id])


func _title_input(event: InputEvent, key: String) -> void:
	if _deck or not event is InputEventMouseButton or event.button_index!=MOUSE_BUTTON_LEFT or not event.pressed:
		return
	var e: Dictionary=entries[key]
	e.frame.move_to_front()
	toolbar.move_to_front()
	_drag=key
	_grab=event.global_position-e.frame.position
	e.title.accept_event()


func _input(event: InputEvent) -> void:
	if _drag.is_empty():
		return
	if event is InputEventMouseMotion:
		var e: Dictionary=entries[_drag]
		var room:=_travel(e.frame.size,e.frame.size.y)
		var edge:=Vector2.ONE*EDGE
		e.frame.position=(event.position-_grab).clamp(edge,edge+room)
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton and event.button_index==MOUSE_BUTTON_LEFT and not event.pressed:
		_finish_drag()
		get_viewport().set_input_as_handled()


func _finish_drag() -> void:
	var e: Dictionary=entries[_drag]
	var room:=(_viewport_size()-Vector2.ONE*EDGE*2.0).max(Vector2.ONE)
	e.relative=((e.frame.position-Vector2.ONE*EDGE)/room).clamp(Vector2.ZERO,Vector2.ONE)
	e.placed=true
	_drag=""
	_store()
	queue_layout()


func _notification(what: int) -> void:
	if what==NOTIFICATION_APPLICATION_FOCUS_OUT and not _drag.is_empty():
		_finish_drag()
