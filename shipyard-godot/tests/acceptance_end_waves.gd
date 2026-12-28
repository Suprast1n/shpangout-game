extends Node
## Два варианта обводов и открытый борт с настилом и без него.
var ok := true
var ship = ClassDB.instantiate("ShipSim")

func _ready() -> void:
	add_child(ship)
	ship.process_mode=Node.PROCESS_MODE_DISABLED
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("END WAVES: ",label," ",value)
	ok=ok and value

func passage(design: String, low: bool) -> Dictionary:
	if design.is_empty() or not ship.load_trial_design(design) or not ship.attach_build() \
			or not ship.set_coupled_water(true) or not ship.set_directed_spectrum(
				"jonswap",24.0,125000.0,7 if low else 613,0.0 if low else 180.0):
		check(false,ship.last_error())
		return {}
	if not low:
		ship.set_controls(0.65*ship.trial_thrust_limit(),0.0)
	if low:
		var net := 0.
		var speed := 0.
		var error := 0.
		for tick in 600:
			ship.advance_ticks(1)
			var flow: PackedFloat64Array = ship.deck_water_report()
			if flow.size() == 9:
				net += (flow[6] - flow[7] - flow[8]) / 120.
				error = maxf(error, absf(net - ship.deck_water_m3()))
				error = maxf(error, absf(flow[0] / 1025. - ship.deck_water_m3()))
				speed = maxf(speed, Vector2(flow[4],flow[5]).length())
		if ship.deck_water_report().size() == 9:
			print("END WAVES: остаток баланса ",error," скорость ",speed)
			check(speed > 0.01 and error < 1e-9, "течение и баланс палубы на каждом шаге")
	else:
		ship.advance_ticks(3600)
	var report: Dictionary=JSON.parse_string(ship.slamming_report())
	report.deck=ship.deck_water_m3()
	report.water=ship.flood_volume_m3()-report.deck
	print("END WAVES: ",report)
	check(not ship.is_storm_trial() and report.breach_count==0, "обычный рейс, обшивка цела")
	return report

func exercise() -> void:
	var original:=FileAccess.get_file_as_string("res://blueprints/shaped_demo.json")
	var shape: Dictionary=JSON.parse_string(original)
	var narrow_points: Array=[]
	var low_points: Array=[]
	for i in shape.frames.size():
		var frame: Dictionary=shape.frames[i]
		var strength:=clampf((absf(frame.station)-0.25)/3.0,0.0,1.0)
		for j in frame.section.size():
			var p: Dictionary=frame.section[j]
			low_points.append([i,j,p.x,0.55+(p.y-0.55)*0.28])
			if j in [1,2,9,10]:
				var scale:=1.0-strength*(0.66 if j in [1,10] else 0.42)
				narrow_points.append([i,j,p.x*scale,p.y])
	var narrow: String=ship.edit_blueprint(original,JSON.stringify(
		{"kind":"section_drag","frame":0,"points":narrow_points}))
	var low: String=ship.edit_blueprint(original,JSON.stringify(
		{"kind":"section_drag","frame":0,"points":low_points}))
	var covered: String=ship.edit_blueprint(low,JSON.stringify({"kind":"place","part":{
		"kind":"floor","a":[-6.0,-2.5,1.25],"b":[6.0,2.5,1.25],"material":"wood"}}))
	var a:=passage(original,false)
	var b:=passage(narrow,false)
	check(not a.is_empty() and not b.is_empty() and a.stern_hits>0 and b.stern_hits>0
		and a.bow_force_kn>b.bow_force_kn and b.bow_force_kn>0 and a.bow_hits>b.bow_hits,
		"в данном встречном волнении зауженные сечения уменьшают пик в носу")
	var open:=passage(low,true)
	var closed:=passage(covered,true)
	check(not open.is_empty() and not closed.is_empty() and open.bow.peak_m>0.1
		and closed.bow.peak_m>0.1 and open.stern.wet_s>0 and closed.stern.wet_s>0
		and open.water>0.1 and absf(closed.water)<1e-10 and closed.deck>0,"гребень накрывает оба корпуса, настил удерживает воду снаружи")
	var saved: String=ship.trial_save()
	var hash_on_water: String=ship.state_hash()
	var report: String=ship.slamming_report()
	var flow: PackedFloat64Array=ship.deck_water_report()
	check(ship.load_trial(saved) and ship.state_hash()==hash_on_water and ship.slamming_report()==report
		and flow.size()==9 and ship.deck_water_report()==flow and JSON.parse_string(ship.replay_verify()).ok,"повтор сохраняет нагрузку и время накрытия")
	print("ACCEPTANCE END WAVES: ","PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)
