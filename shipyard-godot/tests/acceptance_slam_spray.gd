extends Node
## Measure the real rendered effect from orbit and a walkable deck when a GPU is available.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("SLAM SPRAY: ",label,": ",value)
	ok=ok and value

func _frame() -> Image:
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	return get_viewport().get_texture().get_image()

func _changed(a: Image,b: Image) -> int:
	var changed:=0
	var span:=a.get_size()
	if span!=b.get_size():
		return 0
	for y in range(0,span.y,2):
		for x in range(0,span.x,2):
			var p:=a.get_pixel(x,y)
			var q:=b.get_pixel(x,y)
			if absf(p.r-q.r)+absf(p.g-q.g)+absf(p.b-q.b)>0.15:
				changed+=1
	return changed

func _render_burst(trial: Node, with_foam: bool) -> int:
	var fx=trial.slam_spray
	var mat: ShaderMaterial=trial.ocean.mesh.material
	var prior: int=fx.active_foam
	fx.show()
	mat.set_shader_parameter("slam_foam_count",prior if with_foam else 0)
	await _frame()
	var lit:=await _frame()
	fx.hide()
	mat.set_shader_parameter("slam_foam_count",0)
	await _frame()
	var base:=await _frame()
	fx.show()
	mat.set_shader_parameter("slam_foam_count",prior)
	return _changed(lit,base)

func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Килевой катер · проба"):
		tree.quit(1)
		return
	var model: Dictionary=editor.bench.data.duplicate(true)
	model.blocks=model.blocks.filter(func(b):return b.kind=="keel")
	editor.bench._commit(model)
	editor.deck_button.pressed.emit()
	var panel=editor.deck_panel
	panel._new_form()
	panel._values({"name":"Палуба для обзора","x":[-3.8,3.8],"width":2.0,
		"edge_z":[2.69,2.67,2.95],"camber":0.11,"thickness":0.025})
	panel.apply.pressed.emit()
	check(editor.hull.get("decks",[]).size()==1,"real walkable deck drawn in the editor")
	editor.handoff_to_simulation(false,false,false,true)
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var spray=trial.slam_spray
	check(ship.slam_visual_events().is_empty() and spray.visible_drops==0,"no effect on a dry start")
	for i in 1440:
		ship.advance_ticks(1)
		if not ship.slam_visual_events().is_empty():
			break
	var packet: PackedFloat64Array=ship.slam_visual_events()
	if packet.size()<8:
		check(false,"no observed water contact")
		tree.quit(1)
		return
	ship.advance_ticks(10)
	spray.sync(ship.slam_visual_events(),ship.simulation_time(),false)
	check(packet.size()==8 and spray.visible_drops>12 and spray.active_foam==2,
		"один удар даёт всплеск с двух бортов")
	ship.advance_ticks(34)
	var both: PackedFloat64Array=ship.slam_visual_events()
	var t:float=ship.simulation_time()
	trial.set_process(false)
	trial.ocean.mesh.material.set_shader_parameter("sim_time",t)
	spray.sync(ship.slam_visual_events(),t,false)
	var live: int=spray.visible_drops
	check(both.size()==16 and live>24 and spray.active_foam==4 and both[8]==packet[0]
		and both[1]*both[9]<0.0 and both[0]>packet[0],
		"оба удара видны одновременно и привязаны к разным концам корпуса")
	var verify_hash: String=ship.state_hash()
	var later:=Vector3(packet[1],packet[2]+0.8,packet[3])
	if DisplayServer.get_name()!="headless":
		var camera=trial.get_node("Camera")
		camera.set_process(false)
		camera.global_position=later+Vector3(8.0,4.4,6.6)
		camera.look_at(later)
		trial.get_node("HUD").hide()
		var outside:=await _render_burst(trial,true)
		var spray_only:=await _render_burst(trial,false)
		print("SLAM SPRAY: exterior sample ",outside,", airborne-only ",spray_only)
		check(outside>35 and spray_only>15,"foam and airborne spray visibly render from outside")
		trial.onboard.process_mode=Node.PROCESS_MODE_ALWAYS
		trial.onboard.request_start()
		for i in 5:
			await tree.physics_frame
		check(trial.onboard.active and trial.onboard.view.current,"board the physical deck and use its first-person view")
		if trial.onboard.active:
			trial.onboard.set_physics_process(false)
			# Put the actor at the forward edge of the actual deck,
			# then look over the side rather than through the bow plating.
			var actor: Node3D=trial.onboard.actor
			var deck_surface:=preload("res://scripts/deck_surface.gd")
			var deck_z: float=deck_surface.height(trial.onboard.profiled_decks[0],2.85,-0.73)
			actor.position=Vector3(2.85,deck_z+0.04,0.73)
			var forward:=Vector3(packet[4],0.0,packet[5]).normalized()
			var towards_side:=Vector3(-forward.z,0.0,forward.x)
			trial.onboard.view.look_at(later+towards_side*(packet[6]*0.77+0.65),Vector3.UP)
			var deck:=await _render_burst(trial,true)
			print("SLAM SPRAY: deck sample ",deck)
			check(deck>15,"the deck camera sees the same anchored burst")
	spray.sync(ship.slam_visual_events(),t,true)
	check(spray.visible_drops==0 and spray.active_foam==0,"hidden in inside-hull inspection")
	spray.sync(ship.slam_visual_events(),t,false)
	check(ship.state_hash()==verify_hash,"render update does not touch physics")
	var saved: String=ship.trial_save()
	check(ship.load_trial(saved) and ship.slam_visual_events()==both and ship.state_hash()==verify_hash,
		"повтор сохраняет все координаты и времена контактов")
	ship.clear_wave_field()
	ship.set_calm()
	ship.advance_ticks(380)
	spray.sync(both,ship.simulation_time(),false)
	check(spray.visible_drops==0 and spray.active_foam==0,"old foam and particles expire in simulation time")
	# После снятия волн возможен ещё один реальный удар из-за остаточной качки.
	ship.advance_ticks(600)
	spray.sync(ship.slam_visual_events(),ship.simulation_time(),false)
	check(spray.visible_drops==0 and spray.active_foam==0,"после затухания качки всплесков нет")
	print("ACCEPTANCE SLAM SPRAY: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
