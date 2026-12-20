extends Node

var lab = preload("res://scenes/wake_lab.tscn").instantiate()
var ok := true
var directory := OS.get_environment("DETAIL_WATER_FRAMES")

func _ready() -> void:
	run.call_deferred()

func check(condition: bool, label: String) -> void:
	if not condition:
		push_error(label)
		ok = false

func patch_sample(img: Image, patch: Vector4, point: Vector2) -> float:
	var grid := (point - Vector2(patch.x,patch.y)) / patch.z
	if minf(grid.x,grid.y) < 0.0 or maxf(grid.x,grid.y) >= patch.w-1.0:
		return 0.0
	var uv := Vector2i(grid.floor())
	var sub := grid - Vector2(uv)
	var a := lerpf(img.get_pixel(uv.x,uv.y).r,img.get_pixel(uv.x+1,uv.y).r,sub.x)
	var b := lerpf(img.get_pixel(uv.x,uv.y+1).r,img.get_pixel(uv.x+1,uv.y+1).r,sub.x)
	return lerpf(a,b,sub.y)

func capture(name_id: String) -> void:
	if directory.is_empty():
		return
	var focus: Vector3 = lab.ship.position + lab.ship.transform.basis.x * 36.0
	var along: Vector3 = lab.ship.transform.basis.x
	var side: Vector3 = lab.ship.transform.basis.z
	lab.camera.position = focus + 32.0 * side + 30.0 * along
	lab.camera.position.y = 2.8
	lab.camera.look_at(Vector3(focus.x,4.0,focus.z))
	await RenderingServer.frame_post_draw
	var frame := get_viewport().get_texture().get_image()
	check(frame.save_png(directory.path_join(name_id + ".png")) == OK, "Кадр " + name_id)

func run() -> void:
	add_child(lab)
	lab.set_process(false)
	var ship = lab.ship
	for node in lab.get_children():
		if node is CanvasLayer:
			node.hide()
	lab.foam.set_pressed_no_signal(false)
	for speed_id in [3,4]:
		for mode_id in [0,2]:
			lab.mode.select(int(mode_id==2))
			lab.speed.select(speed_id)
			lab.restart()
			check(ship.detailed_water() == (mode_id == 2), "Режим")
			check(ship.wave_count() == 0, "Штиль в обоих режимах")
			for _second in 18:
				ship.advance_ticks(120)
			lab.sync_view(0.0)
			await capture("%d-%d-straight" % [speed_id,mode_id])
			for _second in 9:
				ship.advance_ticks(120)
			lab.sync_view(0.0)
			await capture("%d-%d-turn" % [speed_id,mode_id])
			if mode_id == 0:
				check(ship.detail_heights().is_empty(), "Старая проба не содержит мелкой сетки")
				continue
			var detail: PackedFloat32Array = ship.detail_heights()
			var peak := 0.0
			for height in detail:
				peak = maxf(peak,absf(height))
			print("DETAIL speed_knots=",ship.wake_observations()[5]*3600.0/1852.0," peak_m=",peak," course=",ship.wake_observations()[8])
			check(peak > 0.02 and peak < 0.8, "Гребень в метрах без пены, не выброс")
			var fine_patch: Vector4 = ship.detail_patch()
			var coarse_patch: Vector4 = ship.local_patch()
			check(fine_patch.z < coarse_patch.z,"Мелкая сетка")
			var fine_img: Image = lab.patch.detail_image
			var coarse_img: Image = lab.patch.image
			if DisplayServer.get_name() != "headless":
				fine_img = lab.mat.get_shader_parameter("detail_heightmap").get_image()
				coarse_img = lab.mat.get_shader_parameter("reactive_heightmap").get_image()
			for along in [19.25,43.75,62.1]:
				for side in [-7.3, 5.6, 9.2]:
					var world: Vector3 = ship.transform * Vector3(along,0.0,side)
					var point := Vector2(world.x,world.z)
					var graphics_height := patch_sample(fine_img,fine_patch,point)+patch_sample(coarse_img,coarse_patch,point)
					check(absf(graphics_height-ship.wave_surface_heights(PackedVector2Array([point]))[0]) < 0.0001, "Контракт общей высоты Rust / карта Godot")
	var save: String = ship.trial_save()
	var hash_on_save: String = ship.state_hash()
	var report: Dictionary = JSON.parse_string(ship.replay_verify())
	check(report.ok,"Реплей детальной воды")
	ship.advance_ticks(157)
	var expected: PackedFloat32Array = ship.detail_heights()
	var hash_later:String = ship.state_hash()
	check(ship.load_trial(save) and ship.detailed_water() and ship.state_hash()==hash_on_save, "Детальный режим сохраняется")
	ship.advance_ticks(157)
	check(ship.detail_heights()==expected and ship.state_hash()==hash_later,"Та же вода после загрузки")
	check(ship.set_detailed_water(false) and ship.coupled_water() and ship.detail_heights().is_empty(),"Можно вернуть прежний расчёт")
	print("DETAIL PASS=",ok)
	get_tree().quit(0 if ok else 1)
