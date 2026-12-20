extends Node
## Свободный рейс: контрольные волны создаёт тот же проход, что виден игроку.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("TRAFFIC WAKE: ",label,": ",value)
	ok=ok and value


func exercise() -> void:
	var tree:=get_tree()
	tree.root.size=Vector2i(1280,720)
	tree.current_scene=null
	tree.change_scene_to_file(TrialSession.EDITOR)
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Палубы · проба"):
		tree.quit(1)
		return
	editor.find_child("ProjectMenu",true,false).get_popup().id_pressed.emit(10)
	await tree.scene_changed
	var trial=tree.current_scene
	if not trial.slipway or not trial.traffic_wake:
		tree.quit(1)
		return
	var route: PackedFloat64Array=trial.ship.traffic_wake_report()
	check(route.size()==17 and trial.ship.has_traffic_wake(),"маршрут присутствует в свободном рейсе")
	trial.slipway.start.pressed.emit()
	trial.slipway._process(trial.slipway.duration)
	trial._toggle_pause()
	var origin: Vector3=trial.hull.global_position
	trial.traffic_wake.sync(true,origin)
	check(trial.traffic_wake.marker is Vector2 and trial.traffic_wake._boat.visible,
		"портовый пароход идёт по заданному курсу")
	trial._process(0.0)
	check(trial.nautical_chart.traffic_marker==trial.traffic_wake.marker,
		"судно отмечено на районной карте")
	var max_heel:=0.0
	var max_trim:=0.0
	var initial: Dictionary=JSON.parse_string(trial.ship.hydro_report())
	var max_wake:=0.0
	for i in 55:
		trial.ship.advance_ticks(120)
		var hydro: Dictionary=JSON.parse_string(trial.ship.hydro_report())
		max_heel=maxf(max_heel,absf(float(hydro.heel_deg)-float(initial.heel_deg)))
		max_trim=maxf(max_trim,absf(float(hydro.trim_deg)-float(initial.trim_deg)))
		max_wake=maxf(max_wake,absf(trial.ship.traffic_wake_height_at(origin.x,origin.z)))
		if i==34:
			trial.traffic_wake.sync(true,trial.hull.global_position)
			var shader_clock: Vector4=trial.sea_material.get_shader_parameter("traffic_clock")
			var frame: PackedFloat64Array=trial.ship.traffic_wake_report()
			check(absf(shader_clock.x-frame[6])<0.0001,"время пакета в шейдере совпадает с ядром")
			if DisplayServer.get_name()!="headless":
				await RenderingServer.frame_post_draw
	print("TRAFFIC WAKE: height %.3f m roll %.3f° trim %.3f°" % [max_wake,max_heel,max_trim])
	check(max_wake>0.09 and maxf(max_heel,max_trim)>0.35 and maxf(max_heel,max_trim)<15.0,
		"видимый гребень качает корпус без тяги")
	var before: PackedFloat64Array=trial.ship.traffic_wake_report()
	var save: String=trial.ship.trial_save()
	check(not save.is_empty() and trial.ship.load_trial(save),"рейс с идущим судном восстанавливается")
	check(trial.ship.traffic_wake_report()==before,"положение судна и фаза пакета совпали после загрузки")
	print("ACCEPTANCE TRAFFIC WAKE: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
