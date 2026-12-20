extends Node3D
## Один и тот же сценарий запускается и со старой библиотекой.
func _ready() -> void:
	run.call_deferred()

func run() -> void:
	var ship: Node3D = ClassDB.instantiate("ShipSim")
	ship.process_mode = Node.PROCESS_MODE_DISABLED
	add_child(ship)
	var fixture := OS.get_environment("WATER_FIXTURE")
	if fixture != "":
		var ok: bool = ship.load_trial(FileAccess.get_file_as_string(fixture))
		var hashes := OS.get_environment("WATER_HASHES").split(",",false)
		print("Load ", ok, " hash ", ship.state_hash(), " replay ", ship.replay_verify())
		if hashes.size()==2:
			ok = ok and hashes[0]==ship.state_hash()
		ship.advance_ticks(120)
		print("Next ",ship.state_hash())
		if hashes.size()==2:
			ok = ok and hashes[1]==ship.state_hash()
		get_tree().quit(0 if ok and JSON.parse_string(ship.replay_verify()).ok else 1)
		return
	var design := FileAccess.get_file_as_string("res://blueprints/cascade_long.json")
	if not (ship.load_design(design) and ship.attach_build() and ship.attach_structure("[]")):
		printerr(ship.last_error())
		get_tree().quit(1)
		return
	if OS.get_environment("LEGACY") != "1":
		ship.set_coupled_water(true)
	ship.set_blackbox_stride(12)
	ship.advance_ticks(120)
	if OS.get_environment("SIDE_JETS")=="1":
		var first: int = ship.make_side_breach(0,1.8,0.32,0.36,true)
		var second: int = ship.make_side_breach(int(ship.compartment_count()/2),1.8,0.32,0.36,false)
		if first < 0 or second < 0:
			printerr(ship.last_error())
			get_tree().quit(1)
			return
	else:
		ship.make_breach(0,1.8,0.32)
		ship.make_breach(ship.compartment_count()/2,1.8,0.32)
	ship.advance_ticks(1500)
	var path := OS.get_environment("WRITE_FIXTURE")
	if path != "":
		var file := FileAccess.open(path,FileAccess.WRITE)
		file.store_string(ship.trial_save())
		file.close()
		print("Saved ",ship.state_hash()," replay ",ship.replay_verify())
		ship.advance_ticks(120)
		print("Next ",ship.state_hash())
		get_tree().quit()
		return
	var view := MeshInstance3D.new()
	ship.add_child(view)
	var mat := ShaderMaterial.new()
	mat.shader = preload("res://shaders/inside_water.gdshader")
	mat.set_shader_parameter("surface_only",false)
	view.material_override = mat
	var sun := DirectionalLight3D.new()
	add_child(sun)
	sun.rotation_degrees = Vector3(-50,30,0)
	var cam := Camera3D.new()
	add_child(cam)
	cam.position = Vector3(6,7,24)
	cam.look_at(Vector3.ZERO)
	var times := []
	for i in 112:
		var start := Time.get_ticks_usec()
		ship.advance_ticks(4)
		mat.set_shader_parameter("sim_time",ship.tick()/120.)
		view.mesh = ship.flood_mesh()
		if ship.has_method("flood_impacts"):
			mat.set_shader_parameter("impacts",ship.flood_impacts())
		await get_tree().process_frame
		if i >= 12:
			times.append((Time.get_ticks_usec()-start)/1000.)
	times.sort()
	print("BENCH frames=100 p50=", times[49], " p95=", times[94], " m3=",ship.flood_volume_m3()," hash=",ship.state_hash()," vertices=",view.mesh.surface_get_array_len(0))
	get_tree().quit()
