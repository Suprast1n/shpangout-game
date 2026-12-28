extends SceneTree
## Запускается через tools/deck_sweep.py. Сцену и чертёж не изменяет.

func _initialize() -> void:
	run.call_deferred()

func run() -> void:
	var ship = ClassDB.instantiate("ShipSim")
	root.add_child(ship)
	ship.process_mode = Node.PROCESS_MODE_DISABLED
	var design := FileAccess.get_file_as_string("res://blueprints/cargo_steamer.json")
	for path in OS.get_cmdline_user_args():
		if not ship.load_trial_design(design) or not ship.attach_build() or not ship.set_coupled_water(true):
			push_error(ship.last_error())
			quit(1)
			return
		if path.get_file() == "net.json":
			var file := FileAccess.open(path, FileAccess.WRITE)
			if not file:
				quit(1)
				return
			file.store_string(JSON.parse_string(ship.trial_save()).recipe.flooding_json)
			file.close()
			continue
		if not ship.attach_flooding(FileAccess.get_file_as_string(path)):
			push_error(ship.last_error())
			quit(1)
			return
		ship.advance_ticks(120)
		var hatch: int = JSON.parse_string(ship.working_hold_report()).hatches[0].index
		if not ship.order_opening(hatch, true, 0.) or not ship.set_directed_spectrum("jonswap", 26., 500000., 235, 90.):
			quit(1)
			return
		var ten := 0
		var cube := 0
		var passed := 0.
		var error := 0.
		for tick in range(1, 721):
			ship.advance_ticks(1)
			passed += ship.deck_water_report()[8] / 120.
			error = maxf(error, absf(ship.flood_volume_m3() - ship.deck_water_m3() - passed))
			if not ten and passed >= 0.01:
				ten = tick
			if not cube and passed >= 1.:
				cube = tick
		print("SWEEP ", path.get_file(), " ", ship.compartment_count(), " ", ten, " ", cube,
			" ", passed, " ", error, " ", ship.state_hash())
		if error > 1e-8 or ten == 0 or cube <= ten or not is_finite(passed):
			quit(1)
			return
	quit()
