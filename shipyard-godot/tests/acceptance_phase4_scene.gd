extends Node
## ПАКЕТ 009 (Фаза 4): приёмка Damage Control Console через gdext-мост.
## Канон — scene-mode (ADR-0006): godot --headless --path shipyard-godot
##   res://tests/acceptance_phase4.tscn
## Часть A: удар (эталон ПАКЕТА 003) → затопление → пластырь ×0.3 (Торричелли).
## Часть B: контролируемая пробоина → дверь (5 с) останавливает переток →
## насос (10 с) снижает дебит → контрзатопление (клапан, 90 с).
## Детерминизм: два полных прогона → идентичные state_hash на каждом чекпоинте.

const DT := 1.0 / 120.0
const IMPACT_POS := Vector3(0, 0.5, -3)   # оси Godot → корабельные (0, 3, 0.5)
const IMPACT_NRM := Vector3(0, 0, -1)     # наружная нормаль правого борта

func _ready() -> void:
	var ship = ClassDB.instantiate("ShipSim")
	if ship == null:
		printerr("FAIL: ShipSim not found - GDExtension not loaded")
		get_tree().quit(1)
		return
	var bjson := FileAccess.get_file_as_string("res://blueprints/barge.json")
	var fjson := FileAccess.get_file_as_string("res://blueprints/barge_flooding.json")
	var r1 := run_scenario(ship, bjson, fjson, true)
	var r2 := run_scenario(ship, bjson, fjson, false)
	var ok: bool = r1.ok and r2.ok
	ok = ok and expect(r1.hashes == r2.hashes, "детерминизм: хеши двух прогонов различаются")
	if r1.hashes == r2.hashes:
		print("determinism: %d checkpoints identical" % r1.hashes.size())
	ship.free()
	print("ACCEPTANCE PHASE 4: ", "PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)

func expect(cond: bool, msg: String) -> bool:
	if not cond:
		printerr("FAIL: " + msg)
	return cond

func near(a: float, b: float, tol: float) -> bool:
	return absf(a - b) <= tol

func run_scenario(ship, bjson: String, fjson: String, verbose: bool) -> Dictionary:
	var ok := true
	var hashes: Array = []
	var f: Dictionary = {}

	# ---------- Часть A: удар + пластырь ----------
	ok = ok and expect(ship.load_blueprint(bjson, 123000.0, 1.5), "load_blueprint")
	ok = ok and expect(near(ship.draft(), 1.0, 1e-6), "осадка до затопления = 1.0")
	# Удар до подключения графа должен быть отвергнут (не паника).
	ok = ok and expect(not ship.queue_impact(20.0, 300.0, IMPACT_POS, IMPACT_NRM, "shell"),
		"удар без графа затопления должен быть отвергнут")
	ok = ok and expect(ship.attach_flooding(fjson), "attach_flooding: " + ship.last_error())
	ok = ok and expect(ship.has_flooding(), "has_flooding")
	ok = ok and expect(ship.compartment_count() == 3, "compartments = 3")
	ok = ok and expect(ship.opening_count() == 2, "openings = 2 (дверь + клапан)")
	ok = ok and expect(ship.pump_count() == 2, "pumps = 2")
	ok = ok and expect(ship.queue_impact(20.0, 300.0, IMPACT_POS, IMPACT_NRM, "shell"),
		"queue_impact: " + ship.last_error())
	var out = JSON.parse_string(ship.last_impact_report())
	ok = ok and expect(typeof(out) == TYPE_DICTIONARY, "last_impact_report — JSON")
	if typeof(out) == TYPE_DICTIONARY:
		var r_primary := -1.0
		for b in out.get("breaches", []):
			if b.get("primary", false):
				r_primary = b.get("radius_m", -1.0)
		# Независимая аналитика: E_n = 900 кДж, главная доля 0.65, снаряд k = 0.7,
		# сталь 12 мм, σ_u = 400 МПа → r = √(585000/(0.7·π·400e6·0.012)) = 0.235415.
		ok = ok and expect(near(r_primary, 0.235415, 1e-5),
			"радиус главной пробоины 0.235415 (получен %.6f)" % r_primary)
		ok = ok and expect(out.get("breached_compartments", []).size() == 3,
			"пробито 3 отсека (главный + 2 соседа)")
		ok = ok and expect(out.get("total_inflow_m3s", 0.0) > 0.0, "начальный приток > 0")
		if verbose:
			print("A: primary radius = %.6f m, breached = %d" % [r_primary, out.get("breached_compartments", []).size()])

	ship.advance_ticks(600)  # t = 5 с
	f = JSON.parse_string(ship.flooding_report())
	ok = ok and expect(typeof(f) == TYPE_DICTIONARY, "flooding_report — JSON")
	ok = ok and expect(f.get("total_water_m3", 0.0) > 0.0, "вода прибыла (t=5)")
	ok = ok and expect(f.get("breach_inflow_m3s", 0.0) > 0.0, "приток через пробоины > 0")
	ok = ok and expect(f.get("impact_log", []).size() >= 3, "лента попаданий ≥ 3")
	hashes.append(ship.state_hash())

	ship.advance_ticks(6600)  # t = 60 с
	f = JSON.parse_string(ship.flooding_report())
	hashes.append(ship.state_hash())
	# Пластырь на ВСЕ пробоины, задержка по умолчанию 60 с → исполнение t = 120.
	var breach_idx: Array = []
	for o in f.get("openings", []):
		if o.get("kind", "") == "breach":
			breach_idx.append(int(o.get("index", 0)))
	ok = ok and expect(breach_idx.size() >= 3, "пробоин в графе ≥ 3")
	for i in breach_idx:
		ok = ok and expect(ship.order_patch(i, 0.3, -1.0), "order_patch #%d" % i)
	ship.advance_ticks(7199)  # тик 14399: задержка ещё не вышла
	f = JSON.parse_string(ship.flooding_report())
	var q_before: float = f.get("breach_inflow_m3s", 0.0)
	for o in f.get("openings", []):
		if o.get("kind", "") == "breach":
			ok = ok and expect(near(o.get("patch_factor", 0.0), 1.0, 1e-12),
				"до задержки patch_factor = 1.0")
	ship.advance_ticks(2)  # тик 14401: шаг с t=120 исполнил пластырь (tick_orders до инкремента)
	f = JSON.parse_string(ship.flooding_report())
	var q_after: float = f.get("breach_inflow_m3s", 0.0)
	for o in f.get("openings", []):
		if o.get("kind", "") == "breach":
			ok = ok and expect(near(o.get("patch_factor", 0.0), 0.3, 1e-12),
				"после задержки patch_factor = 0.3")
			ok = ok and expect(near(o.get("effective_area_m2", 0.0),
				o.get("area_m2", 0.0) * 0.3, 1e-12), "effective_area = area × 0.3")
	# Торричелли линеен по площади: суммарный приток × 0.3 (напор за 1 тик почти тот же).
	ok = ok and expect(q_before > 0.0 and near(q_after / q_before, 0.3, 0.005),
		"приток × фактор: %.6f → %.6f (ratio %.4f)" % [q_before, q_after, q_after / maxf(q_before, 1e-12)])
	hashes.append(ship.state_hash())
	if verbose:
		print("A: patch inflow %.6f -> %.6f m3/s (ratio %.4f, expect 0.3)" % [q_before, q_after, q_after / maxf(q_before, 1e-12)])

	ship.advance_ticks(7199)  # t = 180 с (тик 21600)
	f = JSON.parse_string(ship.flooding_report())
	ok = ok and expect(ship.draft() > 1.0, "судно тонет: осадка > 1.0 (получена %.3f)" % ship.draft())
	ok = ok and expect(f.get("hull_status", "") in ["compromised", "critical"],
		"hull_status compromised/critical")
	ok = ok and expect(ship.tick() == 21600, "tick = 21600")
	hashes.append(ship.state_hash())
	if verbose:
		print("A: draft180 = %.3f m, water = %.1f m3, status = %s" % [ship.draft(), f.get("total_water_m3", 0.0), f.get("hull_status", "?")])

	# ---------- Часть B: дверь / насос / контрзатопление ----------
	ok = ok and expect(ship.load_blueprint(bjson, 123000.0, 1.5), "reload (часть B)")
	ok = ok and expect(ship.attach_flooding(fjson), "attach_flooding (часть B)")
	var br: int = ship.make_breach(1, 0.06, 0.0)  # днище среднего отсека, как CLI flood
	ok = ok and expect(br == 2, "make_breach вернул индекс 2 (получен %d)" % br)
	# Приток ≈ 0.186 м³/с, площадь днища 40 м² → уровень 0.1 м (отметка двери)
	# достигается на t ≈ 21.5 с; к t = 30 вода гарантированно пошла в корму.
	ship.advance_ticks(3600)  # t = 30 с
	f = JSON.parse_string(ship.flooding_report())
	var aft30: float = f.get("compartments", [])[0].get("water_m3", 0.0)
	ok = ok and expect(aft30 > 0.0, "переток в корму через открытую дверь (t=30)")
	hashes.append(ship.state_hash())
	ok = ok and expect(ship.order_opening(0, false, -1.0), "order_opening (дверь)")
	var s = JSON.parse_string(ship.state_report())
	ok = ok and expect(s.get("pending_orders", []).size() == 1, "приказ в очереди (pending_orders)")
	ship.advance_ticks(599)  # тик 4199 (t = 34.99): дверь ещё открыта
	f = JSON.parse_string(ship.flooding_report())
	ok = ok and expect(f.get("openings", [])[0].get("open", false), "до задержки дверь открыта")
	ship.advance_ticks(2)  # тик 4201: шаг с t=35 закрыл дверь (5 с)
	f = JSON.parse_string(ship.flooding_report())
	ok = ok and expect(not f.get("openings", [])[0].get("open", true), "дверь закрыта ровно через 5 с")
	ship.advance_ticks(599)  # t = 40 (тик 4800)
	f = JSON.parse_string(ship.flooding_report())
	var w40: float = f.get("compartments", [])[0].get("water_m3", 0.0)
	ok = ok and expect(w40 > 0.0, "в корме есть вода")
	ship.advance_ticks(2400)  # t = 60
	f = JSON.parse_string(ship.flooding_report())
	var w60: float = f.get("compartments", [])[0].get("water_m3", 0.0)
	ok = ok and expect(near(w60, w40, 1e-9),
		"закрытая дверь остановила переток: %.6f → %.6f" % [w40, w60])
	var flow60: float = f.get("compartments", [])[1].get("net_flow_m3s", 0.0)
	hashes.append(ship.state_hash())
	if verbose:
		print("B: door closed at t=35, aft water frozen %.6f m3" % w60)

	ok = ok and expect(ship.order_pump(1, true, -1.0), "order_pump (средний)")
	ship.advance_ticks(1201)  # тик 8401: шаг с t=70 включил насос (10 с)
	f = JSON.parse_string(ship.flooding_report())
	ok = ok and expect(f.get("pumps", [])[1].get("on", false), "насос включён через 10 с")
	ok = ok and expect(f.get("pumps_on", 0) == 1, "pumps_on = 1")
	ship.advance_ticks(1199)  # t = 80 (тик 9600)
	f = JSON.parse_string(ship.flooding_report())
	var flow80: float = f.get("compartments", [])[1].get("net_flow_m3s", 0.0)
	ok = ok and expect(f.get("power_used_kwh", 0.0) > 0.0, "энергия насоса потрачена")
	ok = ok and expect(flow80 < flow60 - 0.05,
		"насос снизил дебит: %.4f → %.4f (ожидаем −0.08)" % [flow60, flow80])
	if verbose:
		print("B: pump net flow %.4f -> %.4f m3/s" % [flow60, flow80])

	# Контрзатопление: клапан море→корма, задержка 90 с (CONTEXT §4.8, ADR-0010).
	ok = ok and expect(ship.order_opening(1, true, 90.0), "order_opening (клапан, 90 с)")
	ship.advance_ticks(10799)  # тик 20399 (t = 169.99): клапан ещё закрыт
	f = JSON.parse_string(ship.flooding_report())
	ok = ok and expect(not f.get("openings", [])[1].get("open", true), "до задержки клапан закрыт")
	var aft169: float = f.get("compartments", [])[0].get("water_m3", 0.0)
	ok = ok and expect(near(aft169, w40, 1e-9), "корма не меняется до открытия клапана (t=40…170)")
	ship.advance_ticks(2)  # тик 20401: шаг с t=170 открыл клапан (90 с)
	f = JSON.parse_string(ship.flooding_report())
	ok = ok and expect(f.get("openings", [])[1].get("open", false), "клапан открыт ровно через 90 с")
	ship.advance_ticks(1199)  # t = 180 (тик 21600)
	f = JSON.parse_string(ship.flooding_report())
	var aft180: float = f.get("compartments", [])[0].get("water_m3", 0.0)
	ok = ok and expect(aft180 > aft169 + 0.1, "контрзатопление: вода прибыла в корму")
	ok = ok and expect(ship.tick() == 21600, "tick B = 21600")
	hashes.append(ship.state_hash())
	if verbose:
		print("B: counterflood aft %.6f -> %.6f m3" % [aft169, aft180])

	# ---------- Негативные проверки (не меняют состояние) ----------
	var h_last: String = ship.state_hash()
	ok = ok and expect(not ship.order_patch(0, 0.3, -1.0), "пластырь на дверь отвергнут")
	ok = ok and expect(not ship.order_opening(999, false, -1.0), "индекс 999 отвергнут")
	ok = ok and expect(not ship.order_patch(br, 1.5, -1.0), "factor 1.5 отвергнут")
	ok = ok and expect(not ship.order_pump(-1, true, -1.0), "индекс −1 отвергнут")
	ok = ok and expect(ship.make_breach(99, 0.06, 0.0) == -1, "make_breach: отсек 99 отвергнут")
	ok = ok and expect(not ship.queue_impact(20.0, 300.0, IMPACT_POS, Vector3.ZERO, "shell"),
		"вырожденная нормаль отвергнута")
	ok = ok and expect(not ship.attach_flooding("{не json"), "битый JSON графа отвергнут")
	ok = ok and expect(ship.has_flooding(), "граф пережил битый attach")
	ok = ok and expect(ship.state_hash() == h_last, "негативные вызовы не изменили state_hash")
	ok = ok and expect(ship.last_error() != "", "last_error заполнен")
	return {"ok": ok, "hashes": hashes, "ticks": ship.tick()}
