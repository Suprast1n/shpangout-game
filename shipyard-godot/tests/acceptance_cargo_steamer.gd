extends Node
## Родной корпус и оборудование, а не импорт слитного меша.
const SAVE := "user://acceptance_cargo_steamer.json"
var ok := true

func _ready() -> void:
	run.call_deferred()

func check(value: bool, label: String) -> void:
	print("CARGO STEAMER: ",label,": ",value)
	ok=ok and value

func run() -> void:
	var tree := get_tree()
	tree.current_scene=null
	tree.change_scene_to_file(TrialSession.EDITOR)
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Грузовой пароход · 136 м"):
		printerr(editor._status.text)
		tree.quit(1)
		return
	var design: String=editor.current_json()
	var body: Dictionary=JSON.parse_string(design)
	var parts: Array=body.workbench.blocks
	check(body.lofted_shell and not body.get("block_hull",false) and body.frames.size()==22,
		"единственный родной стальной корпус с редактируемыми обводами")
	check(is_equal_approx(body.frames[-1].station-body.frames[0].station,136.4) and
		parts.filter(func(b):return b.get("decor_profile","")=="mast").size()==4,
		"проектная длина и четыре отдельные мачты")
	var fitted: PackedVector3Array=editor.ship.deck_outline(design,0)
	var moves := []
	var frame: Array=body.frames[10].section
	for i in frame.size():
		moves.append([10,i,frame[i].x*0.90,frame[i].y])
	var edited: String=editor.ship.edit_blueprint(design,
		JSON.stringify({"kind":"section_drag","frame":10,"points":moves}))
	var narrowed: PackedVector3Array=editor.ship.deck_outline(edited,0)
	var middle := 0
	for i in range(0,fitted.size(),2):
		if absf(fitted[i].x)<absf(fitted[middle].x):
			middle=i
	check(fitted.size()==narrowed.size() and fitted.size()>100 and
		absf(narrowed[middle].z-narrowed[middle+1].z)<0.93*absf(fitted[middle].z-fitted[middle+1].z),
		"редактирование шпангоута изменяет обе кромки настила")
	check(not parts.any(func(p):return p.name in ["Деревянный настил","Бортовой леер","Стойка леера"]),
		"нет прямоугольных накладок и раздельных отрезков леера")
	check(editor.save_to(SAVE) and editor.load_from(SAVE) and editor.current_json()==design,
		"редактируемые детали и профиль декора сохраняются")
	DirAccess.remove_absolute(SAVE)
	editor.find_child("ProjectMenu",true,false).get_popup().id_pressed.emit(10)
	if tree.current_scene==editor:
		printerr(editor._status.text)
		tree.quit(1)
		return
	await tree.scene_changed
	var trial=tree.current_scene
	if not trial.slipway:
		tree.quit(1)
		return
	check(trial.blocks.rounded.counts.get("mast",0)==4 and
		trial.blocks.rounded.counts.get("funnel",0)==1,"мачты и дымовая труба собраны из деталей проекта")
	trial.slipway.start.pressed.emit()
	var generated_wave := 0.0
	for i in 121:
		var dt: float=trial.slipway.duration/120.0
		trial.slipway._process(dt)
		trial._process(dt)
		generated_wave=maxf(generated_wave,trial.reactive_water._peak)
	check(generated_wave>0.001,"сход корпуса создаёт измеримое отклонение поверхности воды")
	var hydro: Dictionary=JSON.parse_string(trial.ship.hydro_report())
	print("CARGO STEAMER hydro: ",hydro)
	check(hydro.draft_m>3.0 and hydro.draft_m<8.5 and hydro.gm_fluid_m>0.25,
		"спуск на расчётную осадку с положительной остойчивостью")
	check(trial.onboard.deck_model.hatches.size()==1 and trial.onboard.available,
		"люк и палуба существуют в игровом проекте")
	var rails := trial.onboard.deck_model.get_node_or_null("Deck0/Guardrails") as MultiMeshInstance3D
	check(rails!=null and rails.multimesh.instance_count>100 and
		not trial.onboard.deck_model.rail_faces.is_empty(),"леера повторяют кромки и имеют контакт")
	var drive: PackedFloat64Array=trial.ship.installed_drive_report()
	check(drive.size()==5 and drive[1]>0.,"один винт связан с валом")
	trial.walk_button.pressed.emit()
	for i in 12:
		await tree.physics_frame
	check(trial.onboard.active and trial.onboard.view.current,"можно встать на палубу в том же рейсе")
	trial.onboard.stop()
	trial._toggle_pause()
	trial.ship.set_controls(0.55*trial.ship.trial_thrust_limit(),0.0)
	trial.ship.advance_ticks(600)
	check(trial.ship.forward_water_speed()>0.02,"свой винт даёт ход")
	print("ACCEPTANCE CARGO STEAMER: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
