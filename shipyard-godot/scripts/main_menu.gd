extends Control

const Appearance := preload("res://scripts/player_appearance.gd")
const AppearanceDialog := preload("res://scripts/appearance_dialog.gd")
var appearance: Control

const ProjectFileDialog := preload("res://scripts/project_file_dialog.gd")

func _ready() -> void:
	_apply_sheet_style()
	_refresh_appearance()
	%Appearance.pressed.connect(_show_appearance)
	resized.connect(_fit_sheet)
	_fit_sheet()
	TrialSession.reset()
	%Status.text = TrialSession.notice
	TrialSession.notice = ""
	%Resume.disabled = not FileAccess.file_exists(TrialSession.save_path)
	%Resume.pressed.connect(_resume)
	%Compare.pressed.connect(func():
		var result := TrialSession.launch_comparison()
		if result != OK:
			%Status.text = error_string(result))
	%Ladoga.pressed.connect(func():
		var result:=TrialSession.enter_editor("", "")
		if result==OK:
			TrialSession.new_project=false
		else:
			%Status.text=error_string(result))
	%Build.pressed.connect(_enter_editor.bind("", ""))
	%OpenProject.pressed.connect(_choose_project)
	%WakeLab.pressed.connect(_open_scene.bind("res://scenes/wake_lab.tscn"))
	%BreachLab.pressed.connect(_open_scene.bind("res://scenes/breach_lab.tscn"))
	%Sandbox.pressed.connect(_open_scene.bind("res://scenes/damage_control.tscn"))
	%Promenade.pressed.connect(_open_scene.bind("res://scenes/promenade_trial.tscn"))
	%Exit.pressed.connect(func(): get_tree().quit())
	%Ladoga.grab_focus()


func _fit_sheet() -> void:
	var compact := size.x<860
	%Blueprint.visible=not compact
	$Sheet.offset_left=25.0 if compact else 42.0
	$Sheet.offset_right=-25.0 if compact else -42.0


func _refresh_appearance() -> void:
	var label: String=Appearance.KITS[Appearance.current()].name
	%Profile.text="ФОРМА   /   "+label
	%Appearance.tooltip_text="Выбрано: "+label


func _show_appearance() -> void:
	if not is_instance_valid(appearance):
		appearance=AppearanceDialog.new()
		appearance.selected.connect(_refresh_appearance)
		add_child(appearance)
		appearance.visibility_changed.connect(func():
			if not appearance.visible:
				%Appearance.grab_focus())
	appearance.open()


func _apply_sheet_style() -> void:
	var colors := Gradient.new()
	colors.set_color(0,Color("#0e1c29"))
	colors.set_color(1,Color("#173346"))
	var texture := GradientTexture2D.new()
	texture.gradient=colors
	texture.fill_from=Vector2(0.03,0.12)
	texture.fill_to=Vector2(0.96,0.75)
	$Background.texture=texture
	var palette := Theme.new()
	palette.default_font_size=16
	palette.set_color("font_color","Label",Color("#f0e5cf"))
	palette.set_color("font_color","Button",Color("#e4e0d6"))
	palette.set_color("font_hover_color","Button",Color("#ffffff"))
	palette.set_color("font_disabled_color","Button",Color("#6f8391"))
	palette.set_stylebox("normal","Button",_enamel("#182c3a","#334c5a"))
	palette.set_stylebox("hover","Button",_enamel("#294857","#ac7c5e"))
	palette.set_stylebox("pressed","Button",_enamel("#305266","#d5976a"))
	palette.set_stylebox("disabled","Button",_enamel("#142532","#263c48"))
	var focus := _enamel("#00000000","#b68162")
	focus.draw_center=false
	focus.set_border_width_all(2)
	palette.set_stylebox("focus","Button",focus)
	theme=palette
	var primary := _enamel("#2a4554","#55727e")
	primary.border_color=Color("#d89d77")
	primary.border_width_left=4
	%Ladoga.add_theme_stylebox_override("normal",primary)


func _enamel(tint: String, edge: String) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color=Color(tint)
	style.border_color=Color(edge)
	style.set_border_width_all(1)
	style.set_corner_radius_all(3)
	style.content_margin_left=15
	style.content_margin_right=12
	style.content_margin_top=5
	style.content_margin_bottom=5
	return style

func _open_scene(path: String) -> void:
	var result := get_tree().change_scene_to_file(path)
	if result != OK:
		%Status.text = "Не удалось открыть сцену: %s" % error_string(result)

func _resume() -> void:
	var result := TrialSession.resume_trial()
	if result != OK:
		%Status.text = "Сохранение повреждено" if result == ERR_FILE_CORRUPT else error_string(result)


func _choose_project() -> void:
	var dialog := ProjectFileDialog.create(FileDialog.FILE_MODE_OPEN_FILE, PackedStringArray(["*.json ; Проекты «Шпангоута»"]))
	dialog.file_selected.connect(func(path: String):
		dialog.queue_free()
		_open_project(path))
	dialog.canceled.connect(dialog.queue_free)
	add_child(dialog)
	dialog.popup_centered(Vector2i(720, 480))


func _open_project(path: String) -> void:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		%Status.text = "Не удалось открыть выбранный файл."
		return
	if file.get_length() > TrialSession.MAX_BYTES:
		%Status.text = "Файл проекта слишком большой."
		file.close()
		return
	var json := file.get_as_text()
	file.close()
	var ship = ClassDB.instantiate("ShipSim")
	if ship == null:
		%Status.text = "Редактор недоступен: не загрузилось ядро игры."
		return
	var valid: bool = ship.validate_blueprint(json)
	var reason: String = ship.last_error()
	ship.free()
	if not valid:
		%Status.text = "Не удалось открыть проект: " + reason
		return
	_enter_editor(json, path)


func _enter_editor(json: String, path: String) -> void:
	var result := TrialSession.enter_editor(json, path)
	if result != OK:
		%Status.text = "Не удалось открыть редактор: %s" % error_string(result)
