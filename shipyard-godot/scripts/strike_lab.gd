extends "res://scripts/paired_lab.gd"

func _init() -> void:
	trial_script = preload("res://scripts/strike_trial.gd")
	camera_script = preload("res://scripts/strike_hold.gd")
	desk = preload("res://scripts/strike_plot.gd").new()
	previous = "res://scenes/squeeze_lab.tscn"
	speed = 2
	stop_ticks = 9*RATE
	gate_titles = ["Вернуть профиль 2 мм","Усилить до 3 мм"]
	gate.tooltip_text = "Заново провести оба опыта с другой толщиной профиля стойки №5."

func _ready() -> void:
	super()
	var fatigue := Button.new()
	button(fatigue,"Усталость шва",356,32,177)
	fatigue.pressed.connect(func():get_tree().change_scene_to_file("res://scenes/fatigue_lab.tscn"))
