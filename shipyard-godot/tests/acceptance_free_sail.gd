extends Node
## Редактор → стапель → прогулка на ходу → продолжение рейса без второго спуска.
const SAVE := "user://acceptance_free_sail.save"
var ok := true


func _ready() -> void:
	run.call_deferred()


func check(value: bool, label: String) -> void:
	print("FREE SAIL: ",label,": ",value)
	ok=ok and value


func key(scene: Node, code: Key) -> void:
	var event := InputEventKey.new()
	event.keycode=code
	event.physical_keycode=code
	event.pressed=true
	scene._unhandled_input(event)


func run() -> void:
	var tree := get_tree()
	tree.current_scene=null
	var legacy := OS.get_environment("LEGACY_VOYAGE")
	if not legacy.is_empty():
		TrialSession.save_path = legacy
		if TrialSession.resume_trial()!=OK:
			tree.quit(1)
			return
		await tree.scene_changed
		var loaded = tree.current_scene
		check(not loaded.ship.coupled_water() and not loaded.water_choice.visible,"загружена старая модель")
		check(JSON.parse_string(loaded.ship.replay_verify()).ok,"повтор старого рейса")
		var stamp: String = loaded.ship.state_hash()
		loaded.ship.advance_ticks(120)
		var next: String = loaded.ship.state_hash()
		print("LEGACY ",stamp," -> ",next)
		var expected := OS.get_environment("WATER_HASHES")
		check(expected.is_empty() or expected==stamp+","+next,"хеши старой сборки")
		tree.quit(0 if ok else 1)
		return
	TrialSession.save_path=SAVE
	tree.change_scene_to_file(TrialSession.EDITOR)
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Палубы · проба"):
		tree.quit(1)
		return
	var design: String=editor.current_json()
	editor.find_child("ProjectMenu",true,false).get_popup().id_pressed.emit(10)
	if tree.current_scene==editor:
		printerr(editor._status.text)
		tree.quit(1)
		return
	await tree.scene_changed
	var trial=tree.current_scene
	if not trial.free_sail or not trial.slipway:
		tree.quit(1)
		return
	check(TrialSession.blueprint==design and not trial.ship.can_process(),"own hull waits on the slipway")
	check(trial.harbor==null and trial.bar_trial==null and trial.ship.port_trial_report()=="{}",
		"no scored route or harbor boundaries from the port trial")
	key(trial,KEY_M)
	check(trial.nautical_chart.visible and trial.ship.has_coastal_land(),"chart and district use the same free scene")
	var chart = trial.nautical_chart
	var region = trial.coastal_region
	var atlas = trial.ocean_atlas
	check(trial.ship.has_coastal_atlas() and atlas.polygons.size()==2 and atlas.ports.size()==4,
		"the district connects to two physical continents and four ocean ports")
	var initial_zoom: float=chart.zoom
	chart.chart_button.pressed.emit()
	check(chart.world_view and chart.zoom<0.03 and atlas.routes.size()==2,
		"the same map opens the basin overview with two shipping lanes")
	check(atlas.routes[0].kind=="passenger" and atlas.routes[1].kind=="cargo"
		and atlas.routes[0].length>60000.0 and atlas.routes[1].length>60000.0,
		"passenger and cargo corridors have separate ports and distances")
	var harbor_click := InputEventMouseButton.new()
	harbor_click.position=chart.project(atlas.ports[0].point)
	harbor_click.button_index=MOUSE_BUTTON_LEFT
	harbor_click.pressed=true
	chart._gui_input(harbor_click)
	check(chart.marker.is_equal_approx(atlas.ports[0].channel) and not trial.ship.can_process(),
		"port clicks mark approach water, not the terminal itself")
	chart.chart_button.pressed.emit()
	check(not chart.world_view and is_equal_approx(chart.zoom,initial_zoom),"can return to the detailed region without resuming the sim")
	var far_port: Vector2=region.landmarks[2].point
	check(region.polygons[1][0].y==far_port.y and
		chart.unproject(chart.project(far_port)).is_equal_approx(far_port),
		"map pin, rendered shore and simulation use the same coast coordinates")
	var place := InputEventMouseButton.new()
	place.position=chart.project(far_port)
	place.button_index=MOUSE_BUTTON_LEFT
	place.pressed=true
	chart._gui_input(place)
	check(chart.marker.is_equal_approx(far_port) and not trial.ship.can_process(),
		"a click places an optional point without starting the ship or recording an order")
	var cursor := Vector2(510,290)
	var world_cursor: Vector2=chart.unproject(cursor)
	var wheel := InputEventMouseButton.new()
	wheel.button_index=MOUSE_BUTTON_WHEEL_UP
	wheel.pressed=true
	wheel.position=cursor
	chart._gui_input(wheel)
	check(chart.unproject(cursor).is_equal_approx(world_cursor),"chart zoom keeps the same point under the cursor")
	key(trial,KEY_ESCAPE)
	check(not chart.visible and trial.slipway.phase==0,"closing map does not start the launch")
	var slip=trial.slipway
	var berth: Vector3=trial.free_sail.quay
	var coast: float=slip.coast_x
	check(is_finite(slip.walk.ground(Vector2(berth.x+0.6,berth.z))),"quay is attached to the walkable shore")
	check(trial.free_sail.fender_edge.size()==9 and trial.ship.free_quay_report().size()==2,
		"the marked berth supplies the physical edge to the replayable simulation")
	slip.start.pressed.emit()
	slip._process(slip.duration)
	check(trial.ship.can_process() and slip.phase==2,"ordinary stern-first launch hands the hull to ShipSim")
	var helm=trial.helm_station
	var layout=trial.voyage_panels
	layout.settings_path="user://acceptance_voyage_panels.cfg"
	DirAccess.remove_absolute(layout.settings_path)
	layout.load_settings()
	await tree.process_frame
	await tree.process_frame
	# У headless окно обычно 64×64; проверяем раскладку в игровом масштабе.
	tree.root.content_scale_size=Vector2i(1280,720)
	tree.root.content_scale_mode=Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
	await tree.process_frame
	await tree.process_frame
	var viewport:=tree.root.get_visible_rect().size
	var wheel_frame: Control=layout.entries.helm.frame
	var helm_box: Rect2=wheel_frame.get_global_rect()
	check(helm.visible and trial.telegraph.get_parent()==helm.split_mount
		and absf(helm_box.end.x-viewport.x+layout.EDGE)<1.5 and absf(helm_box.end.y-viewport.y+layout.EDGE)<1.5,
		"helm, telegraph and speed are anchored together at bottom right")
	trial.ship.process_mode=Node.PROCESS_MODE_DISABLED
	var snapshot: String=trial.ship.trial_save()
	var voyage_frame: Control=layout.entries.voyage.frame
	var start_panel:=voyage_frame.position
	layout.toggle_fold("voyage")
	check(voyage_frame.visible and not layout.entries.voyage.body.visible,
		"a panel folds without hiding its drag handle")
	layout.toggle_fold("voyage")
	var drag:=InputEventMouseButton.new()
	drag.button_index=MOUSE_BUTTON_LEFT
	drag.pressed=true
	drag.global_position=start_panel+Vector2(45.0,12.0)
	layout._title_input(drag,"voyage")
	var motion:=InputEventMouseMotion.new()
	# Справа от исходного места может не быть пространства в небольшом окне.
	motion.position=drag.global_position+Vector2(-74.0,44.0)
	layout._input(motion)
	drag.pressed=false
	layout._input(drag)
	await tree.process_frame
	var user_position:=voyage_frame.position
	check(user_position.distance_to(start_panel)>20.0,"dragging the title moves the whole panel")
	layout.toggle_fold("voyage")
	layout.toggle_hidden("overview")
	layout.entries.voyage.placed=false
	layout.entries.voyage.folded=false
	layout.entries.overview.hidden=false
	layout.load_settings()
	await tree.process_frame
	await tree.process_frame
	check(layout.entries.voyage.placed and layout.entries.voyage.folded and not layout.entries.overview.frame.visible,
		"position, folded and hidden states are loaded from settings")
	layout.toggle_fold("voyage")
	await tree.process_frame
	check(voyage_frame.position.distance_to(user_position)<1.5,"the saved position restores when the panel reopens")
	key(trial,KEY_H)
	check(layout.clean and not wheel_frame.visible and not voyage_frame.visible and not layout.toolbar.visible,
		"H removes every panel from the view")
	key(trial,KEY_H)
	check(not layout.clean and wheel_frame.visible and voyage_frame.visible and not layout.entries.overview.frame.visible,
		"H restores context without unhiding a panel the player hid")
	layout.restore_all()
	await tree.process_frame
	check(layout.entries.overview.frame.visible and not layout.entries.voyage.placed
		and voyage_frame.position.distance_to(start_panel)<1.5,"reset restores the original layout")
	check(snapshot==trial.ship.trial_save(),"HUD changes do not modify physics or replay inputs")
	DirAccess.remove_absolute(layout.settings_path)
	trial.ship.process_mode=Node.PROCESS_MODE_INHERIT
	if trial.ship.has_flooding():
		trial.inside.button.button_pressed=true
		await tree.process_frame
		check(not layout.entries.overview.frame.visible and voyage_frame.position.distance_to(start_panel)<1.5,
			"flood inspection respects the arrangement instead of moving a panel")
		trial.inside.button.button_pressed=false
		await tree.process_frame
		check(layout.entries.overview.frame.visible,"returning from inspection restores the panel")
	helm.lever.select(0)
	helm.lever.item_selected.emit(0)
	check(trial.free_sail.selected==0 and helm.order_status.text.contains("назад"),"mouse telegraph sends astern order")
	key(trial,KEY_END)
	check(trial.free_sail.order()==0.0 and helm.order_status.text=="Стоп","keyboard mirrors the same telegraph")
	var start: Vector3=trial.hull.global_position
	trial.free_sail.details.set_pressed_no_signal(true)
	trial._update_hud()
	check(trial.state_label.visible and trial.report.text.contains("Осадка"),"extra instruments are optional")
	trial.free_sail.details.set_pressed_no_signal(false)
	trial._update_hud()
	check(not trial.state_label.visible and not trial.report.text.contains("Осадка"),"compact display is separate")
	key(trial,KEY_DOWN)
	key(trial,KEY_DOWN)
	trial._physics_process(0.0)
	trial.ship.advance_ticks(1200)
	check(trial.hull.global_position.x<start.x-0.10,"real astern propulsion moves away from shore")
	trial.walk_button.pressed.emit()
	for i in 12:
		await tree.physics_frame
	check(trial.onboard.active and trial.onboard.view.current and trial.free_sail.selected==0,
		"walk on the same hull without losing the ordered thrust")
	check(helm.visible and not helm.common.visible and not helm.rudder_buttons.visible
		and helm.speed_caption.text.contains("ЗАДНИЙ ХОД"),
		"on deck the instruments remain readable without clickable controls")
	var moved: Vector3=trial.hull.global_position
	trial._physics_process(0.0)
	for i in 6:
		trial.ship.advance_ticks(1200)
		await tree.process_frame
	check(trial.hull.global_position.x<moved.x-5.0 and trial.free_sail.open_water,
		"the vessel keeps sailing with the player on board")
	key(trial,KEY_END)
	check(trial.free_sail.order()==0.0,"End stops propulsion while on deck")
	trial.onboard.stop()
	key(trial,KEY_P)
	check(trial.ship.coupled_water() and not trial.ship.detailed_water()
		and trial.water_choice.item_count==2,"общая вода по умолчанию")
	trial.water_choice.select(1)
	trial.water_choice.item_selected.emit(1)
	check(trial.ship.detailed_water(),"добавили мелкую сетку")
	trial.ship.advance_ticks(311)
	trial._process(0.0)
	check(trial.ship.coupled_water() and Array(trial.ship.local_heights()).max()>0.0
		and trial.sea_material.get_shader_parameter("coupled_water"),"new water acts on moving hull")
	check(trial.ship.traffic_water_pose()!=Transform3D.IDENTITY
		and trial.sea_material.get_shader_parameter("traffic_clock")==Vector4.ZERO,
		"active port ship shares the surface instead of adding a second wave")
	check(is_zero_approx(trial.wake.strength) and is_zero_approx(float(trial.sea_material.get_shader_parameter("wake_strength"))),
		"new water does not draw the old V-shaped hull foam")
	var has_rudder: bool=trial.ship.rudder_report().size()==3
	if has_rudder:
		trial.ship.set_controls(0.0,-0.35)
		trial.ship.advance_ticks(120)
		trial._update_hud()
		check(helm.rudder_readout.text.begins_with("Лево") and helm.dial.angle<0.0,
			"port label and wheel follow the actual physical angle")
		trial.ship.set_controls(0.0,0.35)
		trial.ship.advance_ticks(240)
		trial._update_hud()
		check(helm.rudder_readout.text.begins_with("Право") and helm.dial.angle>0.0,
			"starboard label and wheel follow the actual physical angle")
		trial.ship.set_controls(0.0,0.0)
		trial.ship.advance_ticks(240)
		trial._update_hud()
		check(helm.rudder_readout.text=="Прямо","returned rudder reads centered")
	else:
		check(helm.rudder_readout.text=="Нет руля","no false angle for a hull without a rudder")
	var levels: PackedFloat32Array=trial.ship.local_heights()
	trial.water_foam.button_pressed=false
	check(not trial.sea_material.get_shader_parameter("show_foam"),"foam off independently")
	var pos: Vector3=trial.hull.global_position
	var hash_before: String=trial.ship.state_hash()
	check(JSON.parse_string(trial.ship.replay_verify()).ok,"free sailing controls are replayable")
	check(TrialSession.save_trial(trial.ship)==OK,"save actual free sailing position")
	check(TrialSession.resume_trial()==OK,"resume the saved voyage")
	await tree.scene_changed
	trial=tree.current_scene
	check(trial.free_sail!=null and trial.slipway.phase==2 and not trial.ship.can_process(),
		"reload paused and afloat, not back on the launch ramp")
	if trial.free_sail:
		check(trial.ship.has_coastal_land() and trial.ship.has_coastal_atlas() and trial.coastal_region.landmarks[2].point.is_equal_approx(far_port),
			"reloaded voyage retains the same district and chart location")
		check(trial.ship.state_hash()==hash_before and trial.hull.global_position.is_equal_approx(pos)
			and trial.free_sail.quay.is_equal_approx(berth) and is_equal_approx(trial.slipway.coast_x,coast),
			"position, exact physics state and original shore survive reload")
		check(trial.water_choice.selected==1 and trial.ship.local_heights()==levels
			and trial.sea_material.get_shader_parameter("coupled_water"),"wake and view on reload")
		trial.water_choice.select(0)
		trial.water_choice.item_selected.emit(0)
		check(trial.ship.coupled_water() and not trial.ship.detailed_water()
			and trial.ship.local_heights()==levels and trial.sea_material.get_shader_parameter("coupled_water"),
			"отключение детализации не стирает след")
		var water: MeshInstance3D=trial.ocean
		var far := Vector3(pos.x-3000.0,0,pos.z+2000.0)
		var window: Vector2=trial.coastal_region.near_window
		trial.free_sail.follow_ocean(water,far,window)
		check(absf(water.position.x-far.x)<window.x*0.15 and
			absf(water.position.z-far.z)<window.y*0.15,"the water surface follows a distant position")
	key(trial,KEY_F11)
	await tree.scene_changed
	check(tree.current_scene.scene_file_path==TrialSession.EDITOR,"F11 returns to the editor")
	check_contact()
	DirAccess.remove_absolute(SAVE)
	print("ACCEPTANCE FREE SAIL: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)

func check_contact() -> void:
	# Та же связь X/Z с ядром, но причал прямо по курсу для короткого опыта.
	var ship = ClassDB.instantiate("ShipSim")
	add_child(ship)
	ship.process_mode=Node.PROCESS_MODE_DISABLED
	var design := FileAccess.get_file_as_string("res://blueprints/shaped_demo.json")
	if not ship.load_trial_design(design) or not ship.attach_build():
		check(false,"load the fender approach fixture")
		ship.queue_free()
		return
	var bow: float=ship.build_mesh(24).get_aabb().end.x+ship.position.x
	check(not ship.set_free_quay(PackedVector2Array([Vector2.ZERO,Vector2.ZERO])),
		"reject invalid wall before recording")
	check(ship.set_free_quay(PackedVector2Array([Vector2(bow+0.73,-10),Vector2(bow+0.73,10)])),
		"set a finite wall ahead")
	ship.set_controls(0.55*ship.trial_thrust_limit(),0.0)
	var peak := 0.0
	var minimum := INF
	for i in 12:
		ship.advance_ticks(120)
		var f: PackedFloat64Array=ship.free_quay_report()
		peak=maxf(peak,f[1])
		minimum=minf(minimum,f[0])
	print("FREE QUAY: peak ",peak," N; minimum wall clearance ",minimum," m")
	check(peak>20.0 and minimum>0.0 and minimum<0.44,
		"sailing into the fender compresses it but does not cross the masonry")
	check(JSON.parse_string(ship.replay_verify()).ok,"fender contact replays to the same hashes")
	ship.queue_free()
