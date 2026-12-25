extends Node
## ПАКЕТ 011 (Фаза 3): приёмка редактора корпусов через gdext-мост.
## Канон — scene-mode (ADR-0006): godot --headless --path shipyard-godot
##   res://tests/acceptance_phase3.tscn
## Пресеты → проектная проба (аналитика баржи, предупреждения как в CLI) →
## правка со снапом/симметрией → undo/redo → панель < 50 мс на 12 шпангоутах →
## save/load бит-в-бит → проба 60 с → негативные проверки.
## Детерминизм: два полных прогона → идентичные чекпоинты.

const EditorScene := preload("res://scenes/editor.tscn")


func _ready() -> void:
	var ship = ClassDB.instantiate("ShipSim")
	if ship == null:
		printerr("FAIL: ShipSim not found - GDExtension not loaded")
		get_tree().quit(1)
		return
	var r1 := run_scenario(ship, true)
	var r2 := run_scenario(ship, false)
	var ok: bool = r1.ok and r2.ok
	ok = ok and expect(r1.checkpoints == r2.checkpoints, "детерминизм: чекпоинты различаются")
	if r1.checkpoints == r2.checkpoints:
		print("determinism: %d checkpoints identical" % r1.checkpoints.size())
	ship.free()
	print("ACCEPTANCE PHASE 3: ", "PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)


func expect(cond: bool, msg: String) -> bool:
	if not cond:
		printerr("FAIL: " + msg)
	return cond


func near(a: float, b: float, tol: float) -> bool:
	return absf(a - b) <= tol


func run_scenario(ship, verbose: bool) -> Dictionary:
	var ok := true

	# ---------- пресеты: 6 корпусов, все валидны и плавают ----------
	var names = ship.preset_names()
	ok = ok and expect(names.size() == 6, "пресетов = 6")
	for n in names:
		var pn: String = ship.preset_json(n)
		ok = ok and expect(pn != "" and ship.validate_blueprint(pn), "пресет " + n)
		var dn = JSON.parse_string(ship.design_hydro_report(pn))
		ok = ok and expect(typeof(dn) == TYPE_DICTIONARY and dn.draft_m > 0.0,
			"проектная проба пресета " + n)

	# ---------- аналитика баржи 20×6×3: T = 0.35·D, GM = KB + BM − KG ----------
	var pj: String = ship.preset_json("Баржа")
	var d = JSON.parse_string(ship.design_hydro_report(pj))
	ok = ok and expect(near(d.draft_m, 1.05, 1e-6), "осадка баржи = 1.05 (факт %.6f)" % d.draft_m)
	var gm_exact := 0.525 + 360.0 / 126.0 - 1.5
	ok = ok and expect(near(d.gm_m, gm_exact, 1e-6), "GM баржи = %.9f (факт %.9f)" % [gm_exact, d.gm_m])
	ok = ok and expect(near(d.displacement_t, 129.15, 1e-6), "водоизмещение = 129.15 т")
	var gm_ok := false
	for w in d.warnings:
		if w.code == "gm_ok" and w.level == "green":
			gm_ok = true
	ok = ok and expect(gm_ok, "баржа: предупреждение gm_ok (green)")
	if verbose:
		print("P3: presets = %d, barge draft = %.4f m, GM = %.6f m, disp = %.2f t" % [
			names.size(), d.draft_m, d.gm_m, d.displacement_t])

	# ---------- узкий корпус: GM < 0 → красное предупреждение (конвенция CLI) ----------
	var nh = JSON.parse_string(pj)
	nh.name = "Узкий"
	nh.frames = nh.frames.slice(3, 8)  # Симметрично относительно центра масс x=0.
	for f in nh.frames:
		for p in f.section:
			p.x *= 0.5 / 6.0   # ширина 6 → 0.5 м
	var nd = JSON.parse_string(ship.design_hydro_report(JSON.stringify(nh)))
	if not nd.has("warnings"):
		printerr("FAIL: narrow hull: ", ship.last_error())
		return {"ok": false, "checkpoints": []}
	var red := false
	for w in nd.warnings:
		if w.code == "gm_negative" and w.level == "red":
			red = true
	ok = ok and expect(red, "узкий корпус: gm_negative (red)")
	if verbose:
		print("P3: narrow hull GM = %.3f m -> gm_negative red" % nd.gm_m)

	# ---------- канонический JSON: normalize(preset) == preset ----------
	ok = ok and expect(ship.normalize_blueprint(pj) == pj, "normalize(preset) == preset (бит-в-бит)")

	# ---------- редактор: правка со снапом и симметрией, undo/redo ----------
	var ed = EditorScene.instantiate()
	add_child(ed)
	ok = ok and expect(ed.load_preset("Баржа"), "editor.load_preset")
	ok = ok and expect(ed.current_json() == pj, "editor canonical == preset JSON")
	ed.set_snap(0.25)
	ed.select_frame(5)   # мидель, 11 шпангоутов баржи
	# Сечение баржи: [(-3,0), (3,0), (3,3), (-3,3)] — точка 1 = правая скула (3,0).
	ok = ok and expect(ed.move_point(5, 1, Vector2(3.13, 0.0)), "move_point")
	var eh = JSON.parse_string(ed.current_json())
	var sec: Array = eh.frames[5].section
	var found_r := false
	var found_l := false
	var snapped := true
	for p in sec:
		if near(p.x, 3.25, 1e-9) and near(p.y, 0.0, 1e-9):
			found_r = true
		if near(p.x, -3.25, 1e-9) and near(p.y, 0.0, 1e-9):
			found_l = true
		if absf(p.x / 0.25 - roundf(p.x / 0.25)) > 1e-6 or absf(p.y / 0.25 - roundf(p.y / 0.25)) > 1e-6:
			snapped = false
	ok = ok and expect(found_r and found_l, "снап 0.25 + зеркальная пара (симметрия)")
	ok = ok and expect(snapped, "все координаты кратны шагу снапа")
	var edited_json: String = ed.current_json()
	ok = ok and expect(ed.undo() and ed.current_json() == pj, "undo возвращает точный JSON")
	ok = ok and expect(ed.redo() and ed.current_json() == edited_json, "redo возвращает правку")
	if verbose:
		print("P3: edit snap+symmetry ok, undo/redo bit-exact")

	# ---------- 12 шпангоутов: панель жизнеспособности < 50 мс ----------
	ok = ok and expect(ed.add_frame(), "add_frame")
	ok = ok and expect(JSON.parse_string(ed.current_json()).frames.size() == 12, "12 шпангоутов")
	var t0 := Time.get_ticks_usec()
	var dd = ed.refresh_panel()
	var ms := (Time.get_ticks_usec() - t0) / 1000.0
	ok = ok and expect(typeof(dd) == TYPE_DICTIONARY and not dd.is_empty(), "панель пересчитана")
	ok = ok and expect(ms < 50.0, "панель < 50 мс на 12 шпангоутах (факт %.1f мс)" % ms)
	if verbose:
		print("P3: panel 12 frames recomputed (< 50 ms)")
		print("timing: panel = %.1f ms" % ms)

	# ---------- save/load бит-в-бит ----------
	var path := "user://p3_acceptance.json"
	ok = ok and expect(ed.save_to(path), "save_to")
	var bytes1 := FileAccess.get_file_as_string(path)
	ok = ok and expect(ed.load_from(path), "load_from")
	ok = ok and expect(ed.save_to(path), "save_to повторно")
	var bytes2 := FileAccess.get_file_as_string(path)
	ok = ok and expect(bytes1 == bytes2 and bytes1 == ed.current_json(), "save/load бит-в-бит")
	DirAccess.remove_absolute(path)
	if verbose:
		print("P3: save/load bit-exact (%d bytes)" % bytes1.to_utf8_buffer().size())

	# ---------- проба 60 с: живой мир держит аналитическую осадку ----------
	ok = ok and expect(ed.load_preset("Баржа"), "перезагрузка пресета для пробы")
	var pr = ed.run_probe(60.0)
	ok = ok and expect(pr.ok and pr.tick == 7200, "проба: tick 7200")
	ok = ok and expect(near(pr.draft, 1.05, 0.01), "проба: осадка 1.05 ± 1 см (факт %.4f)" % pr.draft)
	if verbose:
		print("P3: probe draft = %.4f m, GM = %.4f m, tick = %d, hash = %s" % [
			pr.draft, pr.gm, pr.tick, pr.hash])

	# ---------- негативные проверки (CoreError, не паника) ----------
	ok = ok and expect(not ship.validate_blueprint("{битый json"), "битый JSON отвергнут")
	ok = ok and expect(ship.last_error() != "", "last_error заполнен")
	ok = ok and expect(ship.design_hydro_report("{битый") == "{}", "design report = {} при ошибке")
	ok = ok and expect(ship.design_waterline_report("{битый") == "[]", "waterline = [] при ошибке")
	ok = ok and expect(ship.preset_json("Титаник") == "", "неизвестный пресет -> пустая строка")
	ok = ok and expect(ship.mirror_section("не json") == "[]", "mirror_section: ошибка -> []")
	var half := [
		{"x": 0.0, "y": 0.0}, {"x": 3.0, "y": 0.0},
		{"x": 3.0, "y": 3.0}, {"x": 0.0, "y": 3.0},
	]
	var full = JSON.parse_string(ship.mirror_section(JSON.stringify(half)))
	var sym := true
	for p in full:
		var has := false
		for q in full:
			if near(q.x, -p.x, 1e-9) and near(q.y, p.y, 1e-9):
				has = true
		if not has:
			sym = false
	ok = ok and expect(sym and full.size() >= 4, "mirror_section: контур симметричен")
	ok = ok and expect(not ed.move_point(99, 0, Vector2.ZERO), "move_point вне диапазона -> false")
	if verbose:
		print("P3: negatives passed")

	# Один длинный корпус: один меш и один чертёж, отделка вычисляется при открытии.
	ok = ok and expect(ed.load_preset("Лайнер · 270 м"), "полноразмерный лайнер открыт")
	var liner: Dictionary = JSON.parse_string(ed.current_json())
	var stage = ed.bench.stage
	ok = ok and expect(liner.frames.size() == 55 and not liner.get("block_hull",false),
		"55 шпангоутов одного корпуса")
	ok = ok and expect(near(stage.shell.get_aabb().size.x, 270.0, 0.001)
		and stage.shell.mesh.get_surface_count() == 1, "единая обшивка 270 м")
	ok = ok and expect(ed.bench.cladding.visible and ed.bench.cladding.button_pressed
		and stage.opaque.get_shader_parameter("riveted_steel"), "сталь размечается автоматически")
	ok = ok and expect(not stage.visible_grid and not stage.grid.visible and not stage.building,
		"стапель без сетки и блочной кисти")
	var liner_json: String = ed.current_json()
	ed.bench.cladding.button_pressed = false
	ok = ok and expect(not stage.opaque.get_shader_parameter("riveted_steel")
		and ed.current_json() == liner_json, "выключение вида не изменяет чертёж")
	ed.bench.cladding.button_pressed = true
	ok = ok and expect(ed.save_to(path) and ed.load_from(path) and ed.current_json() == liner_json
		and stage.skin.get_shader_parameter("riveted_steel"), "весь лайнер сохраняется одним файлом")
	DirAccess.remove_absolute(path)
	ok = ok and expect(ed.load_preset("Шлюпка") and not ed.bench.cladding.visible
		and not stage.opaque.get_shader_parameter("riveted_steel"), "нет заклёпок на деревянной шлюпке")
	if verbose:
		print("P3: full 270 m hull; steel plating auto, save/load, not on wood")

	var checkpoints := [
		pj.hash(), edited_json.hash(), JSON.stringify(dd).hash(),
		str(pr.hash).hash(), bytes1.hash(),
	]
	remove_child(ed)
	ed.free()
	return {"ok": ok, "checkpoints": checkpoints}
