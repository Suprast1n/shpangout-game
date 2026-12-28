extends Node
## Районный поток, сохранение и показ на карте читают одно поле Rust.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("COASTAL CURRENT: ",label,": ",value)
	ok=ok and value


func exercise() -> void:
	var tree:=get_tree()
	tree.root.size=Vector2i(1280,720)
	tree.current_scene=null
	tree.change_scene_to_file(TrialSession.EDITOR)
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Грузовой пароход · 136 м"):
		printerr(editor._status.text)
		tree.quit(1)
		return
	editor.find_child("ProjectMenu",true,false).get_popup().id_pressed.emit(10)
	await tree.scene_changed
	var trial=tree.current_scene
	if not trial.slipway or not trial.coastal_region:
		tree.quit(1)
		return
	var spec: Dictionary=trial.coastal_region.current_patch
	var x: float=spec.center[0]
	var z: float=spec.center[1]
	var peak:=Vector2(spec.peak[0],spec.peak[1])
	var current: Vector2=trial.ship.water_current_at(x,z)
	check(trial.ship.has_coastal_current() and current.is_equal_approx(peak) and current.y<0.,
		"направление карты совпадает с потоком на подходе")
	var cap: Vector2=trial.coastal_region.landmarks[2].point
	var dock: Vector2=trial.ship.water_current_at(cap.x,cap.y-9.)
	check(dock.length()>0.18 and dock.length()<0.35,"у борта причала вода не стоит, но струя слабее")
	trial.slipway.start.pressed.emit()
	trial.slipway._process(trial.slipway.duration)
	var rest: Vector3=trial.hull.global_position
	check(trial.ship.water_current_at(rest.x,rest.z).is_zero_approx() and
		trial.ship.coastal_current_report().is_empty(),"у верфи нет сноса от Мысового причала")
	trial._toggle_chart(true)
	check(trial.nautical_chart.visible and trial.nautical_chart.current_ship==trial.ship,
		"стрелки карты получают фактический вектор")
	trial.nautical_chart.center=Vector2(x,z)
	trial.nautical_chart.zoom=0.56
	trial.nautical_chart.marker=Vector2(x,z)
	trial.nautical_chart.queue_redraw()
	await tree.process_frame
	trial._toggle_chart(false)
	var saved: String=trial.ship.trial_save()
	check(not saved.is_empty() and trial.ship.load_trial(saved),"сохранение и повтор содержат поле течения")
	check(trial.ship.water_current_at(x,z).is_equal_approx(peak),"после загрузки вектор не меняется")
	# Та же форма, прежний и новый рецепты. Поперечная струя захватывает
	# только одну оконечность. В ЦТ скорость течения равна нулю.
	var sim: Node3D=ClassDB.instantiate("ShipSim")
	add_child(sim)
	sim.process_mode=Node.PROCESS_MODE_DISABLED
	check(sim.load_trial_design(FileAccess.get_file_as_string("res://blueprints/cargo_steamer.json")),
		"контрольный пароход 136 м")
	var original: String=sim.trial_save()
	var old:=original.replace('"distributed_resistance":true,','')
	for end_x in [50.0,-50.0]:
		var flow:=JSON.stringify({"center":[end_x,0.0],"reach":[35.0,100.0],"peak":[0.0,-1.0]})
		check(sim.load_trial(old) and sim.set_coastal_current(flow),"старая проба с местным течением")
		var fixed: PackedFloat64Array=sim.resistance_detail()
		check(fixed.size()==3 and fixed[1]<0.001,"при замере потока в ЦТ нет суммарной силы")
		check(sim.load_trial(original) and sim.set_coastal_current(flow),"повтор с распределённой нагрузкой")
		var load_now: PackedFloat64Array=sim.resistance_detail()
		check(sim.coastal_current_report().is_empty() and load_now.size()==4 and load_now[1]>100.
			and load_now[3]*end_x>0.0,"течение у оконечности одновременно сносит и разворачивает")
		var start: float=sim.position.z
		sim.advance_ticks(600)
		var heading:=rad_to_deg(atan2(-sim.basis.x.z,sim.basis.x.x))
		print("Струя при x=",end_x," м, сила ",load_now[1]," Н, момент ",load_now[3],
			" Н·м, за 5 с снос ",start-sim.position.z," м, курс ",heading,"°")
		check(sim.position.z<start and heading*end_x>0.0,
			"при переносе струи с носа на корму курс меняет знак, снос остаётся вправо")
	print("ACCEPTANCE COASTAL CURRENT: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
