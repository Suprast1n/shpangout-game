extends Node
## Одинаковое волнение, затем свободное затухание. Ни хода, ни повреждений.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("SEAKEEPING: ", label, " ", value)
	ok = ok and value

func rms(total: Vector3, n: float) -> Vector3:
	return Vector3(sqrt(total.x / n), sqrt(total.y / n), sqrt(total.z / n))

func measure(ship: Node, design: String, label: String) -> float:
	if not ship.load_trial_design(design) or not ship.set_coupled_water(true):
		check(false, ship.last_error())
		return 0.0
	var initial: Dictionary = JSON.parse_string(ship.state_report())
	var periods: PackedFloat64Array = ship.seakeeping_report()
	if periods.size() != 4 or not ship.set_directed_spectrum("jonswap", 18.0, 125000.0, 42, 120.0):
		check(false, "Недоступны периоды или волны")
		return 0.0
	print(label, " Tz, Tφ, Tθ (с), масса (кг) ", periods)
	var storm := Vector3.ZERO
	var early := Vector3.ZERO
	var late := Vector3.ZERO
	for i in 800:
		if i == 400:
			ship.clear_wave_field()
			ship.set_calm()
		ship.advance_ticks(12)
		var state: Dictionary = JSON.parse_string(ship.state_report())
		var delta := Vector3(state.heel_deg - initial.heel_deg, state.trim_deg - initial.trim_deg,
			state.position[2] - initial.position[2])
		if i < 400:
			storm += delta * delta
		elif i < 500:
			early += delta * delta
		elif i >= 700:
			late += delta * delta
	storm = rms(storm, 400.0)
	early = rms(early, 100.0)
	late = rms(late, 100.0)
	print(label, " СКЗ крена (°), дифферента (°), подъёма (м), 0–40 / 40–50 / 70–80 с ",
		storm, " / ", early, " / ", late)
	check(storm.is_finite() and storm.x > 0.1 and storm.y > 0.1 and storm.z > 0.01,
		label + " реагирует на волнение по трём осям")
	check(late.x < early.x and late.y < early.y * 0.2 and late.z < early.z * 0.2,
		label + " свободная качка затухает")
	return periods[1]

func exercise() -> void:
	var ship = ClassDB.instantiate("ShipSim")
	add_child(ship)
	ship.process_mode = Node.PROCESS_MODE_DISABLED
	var boat := measure(ship, FileAccess.get_file_as_string("res://blueprints/shaped_demo.json"), "Катер")
	var liner := measure(ship, ship.preset_json("Лайнер · 270 м"), "Лайнер")
	check(liner > boat and boat > 0.0, "у лайнера длиннее период бортовой качки")
	print("ACCEPTANCE SEAKEEPING: ", "PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)
