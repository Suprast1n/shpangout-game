extends Control
const Units := preload("res://scripts/bench/length_units.gd")
const LengthInput := preload("res://scripts/bench/length_input.gd")
## ПАКЕТ 011 (Фаза 3): редактор корпусов v1 + панель жизнеспособности.
##
## Принцип (AGENTS.md): GDScript не считает физику и не сериализует f64 —
## правки уходят в ядро (`edit_blueprint`), обратно приходит канонический JSON
## (`Hull::to_json`, побитовая точность). Рабочая копия `hull` — разбор канона
## для рисования; `canonical` всегда синхронен с ней. Панель жизнеспособности
## читает DTO `design_hydro_report` (конвенция CLI: 0.35·ρ·V, KG = D/2, трапеции),
## debounce 100 мс; undo/redo — снимки канонического JSON.

const ProjectFileDialog := preload("res://scripts/project_file_dialog.gd")
const BlueprintUnderlay := preload("res://scripts/section_underlay.gd")
const ViewScript := preload("res://scripts/blueprint_view.gd")
var deck_panel := preload("res://scripts/deck_editor.gd").new()
var deck_button := Button.new()
const StormComparison := preload("res://scripts/storm_comparison.gd")
var storm_reference := {}
var storm_window: StormComparison
var bench := preload("res://scripts/bench/workbench.gd").new()
var underlay := BlueprintUnderlay.new()
var profile_underlay := BlueprintUnderlay.new()
var station_pick := CheckButton.new()
var underlay_toggle := Button.new()
var section_tools := HBoxContainer.new()
var start_blueprint := Button.new()
var trace_toggle := CheckButton.new()
var trace_row := HFlowContainer.new()
var trace_x := SpinBox.new()
var trace_pitch := SpinBox.new()
var trace_commit := Button.new()
var trace_remove := Button.new()
var trace_count := Label.new()
var frame_row: Control
var symmetry_toggle: CheckButton
var neighbors := CheckButton.new()
var fit_section := Button.new()
var drag_before := ""
var liner_point_drag := false
var view_choice := OptionButton.new()
var plate_button := Button.new()
var shape_view_button := Button.new()
var stringer_button := Button.new()
var fair_frames := Button.new()
var fair_hull := Button.new()
var refine_points := Button.new()
const LINER_LESSON := "Учебный лайнер с чертежом"
const LEGACY_LINER_LESSON := "Лайнер · по чертежу"
const LINER_SECTION := 48
var liner_guide := preload("res://scripts/liner_lesson.gd").new()
const SEAM_SAMPLE := "Клёпка · два трюма"
const LOCK_SAMPLE := "Подпор воды · закрытый трюм"
const STORAGE_SAMPLE := "Смятие днища · два трюма"
const RIB_SAMPLE := "Излом шпангоута · днище"
const RIVET_SAMPLE := "Клёпка · проба шва"
const MAIN_SAMPLE := "Ладога · осушительная магистраль"
const BILGE_SAMPLE := "Ладога · осушение"
const STEAM_SAMPLE := "Ладога · паровая проба"
const SAMPLE := "Ладога · 48 м"
var yard := preload("res://scripts/bench/yard.gd").new()
const BUILDS := {SEAM_SAMPLE:"rivet_seam",LOCK_SAMPLE:"rivet_seam",STORAGE_SAMPLE:"rivet_seam",RIB_SAMPLE:"rivet_seam",RIVET_SAMPLE:"rivet_seam",STEAM_SAMPLE:"steam_trial",BILGE_SAMPLE:"bilge_trial",MAIN_SAMPLE:"bilge_main",SAMPLE:"ladoga","Грузовой пароход · 136 м":"cargo_steamer","Север · 3D":"sever", "Килевой катер · проба":"shaped_demo", "Палубы · проба":"deck_demo", "Пустой стапель":"empty", "Понтон · набор":"framing", "Три отсека":"cascade", "Понтон · 36,24 м":"cascade_long", "Бортовые коридоры":"corridors", LINER_LESSON:"liner_lesson"}
var plan := preload("res://scripts/interior_plan.gd").new()
var hull_controls: Array[Control] = []
const UNDO_CAP := 100

var ship = null                    ## ShipSim: статические отчёты + «Проба» (вне дерева)
var hull: Dictionary = {}          ## разобранный канонический JSON (для рисования)
var canonical: String = ""         ## канонический JSON (Hull::to_json) текущего состояния
var project_path := ""
var undo_stack: Array = []
var redo_stack: Array = []
var selected_frame: int = 0
const SNAP_STEPS := [0.01, 0.1, 0.25, 0.5, 1.0]
const INCH_STEPS := [Units.INCH/4,Units.INCH,Units.INCH*3,Units.INCH*6,Units.FOOT]
var available_snaps: Array = []
var snap_step: float = 0.25
var snap_menu := OptionButton.new()
var symmetry: bool = true
var design: Dictionary = {}        ## последний design_hydro_report

var _view: Control = null
var _status: Label = null
var _probe_label: Label = null
var _refresh_timer: Timer = null
var _metrics: Dictionary = {}      ## имя -> {label, bar}
var _warnings_box: VBoxContainer = null
var _frame_spin: SpinBox = null
var _station_spin: SpinBox = null
var _plate_spin: SpinBox = null
var _weld_spin: SpinBox = null
var _preset_menu: OptionButton = null

const LEVEL_COLORS := {
	"green": Color("#2E7D32"), "yellow": Color("#F9A825"), "orange": Color("#EF6C00"),
	"red": Color("#C62828"), "info": Color("#1565C0"),
}


func _ready() -> void:
	ship = ClassDB.instantiate("ShipSim")
	theme = Theme.new()
	theme.default_font_size=14
	var bg := ColorRect.new()
	bg.color=Color("0c1724")
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	bg.mouse_filter=Control.MOUSE_FILTER_IGNORE
	add_child(bg)
	for state in ["normal","hover","pressed","disabled","hover_pressed"]:
		var panel := StyleBoxFlat.new()
		panel.bg_color=Color({"normal":"203449","hover":"32516b","pressed":"18685f","disabled":"182537","hover_pressed":"20766c"}[state])
		panel.set_corner_radius_all(5)
		panel.set_content_margin_all(7)
		theme.set_stylebox(state,"Button",panel)
	Units.load_preference()
	_build_ui()
	if ship == null:
		_status.text = "GDExtension не загружен: редактор недоступен (соберите shipyard-gdext)"
		return
	_refresh_timer = Timer.new()
	_refresh_timer.wait_time = 0.1   # debounce 100 мс (критерий Фазы 3)
	_refresh_timer.one_shot = true
	_refresh_timer.timeout.connect(refresh_panel)
	add_child(_refresh_timer)
	for title in [SAMPLE,"Пустой стапель"]:
		_preset_menu.add_item(title)
	if TrialSession.new_project:
		TrialSession.new_project = false
		load_preset("Пустой стапель")
	elif TrialSession.blueprint.is_empty():
		load_preset(SAMPLE)
	else:
		if load_json(TrialSession.blueprint):
			project_path=TrialSession.project_path
			if StormComparison.valid_reference(TrialSession.storm_reference):
				storm_reference=TrialSession.storm_reference.duplicate(true)
		TrialSession.storm_reference.clear()
		if not project_path.is_empty():
			preload("res://scripts/menu_hull_card.gd").remember(hull)
		if not TrialSession.section_image.is_empty():
			underlay.restore(TrialSession.section_image)
		if not TrialSession.profile_image.is_empty():
			profile_underlay.restore(TrialSession.profile_image)
	_set_mode(4)


func _exit_tree() -> void:
	if ship != null:
		ship.free()
		ship = null


# ---------------- UI ----------------

func _build_ui() -> void:
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 8)
	add_child(margin)
	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 6)
	margin.add_child(root)

	var bar := HFlowContainer.new()
	bar.name="EditorBar"
	bar.add_theme_constant_override("h_separation", 4)
	root.add_child(bar)
	var brand := _lbl("  Ш П А Н Г О У Т    /    ВЕРФЬ   ")
	brand.add_theme_color_override("font_color",Color("edc385"))
	brand.add_theme_font_size_override("font_size",14)
	bar.add_child(brand)
	var menu_b := Button.new()
	menu_b.text = "Меню"
	menu_b.pressed.connect(_confirm_main_menu)
	bar.add_child(menu_b)
	_preset_menu = OptionButton.new()
	_preset_menu.item_selected.connect(func(i: int): load_preset(_preset_menu.get_item_text(i)))
	bar.add_child(_preset_menu)
	_preset_menu.hide()
	var fresh:=MenuButton.new()
	fresh.text="Создать  ▾"
	var samples := ["Пустой стапель", SAMPLE, STEAM_SAMPLE, BILGE_SAMPLE, MAIN_SAMPLE, RIVET_SAMPLE, RIB_SAMPLE, STORAGE_SAMPLE, LOCK_SAMPLE, SEAM_SAMPLE]
	for title in samples:
		fresh.get_popup().add_item(title)
	fresh.get_popup().id_pressed.connect(func(i): _replace_project(samples[i]))
	bar.add_child(fresh)
	bar.add_child(VSeparator.new())
	for m in ["Сечение", "Бок", "Полуширота", "Интерьер", "3D"]:
		view_choice.add_item(m)
	view_choice.tooltip_text="Вид редактора: чертежи, интерьер или 3D"
	bar.add_child(view_choice)
	view_choice.item_selected.connect(_set_mode)
	_update_snap_menu()
	snap_menu.item_selected.connect(func(i: int): set_snap(available_snaps[i]))
	bar.add_child(snap_menu)
	var unit_menu := OptionButton.new()
	unit_menu.name = "EditorLengthUnits"
	unit_menu.add_item("Метрические")
	unit_menu.add_item("Футы и дюймы")
	unit_menu.select(1 if Units.imperial else 0)
	unit_menu.tooltip_text = "Единицы размеров редактора. Геометрия и сохранения не меняются."
	unit_menu.item_selected.connect(func(i: int): _set_imperial(i==1))
	bar.add_child(unit_menu)
	var sym := CheckButton.new()
	symmetry_toggle=sym
	sym.text = "Симметрия"
	sym.button_pressed = true
	sym.toggled.connect(func(on: bool): symmetry = on; _view.symmetry = on; _view.queue_redraw())
	bar.add_child(sym)
	bar.add_child(VSeparator.new())
	var undo_b := Button.new()
	undo_b.text = "↶ Отмена"
	undo_b.pressed.connect(undo)
	bar.add_child(undo_b)
	var redo_b := Button.new()
	redo_b.text = "↷ Повтор"
	redo_b.pressed.connect(redo)
	bar.add_child(redo_b)
	bar.add_child(VSeparator.new())
	var file_menu := MenuButton.new()
	file_menu.name="ProjectMenu"
	file_menu.text = "Проект  ▾"
	file_menu.get_popup().add_item("Сохранить    Ctrl+S",0)
	file_menu.get_popup().add_item("Сохранить как…",3)
	file_menu.get_popup().add_item("Открыть…",1)
	file_menu.get_popup().add_separator()
	file_menu.get_popup().add_item("Проба 60 с",2)
	file_menu.get_popup().add_item("Спуск со стапеля…",4)
	file_menu.get_popup().add_item("Свободный выход с верфи…",10)
	file_menu.get_popup().add_item("Рейс с водой в трюме…",11)
	file_menu.get_popup().add_item("Портовая проба…",5)
	file_menu.get_popup().add_item("Штормовая проба…",6)
	file_menu.get_popup().add_item("Проход через мелководье…",7)
	file_menu.get_popup().add_item("Штормовой проход через бар…",8)
	file_menu.get_popup().add_item("Два корпуса, один шторм…",9)
	file_menu.get_popup().id_pressed.connect(_project_action)
	bar.add_child(file_menu)
	bar.move_child(file_menu,2)
	var save:=Button.new()
	save.text="Сохранить"
	save.tooltip_text="Сохранить проект   Ctrl+S"
	save.pressed.connect(_project_action.bind(0))
	bar.add_child(save)
	bar.move_child(save,4)
	var space := Control.new()
	space.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	bar.add_child(space)
	var sim_b := Button.new()
	sim_b.text = "Спуск →"
	var launch: StyleBoxFlat = theme.get_stylebox("normal","Button").duplicate()
	launch.bg_color=Color("167361")
	sim_b.add_theme_stylebox_override("normal",launch)
	sim_b.pressed.connect(handoff_to_simulation)
	bar.add_child(sim_b)
	var walk_b := Button.new()
	walk_b.name = "LaunchAndWalk"
	walk_b.text = "Прогулка"
	walk_b.pressed.connect(handoff_to_simulation.bind(true))
	bar.add_child(walk_b)
	start_blueprint.text="Начать по чертежу"
	start_blueprint.tooltip_text="Открыть чертёж на пустом стапеле до постройки каркаса."
	start_blueprint.pressed.connect(func():
		_set_mode(0)
		underlay_toggle.button_pressed=true)
	var extra:=HBoxContainer.new()
	extra.hide()
	root.add_child(extra)
	extra.add_child(start_blueprint)
	plate_button.name="PlateHull"
	plate_button.pressed.connect(_plate_hull)
	plate_button.hide()
	extra.add_child(plate_button)
	shape_view_button.text="Сечения ↔ 3D"
	shape_view_button.pressed.connect(func(): _set_mode(0 if view_choice.selected==4 else 4))
	shape_view_button.hide()
	extra.add_child(shape_view_button)
	stringer_button.name="AddStringers"
	stringer_button.pressed.connect(func(): _edit_plan({"kind":"shell_stringers"}))
	stringer_button.hide()
	extra.add_child(stringer_button)
	fair_frames.name="EvenFrameSpacing"
	fair_frames.text="Выровнять шпации"
	fair_frames.tooltip_text="Распределить шпангоуты равномерно от кормы до носа, сохранив их контуры и крайние станции."
	fair_frames.pressed.connect(func(): _edit_plan({"kind":"shell_even"}))
	fair_frames.hide()
	extra.add_child(fair_frames)
	fair_hull.name="FairHullShape"
	fair_hull.text="Сгладить корпус"
	fair_hull.tooltip_text="Мягкий проход по форме шпангоутов. Оконечности, киль и верхняя кромка сохраняются. Можно отменить."
	fair_hull.pressed.connect(func(): _edit_plan({"kind":"shell_fair"}))
	fair_hull.hide()
	extra.add_child(fair_hull)

	deck_button.name="DeckTool"
	deck_button.text="Палубы"
	deck_button.hide()
	deck_button.pressed.connect(func():
		deck_panel.visible=not deck_panel.visible
		_view.deck_tools=deck_panel.visible
		_view.queue_redraw()
		if deck_panel.visible:
			_set_mode(1))
	bar.add_child(deck_button)
	deck_panel.hide()
	root.add_child(deck_panel)
	deck_panel.selected.connect(func(i): _view.active_deck=i; _view.queue_redraw())
	deck_panel.edited.connect(_edit_plan)

	var frow := HFlowContainer.new()
	frame_row=frow
	frow.add_theme_constant_override("h_separation", 6)
	root.add_child(frow)
	frow.add_child(_lbl("Сечение"))
	_frame_spin = SpinBox.new()
	_frame_spin.min_value = 0
	_frame_spin.max_value = 0
	_frame_spin.value_changed.connect(func(v: float): select_frame(int(v)))
	frow.add_child(_frame_spin)
	frow.add_child(_lbl("Станция X:"))
	_station_spin = SpinBox.new()
	_station_spin.min_value = -200.0
	_station_spin.max_value = 200.0
	_station_spin.step = 0.25
	_station_spin.value_changed.connect(_on_station)
	frow.add_child(_station_spin)
	_station_spin.suffix = "м"
	LengthInput.bind(_station_spin,1.0,true)
	frow.add_child(_lbl("Обшивка:"))
	_plate_spin = SpinBox.new()
	_plate_spin.min_value = 0.001
	_plate_spin.max_value = 0.2
	_plate_spin.step = 0.001
	_plate_spin.value_changed.connect(_on_plate)
	frow.add_child(_plate_spin)
	_plate_spin.suffix = "м"
	LengthInput.bind(_plate_spin,1.0,true)
	frow.add_child(_lbl("Шов 0..1:"))
	_weld_spin = SpinBox.new()
	_weld_spin.min_value = 0.0
	_weld_spin.max_value = 1.0
	_weld_spin.step = 0.05
	_weld_spin.value_changed.connect(_on_weld)
	frow.add_child(_weld_spin)
	var add_b := Button.new()
	add_b.text = "+ сечение"
	add_b.tooltip_text = "У цельного каркаса новая рама встаёт посередине самого длинного пролёта."
	add_b.pressed.connect(add_frame)
	frow.add_child(add_b)
	refine_points.name="RefineSectionPoints"
	refine_points.tooltip_text="Добавить ручку в середину каждого ребра на всех станциях. Старые точки, положение стрингеров и поперечные контуры сохраняются."
	refine_points.pressed.connect(func(): _edit_plan({"kind":"shell_refine"}))
	frow.add_child(refine_points)
	var del_b := Button.new()
	del_b.text = "− сечение"
	del_b.pressed.connect(remove_frame)
	frow.add_child(del_b)

	root.add_child(liner_guide)
	liner_guide.section_requested.connect(_show_liner_section)
	liner_guide.model_requested.connect(func(): _set_mode(4))
	root.add_child(section_tools)
	underlay_toggle.text="Подложка"
	underlay_toggle.toggle_mode=true
	section_tools.add_child(underlay_toggle)
	root.add_child(underlay)
	underlay.hide()
	root.add_child(profile_underlay)
	profile_underlay.hide()
	underlay_toggle.toggled.connect(func(_on): _sync_underlay_panels())
	station_pick.tooltip_text="Щёлкните на чертеже. Шаг берётся из настроек сетки."
	station_pick.toggled.connect(func(on: bool):
		if on and not _profile_ready():
			station_pick.set_pressed_no_signal(false)
			_view.pick_profile_station=false
			_status.text="Сначала загрузите, откалибруйте и покажите подложку вида «Бок»."
			return
		_view.pick_profile_station=on
		if on:
			profile_underlay.reset_tool()
			_status.text="Щёлкните на чертеже, чтобы взять координату X.")
	section_tools.add_child(station_pick)
	fit_section.text="Вписать"
	fit_section.pressed.connect(func(): _view.fit_view())
	section_tools.add_child(fit_section)
	neighbors.text="Выбранный и два соседних"
	neighbors.toggled.connect(func(on: bool):
		_view.neighbors=on
		_view.queue_redraw())
	section_tools.add_child(neighbors)
	trace_toggle.text="Начертить сечение"
	trace_toggle.toggled.connect(func(active: bool):
		underlay.reset_tool()
		_view.set_trace(active)
		_update_trace_panel())
	section_tools.add_child(trace_toggle)
	section_tools.add_child(_lbl("Колесо — масштаб у курсора   ·   Ctrl+Z — отмена   ·   Ctrl+Y — повтор"))
	root.add_child(trace_row)
	trace_row.add_child(_lbl("Первая станция X:"))
	_trace_spin(trace_x,-10000.0,10000.0,0.0)
	trace_row.add_child(_lbl("Шпация:"))
	_trace_spin(trace_pitch,0.05,10000.0,1.5)
	trace_remove.text="Убрать точку"
	trace_remove.pressed.connect(func(): _view.undo_trace_point())
	trace_row.add_child(trace_remove)
	trace_commit.text="Поставить два шпангоута"
	trace_commit.pressed.connect(_commit_trace)
	trace_row.add_child(trace_commit)
	trace_row.add_child(trace_count)
	trace_row.hide()
	var split := HSplitContainer.new()
	split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	split.split_offset = 700
	root.add_child(split)
	_view = ViewScript.new()
	_view.underlay=underlay
	_view.profile_underlay=profile_underlay
	underlay.setup(_view)
	profile_underlay.setup(_view,true)
	profile_underlay.tools.item_selected.connect(func(_i: int): station_pick.button_pressed=false)
	_view.profile_station_picked.connect(_place_profile_station)
	trace_x.value_changed.connect(func(x: float):
		_view.first_profile_station=x
		_view.queue_redraw())
	_view.clip_contents = true
	_view.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_view.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_view.edit_started.connect(begin_edit)
	_view.edit_finished.connect(end_edit)
	_view.point_dragged.connect(func(fi: int, pi: int, pos: Vector2, axis: int):
		var before := canonical
		if move_point(fi, pi, pos, false, axis) and before!=canonical:
			liner_point_drag = true)
	_view.frame_clicked.connect(select_frame)
	_view.deck_height_dragged.connect(_deck_drag)
	_view.trace_changed.connect(func(_count): _update_trace_panel())
	_view.trace_hint.connect(func(message): _status.text=message)
	split.add_child(_view)

	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(340, 0)
	split.add_child(panel)
	var pv := VBoxContainer.new()
	pv.add_theme_constant_override("separation", 4)
	panel.add_child(pv)
	hull_controls.assign([split, frow, sym, snap_menu])
	plan.hide()
	root.add_child(plan)
	plan.edit_requested.connect(_edit_plan)
	root.add_child(bench)
	bench.stage.handles = preload("res://scripts/bench/section_handles.gd").new()
	bench.stage.handles.setup(self,bench.stage)
	bench.edit_requested.connect(_edit_plan)
	bench.notice.connect(func(msg):_status.text = msg)
	pv.add_child(_lbl("ЖИЗНЕСПОСОБНОСТЬ · корпус и детали"))
	for m in ["displacement", "draft", "kg", "kb", "bm", "gm"]:
		var row := VBoxContainer.new()
		var l := Label.new()
		l.add_theme_font_size_override("font_size", 12)
		row.add_child(l)
		var pbar := ProgressBar.new()
		pbar.custom_minimum_size = Vector2(0, 10)
		pbar.show_percentage = false
		row.add_child(pbar)
		pv.add_child(row)
		_metrics[m] = {"label": l, "bar": pbar}
	pv.add_child(HSeparator.new())
	pv.add_child(_lbl("Предупреждения:"))
	_warnings_box = VBoxContainer.new()
	_warnings_box.add_theme_constant_override("separation", 2)
	pv.add_child(_warnings_box)
	pv.add_child(HSeparator.new())
	_probe_label = Label.new()
	_probe_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_probe_label.add_theme_font_size_override("font_size", 12)
	_probe_label.text = "Проба: не запускалась"
	pv.add_child(_probe_label)

	_status = Label.new()
	_status.add_theme_font_size_override("font_size", 12)
	_status.clip_text=true
	root.add_child(_status)
	yard.setup(self)

func _replace_project(title: String) -> void:
	var confirm:=ConfirmationDialog.new()
	confirm.title="Сменить проект"
	confirm.dialog_text="Открыть «%s»? Несохранённые изменения будут потеряны." % title
	confirm.ok_button_text="Открыть"
	confirm.cancel_button_text="Остаться"
	add_child(confirm)
	confirm.confirmed.connect(func():
		if load_preset(title):
			_set_mode(4)
			if title==SEAM_SAMPLE:
				yard.wall_index=0
				yard.open_page(3)
				return
			yard.open_page(5 if title in [BILGE_SAMPLE, MAIN_SAMPLE] else 0))
	confirm.visibility_changed.connect(func():
		if not confirm.visible:
			confirm.queue_free())
	confirm.popup_centered()


func _lbl(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 12)
	return l


func _project_action(id: int) -> void:
	match id:
		0:
			if project_path.is_empty():
				_save_dialog()
			else:
				_save_project(project_path)
		3: _save_dialog()
		1: _load_dialog()
		2: run_probe(60.0)
		4:
			handoff_to_simulation(false,true)
		5:
			handoff_to_simulation(false,false,true)
		6:
			handoff_to_simulation(false,false,false,true)
		7:
			handoff_to_simulation(false,false,false,false,true)
		8:
			handoff_to_simulation(false,false,false,true,true)

		9:
			_open_storm_comparison()
		10:
			handoff_to_simulation(false,true,false,false,false,true)
		11:
			_open_hold_trial()

func _open_hold_trial() -> void:
	_refresh_timer.stop()
	refresh_panel()
	if canonical.is_empty() or not ship.load_design(canonical) or not ship.attach_build() or not ship.has_flooding():
		_status.text="Для пробы нужен корпус с помещениями."
		return
	var dialog:=preload("res://scripts/bench/hold_trial.gd").new()
	dialog.name="HoldTrial"
	add_child(dialog)
	if not dialog.populate(ship):
		_status.text="В корпусе нет доступных трюмов."
		dialog.queue_free()
		return
	dialog.chosen.connect(func(i: int,v: float,full: bool):
		handoff_to_simulation(false,true,false,false,false,true,{"room":i,"water":v,"full":full}))
	dialog.popup_centered()

func _open_storm_comparison() -> void:
	if canonical.is_empty() or refresh_panel().is_empty():
		_status.text="Для сравнения нужен готовый корпус."
		return
	if not is_instance_valid(storm_window):
		storm_window=StormComparison.new()
		storm_window.name="StormComparison"
		add_child(storm_window)
		storm_window.reference_changed.connect(func(data: Dictionary):
			storm_reference=data
			_status.text="Эталон закреплён. Ctrl+S сохраняет его вместе с проектом.")
	storm_window.show_for(canonical,storm_reference)

func _deck_drag(i: int, point: int, height: float) -> void:
	var decks: Array = hull.get("decks",[])
	if i<0 or i>=decks.size():
		return
	var deck: Dictionary = decks[i].duplicate(true)
	if point==preload("res://scripts/deck_surface.gd").CAMBER_HANDLE:
		deck.camber=0.0
		var base: float = preload("res://scripts/deck_surface.gd").height(deck,hull.frames[selected_frame].station)
		deck.camber=clampf(roundf((height-base)*100.)/100.,0.,0.6)
	else:
		var z := roundf(height/0.01)*0.01
		if deck.get("profile",[]).is_empty():
			deck.edge_z[point]=z
		else:
			var u: float = deck.profile[point][0]
			deck.profile[point][1]=z
			if u==0.0 or u==0.5 or u==1.0:
				deck.edge_z[roundi(u*2.0)]=z
	_apply_edit({"kind":"deck_set","index":i,"deck":deck})

func _plate_hull() -> void:
	_edit_plan({"kind":"shell_plate"})

func _edit_plan(edit: Dictionary, follow:=Callable()) -> void:
	if edit.kind=="place" and hull.has("lofted_shell"):
		edit.fit=true
	var previous := canonical
	deck_panel.hold = true if edit.kind in ["deck_set","deck_remove"] else false
	var applied := _apply_edit(edit,follow)
	deck_panel.hold=false
	if applied:
		deck_panel.set_hull(hull)
		undo_stack.append(previous)
		if undo_stack.size() > UNDO_CAP:
			undo_stack.pop_front()
		redo_stack.clear()
		match edit.kind:
			"trace_shell":
				trace_toggle.set_pressed_no_signal(false)
				_view.set_trace(false)
				select_frame(0)
				_set_mode(0)
				_status.text="Первые два шпангоута готовы. Меняйте каждый отдельно или добавляйте следующие."
			"shell_seed":
				set_snap(0.1)
				selected_frame = hull.frames.size()/2
				_sync_frame_ui()
				_view.selected_frame=selected_frame
				_set_mode(0)
				_status.text="Перетащите точки сечения, проверьте корпус в 3D, затем установите обшивку."
			"deck_scuppers":
				_status.text="Шпигаты включены для низких бортовых панелей плоского настила." if hull.get("deck_scuppers",false) else "Шпигаты отключены."
			"deck_set":
				_status.text="Палубный настил установлен. Высоты кромки можно тянуть на виде «Бок»; дополнительные ручки — кнопкой «+ точка»."
			"deck_remove":
				_status.text="Палубный настил снят."
			"shell_fair":
				_status.text="Сглажена геометрия корпуса. Оконечности, киль и кромка палубы сохранены."
			"shell_refine":
				set_snap(0.01)
				_status.text="Добавлены точки на рёбрах всех сечений. Можно двигать их отдельно."
			"shell_even":
				_status.text="Шпангоуты распределены равномерно. Контуры сечений сохранены."
			"outline":
				_status.text="Контур обновлён. Проверьте открытые проёмы перед спуском."
			"sheet":
				_status.text = "Лист снят. Через открытый участок может поступать вода." if edit.mm==0 else "Лист установлен · %s" % Units.length(edit.mm*0.001,0.001,1)
			"shell_paint":
				_status.text="Покраска листов корпуса сохранена."
			"shell_stringers":
				_set_mode(4)
				_status.text="Продольные стрингеры установлены." if hull.get("lofted_stringers",false) else "Продольные стрингеры сняты."
			"shell_plate":
				_set_mode(4)
				refresh_panel()
				if not hull.lofted_shell:
					_status.text="Обшивка снята. Шпангоуты и внутренние детали сохранены."
				elif not design.is_empty():
					_status.text="Стальные листы установлены. Корпус готов к проектной пробе."
			_:
				_status.text = "Деталей в проекте  %d" % (hull.get("parts", []).size()+bench.part_count())


func _trace_spin(spin: SpinBox, minimum: float, maximum: float, value: float) -> void:
	spin.min_value=minimum
	spin.max_value=maximum
	spin.step=0.01
	spin.value=value
	spin.suffix=" м"
	LengthInput.bind(spin,1.0,true)
	trace_row.add_child(spin)


func _can_trace() -> bool:
	return hull.get("block_hull",false) and hull.get("frames",[]).is_empty() and hull.get("parts",[]).is_empty() and hull.get("workbench",{}).get("blocks",[]).is_empty()


func _update_trace_panel() -> void:
	var count: int=_view.trace_points.size()
	trace_row.visible=view_choice.selected==0 and _can_trace() and trace_toggle.button_pressed
	trace_remove.disabled=count==0
	trace_commit.disabled=count!=ViewScript.TRACE_POINTS
	var instruction := "От киля вверх по правому борту" if count>0 else "Первая точка — киль на осевой"
	trace_count.text="%d/%d · %s" % [count,ViewScript.TRACE_POINTS,instruction]


func _commit_trace() -> void:
	if not _can_trace() or _view.trace_points.size()!=ViewScript.TRACE_POINTS:
		return
	var half: Array=[]
	for point in _view.trace_points:
		half.append({"x":point.x,"y":point.y})
	_edit_plan({"kind":"trace_shell","x0":trace_x.value,"pitch":trace_pitch.value,"half":half})


func _set_mode(m: int) -> void:
	# 2D-чертёж читает кромки из той же 3D-сцены. Закрываем примерку
	# до переключения вида, чтобы туда не попала временная палуба.
	if m!=4 and yard.series_edit: yard._show_beam_run(false)
	if m!=4 and yard.curve_edit: yard._show_lines(false)
	view_choice.select(m)
	deck_button.visible=m<3 and hull.has("lofted_shell")
	deck_panel.visible=deck_panel.visible and m<3
	_view.deck_tools=deck_panel.visible
	var blank: bool=hull.get("frames",[]).is_empty()
	section_tools.visible=m<3
	underlay_toggle.visible=m<2
	station_pick.visible=m==1
	station_pick.text="Первая станция по чертежу" if blank else "Перенести выбранный шпангоут"
	if m!=1:
		station_pick.button_pressed=false
	neighbors.visible=m==0 and not blank
	trace_toggle.visible=m==0 and _can_trace()
	start_blueprint.visible=m==4 and _can_trace()
	_sync_underlay_panels()
	for control in hull_controls:
		control.visible = m < 3
	frame_row.visible=m<3 and not blank
	symmetry_toggle.visible=m<3 and not blank
	_update_trace_panel()
	plan.visible = m == 3
	bench.visible = m == 4
	if m >= 3:
		return
	_view.set_projection(m)


func _sync_underlay_panels() -> void:
	var opened := underlay_toggle.button_pressed
	underlay.visible=opened and view_choice.selected==0
	profile_underlay.visible=opened and view_choice.selected==1


func _profile_ready() -> bool:
	return profile_underlay.calibrated and profile_underlay.texture!=null and profile_underlay.shown.button_pressed


func _place_profile_station(x: float) -> void:
	station_pick.button_pressed=false
	if not _profile_ready():
		_status.text="Сначала загрузите, откалибруйте и покажите подложку вида «Бок»."
		return
	if _can_trace():
		var half_length: float=float(hull.workbench.bounds[0])*0.005
		if x < -half_length or x > half_length:
			_status.text="Станция за границами стапеля. Увеличьте его длину в «Габариты верфи»."
			return
		trace_x.value=x
		_status.text="Первая станция: X = %s. Перейдите в «Сечение», чтобы начертить контур." % Units.length(x)
	elif not hull.frames.is_empty():
		if _on_station(x):
			_status.text="Шпангоут №%d перенесён на X = %s." % [selected_frame,Units.length(x)]


# ---------------- загрузка / канонический JSON ----------------

func _show_liner_section(focus_example: bool) -> void:
	_set_mode(0)
	if focus_example:
		select_frame(LINER_SECTION)
		underlay.shown.button_pressed=true
		neighbors.button_pressed=true
		underlay_toggle.button_pressed=true
		_view.fit_view()


func load_preset(name: String) -> bool:
	if name==LEGACY_LINER_LESSON:
		name=LINER_LESSON
	if ship == null:
		return false
	var pj: String = FileAccess.get_file_as_string("res://blueprints/%s.json" % BUILDS[name]) if name in BUILDS else ship.preset_json(name)
	if name in [STORAGE_SAMPLE,LOCK_SAMPLE,SEAM_SAMPLE]:
		var closed:=name!=STORAGE_SAMPLE
		pj=ship.edit_blueprint(pj.replace(RIVET_SAMPLE,name),JSON.stringify({
			"kind":"place","fit":closed,"part":{"kind":"wall","a":[0.,-2.5,.55],
			"seam_rows":1 if name==SEAM_SAMPLE else 0,
			"b":[0.,2.5,3.04 if closed else 3.05],"material":"steel","gauge_mm":40 if closed else 12}}))
		if closed:
			pj=ship.edit_blueprint(pj,JSON.stringify({"kind":"deck_set","index":0,"deck":{
				"name":"Верхняя палуба","x":[-6.,6.],"width":5.,"edge_z":[3.05,3.05,3.05],
				"camber":0.,"thickness":.01,"straight":true,"follow_hull":true}}))
	if name==RIB_SAMPLE:
		# Два обычных листа по разные стороны рамы. Все параметры
		# видны на верфи и могут меняться до спуска.
		pj=pj.replace(RIVET_SAMPLE,RIB_SAMPLE)
		for i in 2:
			pj=ship.edit_blueprint(pj,JSON.stringify({"kind":"sheet","frame":2+i,"row":10,"material":1,"mm":6+i}))
			if pj.is_empty():
				break
	if pj == "":
		_status.text = "Пресет: " + ship.last_error()
		return false
	if not load_json(pj):
		return false
	# Внутренний идентификатор открытого образца для архивных уроков.
	if _preset_menu.item_count>2:
		_preset_menu.remove_item(2)
	if name!=SAMPLE and name!="Пустой стапель":
		_preset_menu.add_item(name)
	for i in _preset_menu.item_count:
		if _preset_menu.get_item_text(i)==name:
			_preset_menu.select(i)
	if name==LINER_LESSON:
		_show_liner_section(true)
		# Малый шаг по текущей шкале удобен при подгонке.
		set_snap(INCH_STEPS[0] if Units.imperial else SNAP_STEPS[0])
		liner_guide.start()
		_status.text="Учебный лайнер · сечение и подложка готовы."
	if name=="Грузовой пароход · 136 м":
		_set_mode(4)
		_status.text="Грузовой пароход: корпус и палубные детали можно править."
	if name in [LOCK_SAMPLE,SEAM_SAMPLE]:
		_set_mode(4)
		_status.text="Проект → Рейс с водой в трюме → №1 → До потолка. После спуска F7 → Удар льдом · 25 кДж → −1,50 −0,75."
	if name==STORAGE_SAMPLE:
		_set_mode(4)
		_status.text="В рейсе F4 → №1 → 600 см² → Пробить → Заделать. После ремонта F7 → Удар льдом · 25 кДж → −1,50 −0,75."
	if name==RIB_SAMPLE:
		_set_mode(4)
		_status.text="Рейс → F7 → Удар льдом · 25 кДж. В поле «Снизу» введите −1,52 −0,75 и нажмите Enter. Затем 5 кДж → Повторить."
	if name==RIVET_SAMPLE:
		_set_mode(4)
		_status.text="Для пробы спустите судно и откройте F7. Выберите ЛБ, шп. 3–4, Z 0.66 м и удар 0,5 кДж."
	if name=="Пустой стапель":
		bench.choose(6)
		yard._help()
	return true


func load_json(json: String) -> bool:
	if ship == null:
		return false
	if not ship.validate_blueprint(json):
		_status.text = "Чертёж: " + ship.last_error()
		return false
	canonical = ship.normalize_blueprint(json)
	if canonical == "":
		_status.text = "Чертёж: " + ship.last_error()
		return false
	liner_guide.stop()
	hull = JSON.parse_string(canonical)
	_view.hull = hull
	_view.design_draft = 0.0
	_view.waterline = []
	project_path=""
	trace_toggle.set_pressed_no_signal(false)
	_view.set_trace(false)
	trace_x.value=0.0
	trace_pitch.value=1.5
	underlay.clear()
	profile_underlay.clear()
	station_pick.button_pressed=false
	bench.stage.handles.toggle.button_pressed = false
	deck_panel.applying_new=false
	_view.reset_views()
	drag_before=""
	undo_stack.clear()
	redo_stack.clear()
	selected_frame = hull.frames.size() >> 1
	_view.selected_frame=selected_frame
	_sync_frame_ui()
	refresh_panel()
	_status.text = "Чертёж «%s»" % hull.name
	if not hull.get("block_hull",false):
		_status.text += "  ·  %d сечений" % hull.frames.size()
	storm_reference={}
	if '"section_underlay"' in json or '"profile_underlay"' in json or '"storm_reference"' in json:
		var project: Dictionary=JSON.parse_string(json)
		var saved_reference: Variant=project.get("storm_reference")
		if StormComparison.valid_reference(saved_reference):
			storm_reference=saved_reference
		var bad: PackedStringArray=[]
		if project.has("section_underlay") and not underlay.restore(project.section_underlay):
			bad.append("Сечение")
		if project.has("profile_underlay") and not profile_underlay.restore(project.profile_underlay):
			bad.append("Бок")
		if not bad.is_empty():
			_status.text="Подложка повреждена: %s. Корпус открыт." % ", ".join(bad)
	return true


func current_json() -> String:
	return canonical


func _depth() -> float:
	var d := 0.0
	for f in hull.get("frames", []):
		for p in f.section:
			d = maxf(d, p.y)
	return d


# ---------------- правки (сериализация f64 — в ядре) ----------------

func select_frame(i: int) -> void:
	var n: int = hull.get("frames", []).size()
	if n == 0:
		return
	selected_frame = clampi(i, 0, n - 1)
	_view.selected_frame = selected_frame
	_sync_frame_ui()
	_view.queue_redraw()


func _set_imperial(on: bool) -> void:
	Units.save_preference(on)
	get_tree().call_group("editor_length_inputs", "refresh_units")
	_update_snap_menu()
	_view.queue_redraw()
	bench.stage.handles.refresh_units()
	bench.frames.curve.queue_redraw()
	underlay.refresh_units()
	profile_underlay.refresh_units()
	if ship!=null and not hull.get("frames",[]).is_empty():
		refresh_panel()


func _update_snap_menu() -> void:
	available_snaps.assign(INCH_STEPS if Units.imperial else SNAP_STEPS)
	if not available_snaps.has(snap_step):
		available_snaps.append(snap_step)
	snap_menu.clear()
	for step in available_snaps:
		snap_menu.add_item("Шаг " + Units.length(step))
	snap_menu.select(available_snaps.find(snap_step))


func set_snap(step: float) -> void:
	snap_step = step
	_update_snap_menu()
	_view.snap_step = step
	_view.queue_redraw()


func begin_edit() -> void:
	drag_before=canonical
	liner_point_drag=false

func end_edit() -> void:
	if drag_before!="" and drag_before!=canonical:
		_record_edit(drag_before)
		if liner_point_drag:
			liner_guide.note_point_change()
	drag_before=""
	liner_point_drag=false

func _record_edit(previous: String) -> void:
	undo_stack.append(previous)
	if undo_stack.size()>UNDO_CAP:
		undo_stack.pop_front()
	redo_stack.clear()

func _shortcut_input(event: InputEvent) -> void:
	if not event is InputEventKey or not event.pressed or event.echo:
		return
	var code: int = event.physical_keycode if event.physical_keycode else event.keycode
	if code==KEY_S and event.ctrl_pressed and not event.shift_pressed and not event.alt_pressed and not event.meta_pressed:
		get_viewport().set_input_as_handled()
		_project_action(0)

func _unhandled_key_input(event: InputEvent) -> void:
	if not event is InputEventKey or not event.pressed or event.echo or not event.ctrl_pressed or event.alt_pressed:
		return
	if get_viewport().gui_get_focus_owner() is LineEdit or drag_before!="":
		return
	var code: int=event.physical_keycode if event.physical_keycode else event.keycode
	if code==KEY_Z and not event.shift_pressed:
		undo()
	elif code==KEY_Y or (code==KEY_Z and event.shift_pressed):
		redo()
	else:
		return
	get_viewport().set_input_as_handled()


## Правка точки сечения: снап к сетке (UI), симметрия — зеркальная пара
## (семантика mirror_starboard_half ядра). push_snapshot=false — непрерывное
## перетаскивание (история записывается в end_edit).
func move_point(fi: int, pi: int, pos: Vector2, push_snapshot: bool = true, axis: int = -1) -> bool:
	if ship == null:
		return false
	var frames: Array = hull.get("frames", [])
	if fi < 0 or fi >= frames.size():
		return false
	var sec: Array = frames[fi].section
	if pi < 0 or pi >= sec.size():
		return false
	var old := Vector2(sec[pi].x, sec[pi].y)
	var np := Vector2(roundf(pos.x / snap_step) * snap_step, roundf(pos.y / snap_step) * snap_step)
	if symmetry:
		if absf(old.x) < 1e-9:
			np.x = 0.0   # точка на ДП движется только вертикально
		else:
			np.x = maxf(np.x, 0.0)
	var previous := canonical
	var edit := {
		"kind": "point", "frame": fi, "point": pi,
		"x": sec[pi].x if axis==1 else np.x,
		"y": sec[pi].y if axis==0 else np.y, "symmetry": symmetry,
	}
	var applied := _apply_edit(edit)
	if applied and push_snapshot and previous!=canonical:
		_record_edit(previous)
	return applied


func _on_station(v: float) -> bool:
	if hull.get("frames", []).is_empty() or is_equal_approx(hull.frames[selected_frame].station,v):
		return false
	var previous := canonical
	if not _apply_edit({"kind": "frame_params", "frame": selected_frame, "station": v}):
		_station_spin.set_value_no_signal(hull.frames[selected_frame].station)
		return false
	_record_edit(previous)
	# Сохраняем выбранный шпангоут после сортировки по станции.
	for i in range(hull.frames.size()):
		if absf(hull.frames[i].station - v) < 1e-9:
			selected_frame = i
			break
	_sync_frame_ui()
	_view.selected_frame = selected_frame
	_view.queue_redraw()
	return true


func _on_plate(v: float) -> void:
	if hull.get("frames", []).is_empty():
		return
	_push_undo()
	_apply_edit({"kind": "frame_params", "frame": selected_frame, "plate": v})


func _on_weld(v: float) -> void:
	if hull.get("frames", []).is_empty():
		return
	_push_undo()
	_apply_edit({"kind": "frame_params", "frame": selected_frame, "weld": v})


func add_frame() -> bool:
	var frames: Array = hull.get("frames", [])
	if frames.is_empty():
		return false
	var insert_after := selected_frame
	if hull.has("lofted_shell"):
		insert_after=0
		for i in range(1,frames.size()-1):
			if frames[i+1].station-frames[i].station > frames[insert_after+1].station-frames[insert_after].station+1e-8:
				insert_after=i
	var next_x: float = frames[insert_after].station + 1.0
	if insert_after + 1 < frames.size():
		next_x = (frames[insert_after].station + frames[insert_after + 1].station) * 0.5
	var previous := canonical
	if not _apply_edit({"kind": "add_frame", "frame": insert_after}):
		return false
	undo_stack.append(previous)
	if undo_stack.size() > UNDO_CAP:
		undo_stack.pop_front()
	redo_stack.clear()
	for i in range(hull.frames.size()):
		if absf(hull.frames[i].station - next_x) < 1e-9:
			selected_frame = i
			break
	_sync_frame_ui()
	_view.selected_frame = selected_frame
	_view.queue_redraw()
	return true


func remove_frame() -> bool:
	if hull.get("frames", []).size() <= 2:
		_status.text = "Нужно минимум 2 шпангоута"
		return false
	_push_undo()
	return _apply_edit({"kind": "remove_frame", "frame": selected_frame})


## Правка уходит в ядро: канонический JSON — единственный источник истины.
func _apply_edit(edit: Dictionary, follow:=Callable()) -> bool:
	var res: String = ship.edit_blueprint(canonical, JSON.stringify(edit))
	# Стапель и выбранная корма образуют одну правку, включая откат при ошибке.
	if res!="" and follow.is_valid():
		res=ship.edit_blueprint(res,JSON.stringify(follow.call(JSON.parse_string(res))))
	if res == "":
		_status.text = "Правка: " + ship.last_error()
		return false
	canonical = res
	hull = JSON.parse_string(canonical)
	selected_frame = clampi(selected_frame, 0, maxi(0,hull.frames.size()-1))
	_sync_frame_ui()
	_view.hull = hull
	_view.selected_frame = selected_frame
	_view.queue_redraw()
	_refresh_timer.start(0.1)   # debounce 100 мс
	return true


func _sync_frame_ui() -> void:
	var free_build: bool = hull.get("block_hull",false)
	plate_button.visible=hull.has("lofted_shell")
	deck_button.visible=plate_button.visible and view_choice.selected<3
	if not plate_button.visible:
		deck_panel.hide()
		_view.deck_tools=false
	deck_panel.set_hull(hull)
	_view.active_deck=deck_panel.index
	shape_view_button.visible=plate_button.visible
	stringer_button.visible=plate_button.visible
	fair_frames.visible=plate_button.visible
	fair_frames.disabled=hull.frames.size()<3
	fair_hull.visible=fair_frames.visible
	fair_hull.disabled=fair_frames.disabled
	stringer_button.text="Снять стрингеры" if hull.get("lofted_stringers",false) else "Добавить стрингеры"
	plate_button.text="Снять обшивку" if hull.get("lofted_shell",false) else "Обшить сталью"
	for i in range(1,4):
		view_choice.set_item_disabled(i,free_build)
	view_choice.set_item_disabled(0,free_build and not _can_trace())
	view_choice.set_item_disabled(1,free_build and not _can_trace())
	if view_choice.is_item_disabled(view_choice.selected):
		_set_mode(4)
	else:
		_set_mode(view_choice.selected)
	if not free_build:
		plan.set_hull(hull)
	bench.load_data(hull,canonical,ship)
	_view.deck_geometry=bench.stage.decks
	bench.stage.handles.sync()
	plan.stations=bench.stage.frame_profiles.stations
	yard.sync()
	var frames: Array = hull.get("frames", [])
	refine_points.visible=plate_button.visible
	if refine_points.visible and not frames.is_empty():
		var count: int = frames[0].section.size()
		refine_points.text="+ точки (%d)" % count
		refine_points.disabled=count>32 or int(hull.get("lofted_refinements",0))>=2
	_frame_spin.max_value = maxi(frames.size() - 1, 0)
	_frame_spin.set_value_no_signal(selected_frame)
	if frames.is_empty():
		return
	var f: Dictionary = frames[selected_frame]
	_station_spin.step=0.05 if plate_button.visible else 0.25
	_station_spin.set_value_no_signal(f.station)
	_plate_spin.set_value_no_signal(f.plate_thickness)
	_weld_spin.set_value_no_signal(f.weld_quality)


# ---------------- undo/redo (снимки канонического JSON) ----------------

func _push_undo() -> void:
	_record_edit(canonical)


func undo() -> bool:
	if _can_trace() and _view.trace_active and not _view.trace_points.is_empty():
		_view.undo_trace_point()
		return true
	if undo_stack.is_empty():
		return false
	redo_stack.append(canonical)
	canonical = undo_stack.pop_back()
	_restore()
	return true


func redo() -> bool:
	if redo_stack.is_empty():
		return false
	undo_stack.append(canonical)
	canonical = redo_stack.pop_back()
	_restore()
	return true


func _restore() -> void:
	hull = JSON.parse_string(canonical)
	deck_panel.scuppers.set_pressed_no_signal(hull.get("deck_scuppers",false))
	selected_frame = clampi(selected_frame, 0, maxi(0,hull.frames.size()-1))
	_sync_frame_ui()
	_view.hull = hull
	_view.selected_frame = selected_frame
	_view.queue_redraw()
	refresh_panel()


# ---------------- панель жизнеспособности ----------------

## Синхронный пересчёт панели (DTO ядра). Возвращает design_hydro_report.
func refresh_panel() -> Dictionary:
	design = {}
	plan.metrics.text = ""
	bench.status.text = ""
	bench.stage.centers({})
	if ship == null or canonical == "":
		return {}
	if hull.has("lofted_shell") and not hull.lofted_shell:
		bench.status.text="Каркас · %d станций. Для спуска установите обшивку." % hull.frames.size()
		return {}
	if hull.frames.is_empty():
		bench.status.text = "Каркас  ·  %d дет.   Добавьте обшивку для спуска." % bench.part_count() if not bench.data.blocks.is_empty() else "Задайте размеры судна или откройте чертёж."
		return {}
	var rep = JSON.parse_string(ship.design_hydro_report(canonical))
	if typeof(rep) != TYPE_DICTIONARY or rep.is_empty():
		_status.text = "Проектная проба: " + ship.last_error()
		bench.status.text = ship.last_error()
		return {}
	design = rep
	var wl = JSON.parse_string(ship.design_waterline_report(canonical))
	_view.waterline = wl if typeof(wl) == TYPE_ARRAY else []
	_view.design_draft = design.draft_m
	_view.hull = hull
	_view.queue_redraw()
	var depth := _depth()
	var kg: float = design.kg_m
	var reserve: float = design.get("reserve_buoyancy_pct", 0.0)
	var full_t: float = design.displacement_t / maxf(0.05, 1.0 - reserve / 100.0)
	_set_metric("displacement", "Водоизмещение %.2f т" % design.displacement_t,
		design.displacement_t / full_t, Color("#1565C0"))
	_set_metric("draft", "Осадка %s" % Units.length(design.draft_m,1.0,3), design.draft_m / maxf(depth, 1e-6),
		Color("#1565C0"))
	_set_metric("kg", "KG %s" % Units.length(kg,1.0,3), kg / maxf(depth, 1e-6), Color("#6A1B9A"))
	_set_metric("kb", "KB %s" % Units.length(design.kb_m,1.0,3), design.kb_m / maxf(depth, 1e-6), Color("#00838F"))
	_set_metric("bm", "BM %s" % Units.length(design.bm_t_m,1.0,3), design.bm_t_m / maxf(5.0, design.bm_t_m),
		Color("#00838F"))
	plan.metrics.text = "%.2f т   ·   Осадка %s   ·   GM %s" % [design.displacement_t, Units.length(design.draft_m), Units.length(design.gm_m)]
	bench.status.text = plan.metrics.text + "   ·   %d дет." % bench.part_count()
	bench.stage.centers(design)
	var gm: float = design.gm_m
	var gm_color: Color = LEVEL_COLORS["green"]
	if gm < 0.0:
		gm_color = LEVEL_COLORS["red"]
	elif gm < 0.15:
		gm_color = LEVEL_COLORS["orange"]
	elif gm < 0.30:
		gm_color = LEVEL_COLORS["yellow"]
	_set_metric("gm", "GM %s" % Units.length(gm,1.0,3), gm / maxf(3.0, gm), gm_color)
	for c in _warnings_box.get_children():
		c.queue_free()
	for w in design.get("warnings", []):
		var l := Label.new()
		l.text = "• " + w.message
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		l.add_theme_font_size_override("font_size", 11)
		l.add_theme_color_override("font_color", LEVEL_COLORS.get(w.level, Color.GRAY))
		_warnings_box.add_child(l)
	return design


func _set_metric(key: String, text: String, frac: float, color: Color) -> void:
	var m: Dictionary = _metrics[key]
	m.label.text = text
	m.bar.max_value = 1.0
	m.bar.value = clampf(frac, 0.0, 1.0)
	m.bar.modulate = color


# ---------------- save/load ----------------

func save_to(path: String) -> bool:
	if canonical == "":
		_status.text = "Сохранение отклонено: чертёж невалиден"
		return false
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_status.text = "Не удалось открыть %s для записи" % path
		return false
	# Keep the original f64 and integer tokens of the Rust blueprint intact.
	var payload := canonical
	var images: Dictionary={}
	if underlay.texture:
		images.section_underlay=underlay.snapshot()
	if profile_underlay.texture:
		images.profile_underlay=profile_underlay.snapshot()
	if StormComparison.valid_reference(storm_reference):
		images.storm_reference=storm_reference
	if not images.is_empty():
		payload=canonical.left(canonical.rfind("}"))+", "+JSON.stringify(images,"",true,true).substr(1)
	var written := f.store_string(payload)
	f.flush()
	var success := written and f.get_error()==OK
	f.close()
	if not success:
		_status.text="Ошибка записи проекта"
		return false
	project_path=path
	preload("res://scripts/menu_hull_card.gd").remember(hull)
	_status.text = "Сохранено: %s (%d байт)" % [path, payload.to_utf8_buffer().size()]
	return true


func load_from(path: String) -> bool:
	if not FileAccess.file_exists(path):
		_status.text = "Файл не найден: %s" % path
		return false
	if not load_json(FileAccess.get_file_as_string(path)):
		return false
	project_path=path
	preload("res://scripts/menu_hull_card.gd").remember(hull)
	return true

func _save_project(path: String) -> void:
	if save_to(path) and bench.visible and DisplayServer.get_name()!="headless":
		await RenderingServer.frame_post_draw
		var picture := bench.stage.viewport.get_texture().get_image()
		if picture and picture.save_png(path.get_basename()+".preview.png")!=OK:
			_status.text="Чертёж сохранён, ошибка записи превью"


func _save_dialog() -> void:
	var d := ProjectFileDialog.create(FileDialog.FILE_MODE_SAVE_FILE, PackedStringArray(["*.json ; Чертежи JSON"]))
	d.title="Сохранить как"
	d.current_path=ProjectSettings.globalize_path(project_path if project_path!="" else "user://blueprint.json")
	d.file_selected.connect(func(path: String):
		_save_project(path)
		d.queue_free())
	d.canceled.connect(func(): d.queue_free())
	add_child(d)
	d.popup_centered(Vector2i(720, 480))


func _load_dialog() -> void:
	var d := ProjectFileDialog.create(FileDialog.FILE_MODE_OPEN_FILE, PackedStringArray(["*.json ; Чертежи JSON"]))
	d.file_selected.connect(func(path: String): load_from(path); d.queue_free())
	d.canceled.connect(func(): d.queue_free())
	add_child(d)
	d.popup_centered(Vector2i(720, 480))


# ---------------- проба и передача в симуляцию ----------------

## «Проба 60 с»: динамический прогон чертежа в живом мире (Simpson, демпфирование
## greybox) — осадка/GM/хеш после N тиков. Мир статических отчётов не затрагивает.
func run_probe(seconds: float) -> Dictionary:
	if ship == null:
		return {"ok": false}
	if design.is_empty():
		refresh_panel()
	if design.is_empty() or canonical == "":
		_probe_label.text = "Проба: чертёж невалиден"
		return {"ok": false}
	if not ship.load_design(canonical) or not ship.attach_build():
		_probe_label.text = "Проба: " + ship.last_error()
		return {"ok": false}
	var ticks := int(round(seconds * 120.0))
	ship.advance_ticks(ticks)
	var hydro = JSON.parse_string(ship.hydro_report())
	var state = JSON.parse_string(ship.state_report())
	var res := {
		"ok": true, "draft": hydro.draft_m, "gm": hydro.gm_m,
		"tick": state.tick, "hash": ship.state_hash(),
	}
	_probe_label.text = "Проба %.0f с: осадка %.3f м · GM %.3f м · tick %d · hash %s" % [
		seconds, res.draft, res.gm, res.tick, res.hash]
	return res


## Передача чертежа в greybox-сцену: проектная масса/KG + канонический JSON.
func handoff_to_simulation(walk := false, slipway := false, port := false, storm := false, shoal := false, free_sail := false, initial_water := {}) -> void:
	_refresh_timer.stop()
	refresh_panel()
	if canonical == "" or design.is_empty():
		_status.text = "В симуляцию — " + bench.status.text
		return
	if not ship.load_design(canonical) or not ship.attach_build():
		_status.text = "Проверьте проект — " + ship.last_error()
		return
	var image := underlay.snapshot()
	var side_image := profile_underlay.snapshot()
	var result := TrialSession.launch(canonical, walk,deck_panel.index if not deck_panel.applying_new else -1,slipway,port,storm,shoal,free_sail)
	if result == OK:
		TrialSession.initial_water=initial_water
		TrialSession.section_image=image
		TrialSession.profile_image=side_image
		TrialSession.storm_reference=storm_reference.duplicate(true)
		TrialSession.project_path=project_path
	else:
		_status.text = error_string(result)


func _confirm_main_menu() -> void:
	var dialog := ConfirmationDialog.new()
	dialog.title = "Возврат в меню"
	dialog.dialog_text = "Несохранённые изменения чертежа будут потеряны. Продолжить?"
	dialog.confirmed.connect(func(): get_tree().change_scene_to_file("res://scenes/main_menu.tscn"))
	dialog.confirmed.connect(dialog.queue_free)
	dialog.canceled.connect(dialog.queue_free)
	add_child(dialog)
	dialog.popup_centered()
