extends Control

func _ready() -> void:
	TrialSession.reset()
	%Build.pressed.connect(_open_scene.bind("res://scenes/editor.tscn"))
	%Sandbox.pressed.connect(_open_scene.bind("res://scenes/damage_control.tscn"))
	%Exit.pressed.connect(func(): get_tree().quit())
	%Build.grab_focus()

func _open_scene(path: String) -> void:
	var result := get_tree().change_scene_to_file(path)
	if result != OK:
		%Status.text = "Не удалось открыть сцену: %s" % error_string(result)
