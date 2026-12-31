extends "res://scripts/paired_lab.gd"

func _init() -> void:
	trial_script = preload("res://scripts/fatigue_trial.gd")
	camera_script = preload("res://scripts/fatigue_section.gd")
	desk = preload("res://scripts/fatigue_plot.gd").new()
	previous = "res://scenes/strike_lab.tscn"
	speeds = [1.,4.,8.]
	rate_names = ["×1","×4","×8"]
	speed = 1
	stop_ticks = 91*RATE
	step_ticks = 420
	step_title = "Шаг 3,5 с"
	view_title = "Срез шва"
	gate_titles = ["Вернуть волну","Перейти в штиль"]
	gate.tooltip_text = "Заново провести оба опыта с тем же запасом воды и другим волнением."
	yard.tooltip_text = "Открыть сухую баржу на верфи. Исходный дефект относится только к испытанию."

func _ready() -> void:
	super()
	var repairs := Button.new()
	button(repairs, "Аварийный ремонт", 333, 32, 200)
	repairs.pressed.connect(func(): get_tree().change_scene_to_file("res://scenes/repair_lab.tscn"))
