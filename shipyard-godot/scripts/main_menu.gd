extends Control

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
	%Build.pressed.connect(_open_scene.bind("res://scenes/editor.tscn"))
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
