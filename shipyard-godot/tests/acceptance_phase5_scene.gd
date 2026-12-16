extends Node
## ПАКЕТ 010 (Фаза 5): приёмка прочности/разлома/обломков/«чёрного ящика»/replay.
## Канон — scene-mode (ADR-0006): godot --headless --path shipyard-godot
##   res://tests/acceptance_phase5.tscn
## Часть A: ослабленный корпус + концевой груз → разрыв ТОЛЬКО в слабой зоне →
## обломки (самостоятельные тела) → вода через срезы → самописец и эпюры.
## Часть B: целая баржа + пробоина/приказы/груз/волна → GM со свободными
## поверхностями в hydro_report → replay-сверка всех тиков сессии.
## Детерминизм: два полных прогона → идентичные state_hash на каждом чекпоинте.
## Числа сценария A защищены тестом ядра phase5_breakup_scenario_simpson.

func _ready() -> void:
	var ship = ClassDB.instantiate("ShipSim")
	if ship == null:
		printerr("FAIL: ShipSim not found - GDExtension not loaded")
		get_tree().quit(1)
		return
	var bjson := FileAccess.get_file_as_string("res://blueprints/barge.json")
	var wjson := FileAccess.get_file_as_string("res://blueprints/barge_weak.json")
	var fjson := FileAccess.get_file_as_string("res://blueprints/barge_flooding.json")
	var cjson := FileAccess.get_file_as_string("res://blueprints/barge_cargo_end.json")
	var r1 := run_scenario(ship, bjson, wjson, fjson, cjson, true)
	var r2 := run_scenario(ship, bjson, wjson, fjson, cjson, false)
	var ok: bool = r1.ok and r2.ok
	ok = ok and expect(r1.hashes == r2.hashes, "детерминизм: хеши двух прогонов различаются")
	if r1.hashes == r2.hashes:
		print("determinism: %d checkpoints identical" % r1.hashes.size())
	ship.free()
	print("ACCEPTANCE PHASE 5: ", "PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)

func expect(cond: bool, msg: String) -> bool:
	if not cond:
		printerr("FAIL: " + msg)
	return cond

func near(a: float, b: float, tol: float) -> bool:
	return absf(a - b) <= tol

func run_scenario(ship, bjson: String, wjson: String, fjson: String, cjson: String, verbose: bool) -> Dictionary:
	var ok := true
	var hashes: Array = []

	# ---------- Часть A: прочность → разлом → обломки ----------
	ok = ok and expect(ship.load_blueprint(wjson, 123000.0, 1.5), "load_blueprint (слабый корпус)")
	ok = ok and expect(near(ship.draft(), 1.0, 1e-6), "осадка до затопления = 1.0")
	ok = ok and expect(ship.attach_flooding(fjson), "attach_flooding: " + ship.last_error())
	# Негатив: битый JSON грузов не должен терять мир.
	var h0: String = ship.state_hash()
	ok = ok and expect(not ship.attach_structure("{не json"), "битый JSON грузов отвергнут")
	ok = ok and expect(ship.state_hash() == h0, "битый attach_structure не изменил мир")
	ok = ok and expect(not ship.attach_structure('[{"x": 0.0, "force_n": 1e309}]'),
		"бесконечная сила отвергнута")
	ok = ok and expect(ship.attach_structure(cjson), "attach_structure: " + ship.last_error())
	ok = ok and expect(ship.has_structure(), "has_structure")
	ok = ok and expect(not ship.breakup_enabled(), "разлом до enable_breakup выключен")
	ok = ok and expect(ship.enable_breakup(), "enable_breakup")
	ok = ok and expect(ship.breakup_enabled(), "breakup_enabled")
	ok = ok and expect(not ship.is_broken(), "до шага корпус цел")

	ship.advance_ticks(1)  # первый шаг: балка рвёт ослабленную зону
	var st = JSON.parse_string(ship.structural_report())
	ok = ok and expect(typeof(st) == TYPE_DICTIONARY, "structural_report — JSON")
	var crit_x: float = st.get("critical_x_m", 999.0)
	ok = ok and expect(absf(crit_x) <= 1.0 + 1e-9,
		"критическая станция в слабой зоне (x = %.2f)" % crit_x)
	var n_rup := 0
	for d in st.get("damage", []):
		if d == "ruptured":
			n_rup += 1
	ok = ok and expect(n_rup >= 1, "есть разрывы сечения")
	ok = ok and expect(ship.is_broken(), "корпус разломлен")
	var n_frag: int = ship.debris_count()
	ok = ok and expect(n_frag >= 2 and n_frag <= 4, "обломков 2..4 (получено %d)" % n_frag)
	hashes.append(ship.state_hash())

	var debris = JSON.parse_string(ship.debris_report())
	ok = ok and expect(typeof(debris) == TYPE_ARRAY, "debris_report — JSON-массив")
	ok = ok and expect(debris.size() == n_frag, "debris_report по числу фрагментов")
	var sum_mass := 0.0
	var x_lo: float = debris[0].get("x_min_m", 0.0)
	var x_hi: float = debris[-1].get("x_max_m", 0.0)
	ok = ok and expect(near(x_lo, -10.0, 1e-9) and near(x_hi, 10.0, 1e-9),
		"обломки покрывают корпус −10..10")
	for i in range(debris.size()):
		var fr: Dictionary = debris[i]
		sum_mass += fr.get("mass_t", 0.0)
		ok = ok and expect(fr.get("mass_t", 0.0) > 0.0, "масса фрагмента > 0")
		if i > 0:
			ok = ok and expect(near(debris[i - 1].get("x_max_m", 0.0), fr.get("x_min_m", 0.0), 1e-9),
				"границы фрагментов без дыр")
	ok = ok and expect(sum_mass > 100.0, "суммарная сухая масса обломков сохранена (>100 т)")
	# Меши и трансформы обломков — для рендера.
	ok = ok and expect(ship.debris_mesh(0, 12) != null, "debris_mesh(0) построен")
	ok = ok and expect(ship.debris_mesh(99, 12) == null, "debris_mesh(99) = null")
	ok = ok and expect(ship.debris_mesh(-1, 12) == null, "debris_mesh(−1) = null")
	var tr0: Transform3D = ship.debris_transform(0)
	ok = ok and expect(tr0.origin.is_finite(), "debris_transform(0) конечен")
	ok = ok and expect(ship.debris_transform(99) == Transform3D.IDENTITY, "debris_transform(99) = identity")

	ship.advance_ticks(600)  # t = 5 с: срезы открыты морю, обломки принимают воду
	debris = JSON.parse_string(ship.debris_report())
	var water_sum := 0.0
	for fr in debris:
		water_sum += fr.get("total_water_m3", 0.0)
	ok = ok and expect(water_sum > 0.0, "обломки принимают воду через срезы (t=5)")
	ok = ok and expect(ship.tick() == 601, "tick A = 601")
	hashes.append(ship.state_hash())
	if verbose:
		print("A: fragments = %d, critical x = %.2f m, ruptures = %d" % [n_frag, crit_x, n_rup])
		print("A: debris water5s = %.3f m3, dry mass = %.2f t" % [water_sum, sum_mass])

	# «Чёрный ящик»: кадры каждого тика + события разлома + цепочка причин.
	var bb = JSON.parse_string(ship.blackbox_report())
	ok = ok and expect(typeof(bb) == TYPE_DICTIONARY, "blackbox_report — JSON")
	ok = ok and expect(bb.get("frames", []).size() == 601, "самописец: 601 кадр (шаг 1)")
	var kinds: Array = []
	for e in bb.get("events", []):
		kinds.append(e.get("kind", ""))
	ok = ok and expect("rupture" in kinds, "в ленте есть разрыв")
	ok = ok and expect("breakup" in kinds, "в ленте есть разлом")
	ok = ok and expect(str(bb.get("causal_chain", "")).contains("Цепочка причин"), "цепочка причин читаема")
	ok = ok and expect(ship.causal_chain().contains("обломков"), "causal_chain упоминает обломки")
	if verbose:
		print("A: blackbox frames = %d, events = %d" % [bb.get("frames", []).size(), bb.get("events", []).size()])

	# Кривая GZ и эпюры — данные для графиков «Почему это произошло?».
	var gz = JSON.parse_string(ship.gz_curve_report(60.0, 5.0))
	ok = ok and expect(typeof(gz) == TYPE_DICTIONARY, "gz_curve_report — JSON")
	ok = ok and expect(gz.get("heel_deg", []).size() == 13, "GZ: 13 точек 0..60°")
	ok = ok and expect(absf(gz.get("gz_m", [1.0])[0]) < 1e-9, "GZ(0) = 0")
	ok = ok and expect(gz.get("max_gz_m", 0.0) > 0.0, "max GZ > 0")
	ok = ok and expect(ship.gz_curve_report(0.0, 5.0) == "{}", "GZ: max_deg=0 отвергнут")
	ok = ok and expect(ship.last_error() != "", "GZ: last_error заполнен")

	# ---------- Часть B: GM свободных поверхностей + replay всей сессии ----------
	ok = ok and expect(ship.load_blueprint(bjson, 123000.0, 1.5), "reload (часть B)")
	ok = ok and expect(ship.attach_flooding(fjson), "attach_flooding (часть B)")
	ok = ok and expect(not ship.has_structure(), "новая сессия без прочности")
	ok = ok and expect(ship.replay_ticks() == 0, "запись replay начата с нуля")
	var br: int = ship.make_breach(1, 0.06, 0.0)
	ok = ok and expect(br == 2, "make_breach вернул индекс 2")
	ship.advance_ticks(3600)  # t = 30
	ok = ok and expect(ship.order_opening(0, false, -1.0), "приказ: дверь (5 с)")
	ship.advance_ticks(1201)  # t = 40.008: дверь закрыта на тике 4201
	var f = JSON.parse_string(ship.flooding_report())
	ok = ok and expect(not f.get("openings", [])[0].get("open", true), "дверь закрыта")
	ok = ok and expect(ship.order_pump(1, true, -1.0), "приказ: насос (10 с)")
	ship.advance_ticks(1201)  # t = 50.017: насос включён на тике 6002
	f = JSON.parse_string(ship.flooding_report())
	ok = ok and expect(f.get("pumps", [])[1].get("on", false), "насос включён")
	ship.shift_cargo(5000.0, 1.0)
	ship.set_wave(0.2, 20.0, 0.0)
	ship.advance_ticks(1198)  # t = 60
	ship.set_calm()
	ship.advance_ticks(600)  # t = 65 (тик 7800)
	ok = ok and expect(ship.tick() == 7800, "tick B = 7800")
	hashes.append(ship.state_hash())

	# ПАКЕТ 010: поправка свободных поверхностей ВНУТРИ hydro_report.
	var h = JSON.parse_string(ship.hydro_report())
	f = JSON.parse_string(ship.flooding_report())
	var gm: float = h.get("gm_m", 0.0)
	var gm_fluid: float = h.get("gm_fluid_m", 0.0)
	var fs: float = f.get("free_surface_loss_gm_m", 0.0)
	ok = ok and expect(fs > 0.0, "свободные поверхности есть (вода в отсеках)")
	ok = ok and expect(near(h.get("free_surface_loss_gm_m", 0.0), fs, 1e-9),
		"hydro_report.free_surface_loss совпадает с flooding_report")
	ok = ok and expect(near(gm_fluid, gm - fs, 1e-9),
		"gm_fluid = gm − ΔGM: %.6f vs %.6f − %.6f" % [gm_fluid, gm, fs])
	if verbose:
		print("B: gm_fluid = %.6f m (gm %.6f - fs %.6f)" % [gm_fluid, gm, fs])

	# Replay: все входы сессии (пробоина/приказы/груз/волна) воспроизводятся покадрово.
	ok = ok and expect(ship.replay_ticks() == 7800, "replay_ticks = 7800")
	var h_before: String = ship.state_hash()
	var v = JSON.parse_string(ship.replay_verify())
	ok = ok and expect(typeof(v) == TYPE_DICTIONARY, "replay_verify — JSON")
	ok = ok and expect(v.get("ok", false), "replay: хеши совпали на всех тиках (first_mismatch=%s)" % str(v.get("first_mismatch", null)))
	ok = ok and expect(v.get("ticks_compared", 0) == 7800, "replay: сверено 7800 тиков")
	ok = ok and expect(ship.state_hash() == h_before, "replay_verify не тронул живой мир")
	var log = JSON.parse_string(ship.replay_log())
	ok = ok and expect(typeof(log) == TYPE_DICTIONARY, "replay_log — JSON")
	ok = ok and expect(log.get("inputs", []).size() == 6,
		"replay: 6 входов (пробоина, 2 приказа, груз, 2 моря), получено %d" % log.get("inputs", []).size())
	ok = ok and expect(log.get("hashes", []).size() == 7800, "replay_log: 7800 хешей")
	if verbose:
		print("B: replay ok = %s, ticks = %d, inputs = %d" % [str(v.get("ok", false)), v.get("ticks_compared", 0), log.get("inputs", []).size()])

	# ---------- Негативные проверки сессии B ----------
	ok = ok and expect(not ship.attach_structure("{не json"), "битый JSON грузов отвергнут (B)")
	ok = ok and expect(ship.state_hash() == h_before, "негативные вызовы не изменили state_hash")
	ok = ok and expect(ship.debris_report() == "[]", "без разлома debris_report пуст")
	ok = ok and expect(ship.debris_mesh(0, 12) == null, "без разлома debris_mesh = null")
	ok = ok and expect(ship.structural_report() == "{}", "без прочности structural_report пуст")
	if verbose:
		print("C: negatives passed, hash stable %s" % h_before)
	return {"ok": ok, "hashes": hashes}
