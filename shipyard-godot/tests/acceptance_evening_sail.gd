extends Node
## Свой корабль после спуска: N с палубы, погода независимо, день без следов.
var ok:=true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("EVENING SAIL: ",label,": ",value)
	ok=ok and value


func press_n(trial: Node) -> void:
	var event:=InputEventKey.new()
	event.physical_keycode=KEY_N
	event.pressed=true
	trial._unhandled_input(event)


func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file(TrialSession.EDITOR)
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Грузовой пароход · 136 м"):
		tree.quit(1)
		return
	var panel=editor.deck_panel
	panel._pick(0)
	panel.promenade.button_pressed=true
	panel.glass_from.value=12.
	panel.glass_to.value=60.
	panel.saloon.button_pressed=true
	panel.saloon_at.value=24.
	panel.saloon_side.select(1)
	panel.apply.pressed.emit()
	editor.find_child("ProjectMenu",true,false).get_popup().id_pressed.emit(10)
	await tree.scene_changed
	var trial=tree.current_scene
	trial.slipway.start.pressed.emit()
	trial.slipway._process(trial.slipway.duration)
	trial.onboard.request_start()
	for i in 30:
		await tree.physics_frame
	var gallery:=trial.onboard.deck_model.find_child("DeckPromenade",true,false) as Node3D
	var room:=trial.onboard.deck_model.find_child("PromenadeSaloon",true,false) as Node3D
	if gallery==null or room==null or not trial.onboard.active:
		tree.quit(1)
		return
	var lighting=trial.trial_lighting
	var day: Environment=lighting.scene_env.environment
	var rotation: Vector3=lighting.key.rotation_degrees
	var saved: String=trial.ship.trial_save()
	check(not trial.dusk_button.button_pressed and gallery.get_node_or_null("EveningLanterns")==null,
		"дневной рейс не создаёт фонари")
	press_n(trial)
	var lamps:=gallery.get_node_or_null("EveningLanterns") as Node3D
	if lamps==null:
		tree.quit(1)
		return
	var lamp_count:=lamps.get_child_count()
	check(trial.dusk_button.button_pressed and lighting.dusk and lighting.scene_env.environment!=day
		and lighting.key.rotation_degrees.x>rotation.x and trial.onboard.active,"N на борту меняет свет без выхода из прогулки")
	check(lamps.visible and lamp_count in range(2,25) and is_equal_approx(room._ceiling_light.light_energy,1.18),
		"у променада не больше 12 фонарей, салон светится теплее на фоне сумерек")
	check(trial.ship.trial_save()==saved and is_equal_approx(trial.sea_material.get_shader_parameter("evening_grade"),1.0),
		"включение не меняет ни одного байта физического состояния рейса")
	trial._set_weather(18.,55.,613)
	check(lighting.dusk and lighting.amount>0.38 and trial.ship.wave_count()>0,
		"обновление погоды не выключает вечер")
	var storm_sky: Environment=lighting._day_environment
	trial.dusk_button.button_pressed=false
	check(lighting.scene_env.environment==storm_sky and not lamps.visible and not lighting.dusk
		and is_equal_approx(room._ceiling_light.light_energy,0.64)
		and lighting.key.rotation_degrees.is_equal_approx(rotation),
		"кнопка возвращает текущий штормовой день и гасит фонари")
	press_n(trial)
	check(lamps.visible and lamps.get_child_count()==lamp_count,"повторное включение не дублирует свет")
	print("ACCEPTANCE EVENING SAIL: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
