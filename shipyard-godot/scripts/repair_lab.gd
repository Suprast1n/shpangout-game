extends "res://scripts/paired_lab.gd"

var jobs := preload("res://scripts/panel_jobs.gd").new()
var graphs := false
var stopped_on_leak := false

func _init() -> void:
	trial_script = preload("res://scripts/repair_trial.gd")
	desk = preload("res://scripts/repair_plot.gd").new()
	previous = "res://scenes/fatigue_lab.tscn"
	speeds = [1., 4., 8., 16.]
	rate_names = ["×1", "×4", "×8", "×16"]
	speed = 2
	stop_ticks = 154 * RATE
	step_ticks = 420
	step_title = "Шаг 3,5 с"
	view_title = "Графики"
	gate_titles = ["Пауза при течи · выкл", "Пауза при течи · вкл"]
	gate.tooltip_text = "Остановить время при первом прорыве на вашей барже, чтобы отдать приказы."

func _ready() -> void:
	super()
	var chain := Button.new()
	button(chain, "Цепная авария", 360, 32, 173)
	chain.pressed.connect(func(): get_tree().change_scene_to_file("res://scenes/seam_lab.tscn"))
	button(jobs.shore, "", 840, 322, 305)
	button(jobs.patch, "", 840, 376, 305, true)
	jobs.changed.connect(refresh)
	refresh()

func switch_variant() -> void:
	variant = not variant
	gate.text = gate_titles[int(variant)]

func toggle_view() -> void:
	graphs = not graphs
	view.text = "Схема" if graphs else view_title
	refresh()

func restart() -> void:
	stopped_on_leak = false
	jobs.notice = ""
	super()

func advance(count: int) -> void:
	if not variant or not running or trials[1].through >= 0. or not error.is_empty():
		super.advance(count)
		return
	for _i in mini(count, stop_ticks - ticks):
		super.advance(1)
		if not running:
			break
		if trials[1].through >= 0.:
			stopped_on_leak = true
			running = false
			fraction = 0.
			break

func refresh() -> void:
	if error.is_empty():
		var live = trials[1]
		jobs.refresh(live.ship, live.index, ticks >= stop_ticks)
	if running:
		stopped_on_leak = false
	super()
