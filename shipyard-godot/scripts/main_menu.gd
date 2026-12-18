extends Control

const ProjectFileDialog := preload("res://scripts/project_file_dialog.gd")

func _ready() -> void:
	TrialSession.reset()
	%Status.text = TrialSession.notice
	TrialSession.notice = ""
	%Resume.disabled = not FileAccess.file_exists(TrialSession.save_path)
	%Resume.pressed.connect(_resume)
	%Compare.pressed.connect(func():
		var result := TrialSession.launch_comparison()
		if result != OK:
			%Status.text = error_string(result))
	%Build.pressed.connect(_enter_editor.bind("", ""))
	%OpenProject.pressed.connect(_choose_project)
	%Sandbox.pressed.connect(_open_scene.bind("res://scenes/damage_control.tscn"))
	%Exit.pressed.connect(func(): get_tree().quit())
	%Build.grab_focus()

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
