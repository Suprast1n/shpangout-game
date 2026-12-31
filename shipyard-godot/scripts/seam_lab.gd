extends "res://scripts/paired_lab.gd"

var length_menu := OptionButton.new()

func _init() -> void:
	trial_script = preload("res://scripts/seam_trial.gd")
	camera_script = preload("res://scripts/seam_hold.gd")
	desk = preload("res://scripts/seam_plot.gd").new()
	previous = "res://scenes/repair_lab.tscn"
	speeds = [.25, 1., 2.]
	rate_names = ["×0,25", "×1", "×2"]
	speed = 1
	stop_ticks = 21 * RATE
	gate_titles = ["Вернуть стойку 2 мм", "Усилить до 3 мм"]
	gate.tooltip_text = "Заново провести оба опыта, изменив толщину профиля только у стойки №6."

func _ready() -> void:
	super()
	button(length_menu, "", 321, 32, 212)
	length_menu.alignment = HORIZONTAL_ALIGNMENT_CENTER
	length_menu.tooltip_text = "Заново провести опыт с другой длиной трещины под тем же пластырем."
	for mm in [120, 240, 300, 360, 420]:
		length_menu.add_item("Трещина %d мм" % mm, mm)
	length_menu.select(length_menu.get_item_index(trials[1].crack_mm))
	length_menu.item_selected.connect(func(index: int):
		trials[1].crack_mm = length_menu.get_item_id(index)
		restart())
