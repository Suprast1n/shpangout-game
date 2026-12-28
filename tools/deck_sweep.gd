extends SceneTree
## Штатный расчёт штормового прохода. Чертёж не меняется.
## python3 tools/deck_sweep.py [--standard] [--timing | --trace]

func _initialize() -> void:
	run.call_deferred()

func run() -> void:
	var ship = ClassDB.instantiate("ShipSim")
	root.add_child(ship)
	ship.process_mode = Node.PROCESS_MODE_DISABLED
	var design := FileAccess.get_file_as_string("res://blueprints/cargo_steamer.json")
	var timing := OS.get_cmdline_user_args().has("--timing")
	var trace := OS.get_cmdline_user_args().has("--trace")
	var standard := OS.get_cmdline_user_args().has("--standard")
	var variants := [1, 4, 8, 8, 4, 1] if timing else [1, 2, 4, 8, 0]
	if standard:
		variants = [0]
	var hashes := {}
	var sizes := {}
	var previous := PackedFloat64Array()
	for parts in variants:
		if not ship.load_trial_design(design):
			push_error(ship.last_error())
			quit(1)
			return
		var loaded: bool = ship.attach_build() if parts == 0 else ship.attach_deck_probe(parts)
		if not loaded or not ship.set_coupled_water(true):
			push_error(ship.last_error())
			quit(1)
			return
		ship.advance_ticks(120)
		var hatch: int = JSON.parse_string(ship.working_hold_report()).hatches[0].index
		if not ship.order_opening(hatch, true, 0.) or not ship.set_directed_spectrum("jonswap", 26., 500000., 235, 90.):
			quit(1)
			return
		var key: int = 4 if parts == 0 else parts
		if timing:
			# В штатном рейсе выделяем полусекундные интервалы, чтобы
			# среднее за весь шторм не скрывало нагрузку при ударе струи.
			var batch := 60 if standard else 720
			var total_us := 0
			for tick in range(batch, 721, batch):
				var start := Time.get_ticks_usec()
				var advanced: int = ship.advance_ticks(batch)
				var dt := Time.get_ticks_usec() - start
				if advanced != batch:
					push_error("Расчёт шторма прерван")
					quit(1)
					return
				total_us += dt
				if standard:
					print("WINDOW ", tick, " ", dt / (1000. * batch), " ", ship.falling_water_sample()[0])
			print("TIMING ", key, " ", total_us / 720000., " ms/tick ", ship.state_hash())
		else:
			var volumes := PackedFloat64Array()
			var ten := 0
			var cube := 0
			var passed := 0.
			var error := 0.
			for tick in range(1, 721):
				ship.advance_ticks(1)
				if tick == 180 and key > 1 and not continuous_surface(ship, key):
					push_error("Разрыв поверхности у люка")
					quit(1)
					return
				var flow: float = ship.deck_water_report()[8]
				passed += flow / 120.
				if parts > 0:
					volumes.append(passed)
				if trace and standard:
					print("TRACE ", parts, " ", tick, " ", flow, " ", passed, " ", ship.state_hash())
				elif trace and parts > 0:
					print("TRACE ", parts, " ", tick, " ", flow, " ", passed)
				error = maxf(error, absf(ship.flood_volume_m3() - ship.deck_water_m3() - passed))
				if not ten and passed >= 0.01:
					ten = tick
				if not cube and passed >= 1.:
					cube = tick
			print("SWEEP ", parts, " ", ship.compartment_count(), " ", ten, " ", cube,
				" ", passed, " ", error, " ", ship.state_hash())
			if error > 1e-8 or ten == 0 or cube <= ten or not is_finite(passed):
				quit(1)
				return
			if parts > 0:
				if not previous.is_empty():
					compare_volumes(parts, previous, volumes)
				previous = volumes
		if hashes.has(key) and hashes[key] != ship.state_hash():
			push_error("Повтор рейса при том же шаге изменился")
			quit(1)
			return
		hashes[key] = ship.state_hash()
		sizes[key] = ship.compartment_count()
	if not standard and not timing and not (sizes[1] < sizes[2] and sizes[2] < sizes[4] and sizes[4] < sizes[8]):
		push_error("Уточнение пропущено")
		quit(1)
		return
	quit()

# Итоговые объёмы могут сблизиться даже при разном времени прихода
# волны. Сравниваем накопленный объём на каждом шаге двух расчётов.
func compare_volumes(parts: int, coarse: PackedFloat64Array, fine: PackedFloat64Array) -> void:
	var peak := 0.
	var at := 0
	for i in fine.size():
		var diff := absf(fine[i] - coarse[i])
		if diff > peak:
			peak = diff
			at = i + 1
	print("DELTA ", parts >> 1, " ", parts, " ", peak, " ", at)

# Проверяем общие рёбра треугольников на внутренних стыках уточнённой
# полосы. В координатах Godot высота — Y, поперечная координата — Z.
func continuous_surface(ship, count: int) -> bool:
	var mesh: ArrayMesh = ship.flood_mesh()
	if mesh == null:
		return false
	var arrays := mesh.surface_get_arrays(0)
	var points: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var seams := {}
	var shared := 0
	var matched := {}
	for i in range(0, points.size(), 3):
		if uv[i].y != 5.0:
			continue
		var left := i
		var right := i + 2
		if points[left].x > points[right].x:
			left = i + 2
			right = i
		var a := points[left]
		var b := points[right]
		if a.x < 23.99 or b.x > 33.01 or a.x == b.x or a.z != b.z:
			continue
		var slot := (absf(a.z)-3.75) * count / 1.65
		if slot < 0.5 or slot > count - 0.5 or absf(slot-roundf(slot)) > 0.0001:
			continue
		var id := Vector3(a.x, b.x, a.z)
		var heights := Vector2(a.y, b.y)
		if seams.has(id):
			var prev: Array = seams[id]
			if not heights.is_equal_approx(prev[0]) or not normals[left].is_equal_approx(prev[1]) or not normals[right].is_equal_approx(prev[2]):
				return false
			shared += 1
			matched[roundi(slot)] = true
		else:
			seams[id] = [heights, normals[left], normals[right]]
	print("MESH ", count, "  shared edges ", shared)
	return matched.size() == count - 1
