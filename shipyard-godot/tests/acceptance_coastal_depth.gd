extends Node
## Районный план и физические отметки используют один профиль подхода.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("COASTAL DEPTH: ",label,": ",value)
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
	var sketch: Dictionary=trial.coastal_region.depth_patch
	var x: float=sketch.center[0]
	var z: float=sketch.center[1]
	var channel_z: float=z+sketch.channel[0]
	trial.slipway.start.pressed.emit()
	trial.slipway._process(trial.slipway.duration)
	check(trial.ship.has_coastal_depth() and trial.coastal_region.channel_marks.size()==6,
		"профиль подключён, шесть знаков стоят в мире")
	check(absf(trial.ship.coastal_sounding(x,z)-float(sketch.depths[1]))<0.00001
		and absf(trial.ship.coastal_sounding(x,channel_z)-float(sketch.depths[2]))<0.00001,
		"отметки банки и фарватера на карте совпадают с ядром")
	var buoy: Vector2=trial.coastal_region.channel_marks[2]
	check(is_equal_approx(buoy.y,channel_z-float(sketch.channel[1])),
		"красный буй отмечает фактическую бровку")
	check(trial.ship.coastal_sounding(0.,0.)<0. and trial.ship.coastal_depth_report().is_empty(),
		"верфь не выдаёт глубину неразмеченного участка")
	trial._toggle_chart(true)
	check(trial.nautical_chart.visible and trial.nautical_chart.depth_ship==trial.ship,
		"карта M получает фактические отметки")
	trial.nautical_chart.marker=Vector2(x,z)
	trial.nautical_chart.queue_redraw()
	await tree.process_frame
	trial._toggle_chart(false)
	var saved: String=trial.ship.trial_save()
	check(not saved.is_empty() and trial.ship.load_trial(saved),"профиль восстанавливается из записи")
	check(absf(trial.ship.coastal_sounding(x,channel_z)-float(sketch.depths[2]))<0.00001,
		"после загрузки сохраняется глубина в той же мировой точке")
	print("ACCEPTANCE COASTAL DEPTH: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
