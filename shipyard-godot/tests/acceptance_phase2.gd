extends SceneTree
## Headless-приёмка Фазы 2 (PACKAGE-001). Запуск:
##   godot --headless --path shipyard-godot --script res://tests/acceptance_phase2.gd
## Требует собранный мост (bin/libshipyard_gdext.so). Проверяет критерии PACKAGE-001
## без GUI: осадка, детерминизм, меш, наружные нормали, GM.

func _init() -> void:
	var ok := true
	var json := FileAccess.get_file_as_string("res://blueprints/barge.json")
	var ship = ClassDB.instantiate("ShipSim")
	if ship == null:
		printerr("FAIL: класс ShipSim не найден — GDExtension не загружен (собери мост).")
		quit(1)
		return
	if not ship.load_blueprint(json, 123000.0, 1.5):
		printerr("FAIL load_blueprint: ", ship.last_error())
		quit(1)
		return

	# 1. Начальная осадка = m/(ρLB) = 1.000 м.
	var d0: float = ship.draft()
	ok = ok and abs(d0 - 1.0) < 1e-6
	print("draft0 = %.6f м (эталон 1.0)" % d0)

	# 2. Осадка держится 60 с модельного времени с ошибкой < 1 см.
	ship.advance_seconds(60.0)
	var d60: float = ship.draft()
	ok = ok and abs(d60 - 1.0) < 0.01
	print("draft60 = %.6f м (эталон 1.0 ±0.01)" % d60)

	# 3. Детерминизм: два независимых прогона → идентичный state_hash и tick.
	var h1: String = ship.state_hash()
	var t1: int = ship.tick()
	ship.load_blueprint(json, 123000.0, 1.5)
	ship.advance_seconds(60.0)
	var h2: String = ship.state_hash()
	ok = ok and (h1 == h2)
	ok = ok and (t1 == ship.tick())
	ok = ok and (t1 == 7200)  # 60 с × 120 тиков/с
	print("hash run1 = %s" % h1)
	print("hash run2 = %s (должны совпасть)" % h2)
	print("tick = %d (эталон 7200)" % t1)

	# 4. Меш из лофта: 11 шпангоутов × 24 сэмпла = 264 вершины, 1 поверхность.
	var mesh = ship.build_mesh(24)
	ok = ok and (mesh != null)
	if mesh != null:
		ok = ok and (mesh.get_surface_count() == 1)
		var arrays = mesh.surface_get_arrays(0)
		var verts = arrays[Mesh.ARRAY_VERTEX]
		var norms = arrays[Mesh.ARRAY_NORMAL]
		ok = ok and (verts.size() == 11 * 24)
		print("mesh vertices = %d (эталон 264)" % verts.size())
		# 5. Наружные нормали: dot(n, v − center) > 0 для подавляющего большинства.
		var center := Vector3.ZERO
		for v in verts:
			center += v
		center /= verts.size()
		var outward := 0
		for i in range(verts.size()):
			if (norms[i] as Vector3).dot((verts[i] as Vector3) - center) > 0.0:
				outward += 1
		var frac := float(outward) / float(verts.size())
		ok = ok and (frac > 0.95)
		print("outward normal fraction = %.3f (эталон >0.95)" % frac)

	# 6. GM из hydro_report = KB + BM − KG = 0.5 + 3.0 − 1.5 = 2.0 м.
	var hydro = JSON.parse_string(ship.hydro_report())
	if typeof(hydro) == TYPE_DICTIONARY:
		var gm: float = hydro.get("gm_m", 0.0)
		ok = ok and abs(gm - 2.0) < 1e-3
		print("GM = %.4f м (эталон 2.0)" % gm)
	else:
		ok = false
		printerr("FAIL: hydro_report не парсится")

	ship.free()
	print("ACCEPTANCE PHASE 2: ", "PASS" if ok else "FAIL")
	quit(0 if ok else 1)
