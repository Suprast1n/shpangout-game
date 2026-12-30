extends "res://scripts/paired_lab.gd"

const STOP := 3*RATE
var opened: bool:
	get: return variant

func _init() -> void:
	trial_script = preload("res://scripts/squeeze_trial.gd")
	camera_script = preload("res://scripts/squeeze_hold.gd")
	desk = preload("res://scripts/squeeze_plot.gd").new()
	stop_ticks = STOP
	gate_titles = ["Открыть дверь","Закрыть дверь"]
	gate.tooltip_text = "Повторить оба спуска с другим положением двери."

func _ready() -> void:
	super()
	var strike := Button.new()
	button(strike,"Удар волны",374,32,158)
	strike.pressed.connect(func():get_tree().change_scene_to_file("res://scenes/strike_lab.tscn"))
