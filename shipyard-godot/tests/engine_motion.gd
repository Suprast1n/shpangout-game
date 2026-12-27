extends Node
## Контрольная съёмка с шагом в 5 тиков на кадр при 120 Гц.
func _ready():
	run.call_deferred()

func run():
	var source:=FileAccess.get_file_as_string("res://blueprints/steam_trial.json")
	var w:Dictionary=JSON.parse_string(source).workbench
	var sim:Node=ClassDB.instantiate("ShipSim")
	add_child(sim)
	sim.process_mode=Node.PROCESS_MODE_DISABLED
	if not sim.load_trial_design(source) or not sim.stoke(2):
		get_tree().quit(1)
		return
	var blocks:=preload("res://scripts/bench/chunks.gd").new()
	add_child(blocks)
	blocks.visible=false
	blocks.sync(w.blocks,Vector3i(100000,100000,100000))
	blocks.rounded.connect_shafts(w.links)
	var view:=preload("res://scripts/engine_view.gd").new()
	add_child(view)
	view.setup(blocks.rounded.engines)
	sim.set_controls(sim.trial_thrust_limit(),0.)
	for j in 3: await get_tree().process_frame
	var path:=OS.get_environment("ENGINE_FRAMES")
	for i in 240:
		if i==60: view.cut.pressed.emit()
		if i==114: sim.set_telegraph(true,0.,-1.,0.)
		if i>0: sim.advance_ticks(5)
		blocks.sync_drives(sim.drive_motion())
		view.yaw=-0.68+0.78*smoothstep(0.,120.,float(i))-0.46*smoothstep(145.,239.,float(i))
		view._aim()
		view._process(0.)
		if path!="":
			await RenderingServer.frame_post_draw
			get_viewport().get_texture().get_image().save_png(path.path_join("%03d.png"%i))
		if i%30==0: print("Кадр ",i," ",view.readout.text)
	get_tree().quit()
