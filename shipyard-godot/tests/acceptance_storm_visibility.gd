extends Node
## A navigation check from the deck: distant sea fades, near buoys retain contrast.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("STORM VIS: ",label,": ",value)
	ok=ok and value

func frame() -> Image:
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	return get_viewport().get_texture().get_image()

func difference(a: Color, b: Color) -> float:
	return Vector3(a.r-b.r,a.g-b.g,a.b-b.b).length()

func changed(a: Image,b: Image, region: Rect2i, margin: float, stride: int) -> int:
	region=region.intersection(Rect2i(Vector2i.ZERO,a.get_size()))
	var found:=0
	for y in range(region.position.y,region.end.y,stride):
		for x in range(region.position.x,region.end.x,stride):
			if difference(a.get_pixel(x,y),b.get_pixel(x,y))>margin:
				found+=1
	return found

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
	editor.handoff_to_simulation(false,false,false,true,true)
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var scenery=trial.bar_trial
	if not scenery or scenery.buoys.size()!=6:
		check(false,"the storm passage has six physical route markers")
		tree.quit(1)
		return
	var env: Environment=trial.get_node("WorldEnvironment").environment
	check(env.fog_enabled and env.fog_mode==Environment.FOG_MODE_DEPTH
		and env.fog_depth_begin>=28.0 and env.fog_depth_end>=250.0 and env.fog_density<0.7,
		"the storm has a gradual atmospheric fade beyond nearby markers")
	var points: PackedVector2Array=scenery.soundings
	var first: PackedFloat64Array=ship.wave_surface_heights(points)
	ship.advance_ticks(120)
	var next: PackedFloat64Array=ship.wave_surface_heights(points)
	trial.set_process(false)
	var weather_state: String=ship.state_hash()
	scenery.follow_sea(ship)
	var moving:=false
	var aligned:=first.size()==6 and next.size()==6
	for i in next.size():
		var marker: Node3D=scenery.buoys[i]
		moving=moving or absf(next[i]-first[i])>0.04
		aligned=aligned and is_equal_approx(marker.position.y,next[i]) 			and Vector2(marker.position.x,marker.position.z)==points[i]
	check(moving and aligned and ship.state_hash()==weather_state,
		"moored markers follow the real wave without changing their route or the ship")
	if DisplayServer.get_name()!="headless":
		trial.ocean.mesh.material.set_shader_parameter("sim_time",ship.simulation_time())
		trial.onboard.process_mode=Node.PROCESS_MODE_ALWAYS
		trial.onboard.request_start()
		for i in 5:
			await tree.physics_frame
		check(trial.onboard.active and trial.onboard.view.current,"the navigator is on the physical deck")
		if trial.onboard.active:
			trial.onboard.set_physics_process(false)
			var walker: Node3D=trial.onboard.actor
			var deck_surface:=preload("res://scripts/deck_surface.gd")
			var deck_z: float=deck_surface.height(trial.onboard.profiled_decks[0],2.65,0.0)
			walker.position=Vector3(2.65,deck_z+0.035,0)
			var camera: Camera3D=trial.onboard.view
			camera.look_at(camera.global_position+Vector3(1,-0.12,0))
			var fogged:=await frame()
			env.fog_enabled=false
			var unmasked:=await frame()
			env.fog_enabled=true
			var size:=fogged.get_size()
			var middle:=Rect2i(int(size.x*0.18),int(size.y*0.16),int(size.x*0.64),int(size.y*0.42))
			var haze_pixels:=changed(fogged,unmasked,middle,0.11,4)
			var visible_markers:=0
			for i in 2:
				var marker: Node3D=scenery.buoys[i]
				var light:=marker.get_node("Lantern") as Node3D
				var p:=Vector2i(camera.unproject_position(light.global_position).round())
				var patch:=Rect2i(p-Vector2i(16,16),Vector2i(32,32))
				# Prove the marker survives in the final rendered fog, not just in the scene tree.
				marker.hide()
				var without:=await frame()
				marker.show()
				var meets:=changed(fogged,without,patch,0.1,1)>10
				var retained:=changed(fogged,unmasked,patch,0.13,1)<8
				if meets and retained:
					visible_markers+=1
			print("STORM VIS: far samples %d, clear near-gate lights %d" % [haze_pixels,visible_markers])
			check(haze_pixels>70 and visible_markers==2,"haze alters the horizon but both entry lights remain distinct")
	trial._set_weather(0.0,0.0,0)
	scenery.follow_sea(ship)
	check(trial.get_node("WorldEnvironment").environment==trial.trial_lighting.clear_environment
		and is_equal_approx(scenery.buoys[0].position.y,0.0),"calm restores the initial sky and buoy level")
	print("ACCEPTANCE STORM VIS: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
