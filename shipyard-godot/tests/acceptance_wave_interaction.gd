extends Node
## A beam sea at zero engine thrust, on the same saved hull with and without the new load.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("WAVE INTERACTION: ",label,": ",value)
	ok=ok and value

func frame() -> Image:
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	return get_viewport().get_texture().get_image()

func changed(a: Image,b: Image) -> int:
	var ds:=a.get_size()
	var hits:=0
	for y in range(int(ds.y*0.42),int(ds.y*0.91),4):
		for x in range(int(ds.x*0.12),int(ds.x*0.89),4):
			var p:=a.get_pixel(x,y)
			var q:=b.get_pixel(x,y)
			if absf(p.r-q.r)+absf(p.g-q.g)+absf(p.b-q.b)>0.105:
				hits+=1
	return hits

func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Килевой катер · проба"):
		tree.quit(1)
		return
	editor.handoff_to_simulation()
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var from_time: float=ship.simulation_time()
	trial._set_weather(24.0,90.0,613)
	var saved: String=ship.trial_save()
	var legacy:=saved.replace(",\"wave_side\":true","")
	if saved==legacy or not ship.load_trial(legacy):
		check(false,"legacy recipe without new loads remains readable from tick zero")
		tree.quit(1)
		return
	ship.set_controls(0.0,0.0)
	ship.advance_ticks(480)
	var ref_velocity: Array=JSON.parse_string(ship.state_report()).velocity
	check(is_zero_approx(ship.wave_side_load_n()),"an old recipe has no new orbital side load")
	if not ship.load_trial(saved):
		check(false,"restore the same hull, weather and zero engine")
		tree.quit(1)
		return
	ship.set_controls(0.0,0.0)
	var max_n:=0.0
	var min_n:=0.0
	for i in 48:
		ship.advance_ticks(10)
		var n:float=ship.wave_side_load_n()
		min_n=minf(min_n,n)
		max_n=maxf(max_n,n)
	var actual: Array=JSON.parse_string(ship.state_report()).velocity
	print("WAVE INTERACTION: side %.3f…%.3f kN; delta lateral speed %.5f m/s" % [
		min_n*0.001,max_n*0.001,float(actual[1])-float(ref_velocity[1])])
	check(from_time<0.03 and min_n < -4.0 and max_n>4.0
		and absf(float(actual[1])-float(ref_velocity[1]))>0.001,
		"same storm and stopped engine give a signed alternating force and different motion")
	var replay=JSON.parse_string(ship.replay_verify())
	check(replay.ok and replay.ticks_compared>=480,"dynamic side load is reproduced in replay")
	trial.set_process(false)
	trial._sync_ocean()
	trial._sync_sea_mask()
	var ocean: ShaderMaterial=trial.ocean.mesh.material
	ocean.set_shader_parameter("sim_time",ship.simulation_time())
	check(float(ocean.get_shader_parameter("wind_chop"))>0.9 and absf(ocean.get_shader_parameter("wind_axis").y)>0.99,
		"the texture follows the modeled beam-sea direction")
	if DisplayServer.get_name()!="headless":
		var camera: Camera3D=trial.get_node("Camera")
		camera.set_process(false)
		camera.global_position=trial.hull.global_position+Vector3(14,8,12)
		camera.look_at(trial.hull.global_position+Vector3(0,0.7,0))
		trial.get_node("HUD").hide()
		var water:=await frame()
		ocean.set_shader_parameter("wind_chop",0.0)
		var no_wind_detail:=await frame()
		var difference_count:=changed(water,no_wind_detail)
		print("WAVE INTERACTION: rendered samples changed ",difference_count)
		check(difference_count>75,"storm changes the actual rendered surface")
	trial._set_weather(0.0,0.0,0)
	ship.advance_ticks(2)
	check(is_zero_approx(ship.wave_side_load_n()) and is_zero_approx(float(ocean.get_shader_parameter("wind_chop"))),
		"calm disables wave-only load and wind caps")
	print("ACCEPTANCE WAVE INTERACTION: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
