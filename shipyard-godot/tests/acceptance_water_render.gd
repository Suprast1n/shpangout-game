extends Node
## Проверка с настоящим рендером: море не подменяет сухое днище,
## но снаружи видно и после отсечения. Настоящая вода в трюме рисуется.
func _ready() -> void:
	run.call_deferred()

func _expect(condition: bool, label: String) -> bool:
	print("WATER RENDER: ",label,": ",condition)
	return condition

func _pixel() -> Color:
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	var frame := get_viewport().get_texture().get_image()
	return frame.get_pixelv(frame.get_size()/2)

func _delta(a: Color, b: Color) -> float:
	return Vector3(a.r-b.r,a.g-b.g,a.b-b.b).length()

func run() -> void:
	var tree := get_tree()
	tree.current_scene = null
	TrialSession.mode = "editor"
	# Длинный понтон со стальным днищем и балластом: сухой пол ниже ватерлинии.
	TrialSession.blueprint = FileAccess.get_file_as_string("res://blueprints/cascade_long.json")
	TrialSession.start_onboard = true
	tree.change_scene_to_file("res://scenes/damage_control.tscn")
	await tree.scene_changed
	var trial = tree.current_scene
	for i in 12:
		await tree.physics_frame
	if not is_instance_valid(trial):
		printerr("WATER RENDER: could not launch pontoon: ",TrialSession.notice)
		tree.quit(1)
		return
	var walker = trial.onboard
	var ok := _expect(walker.active and trial.sea_mask.count>0,"launch framed pontoon in first person")
	if not ok:
		tree.quit(1)
		return
	if trial.ship.can_process():
		trial._toggle_pause()
	var view: Camera3D = walker.view
	var aim := func(at: Vector3):
		view.look_at(trial.hull.to_global(at),trial.hull.global_basis.x)
	view.global_position = trial.hull.to_global(Vector3(-17.,2.4,0.8))
	aim.call(Vector3(-17.,0.2,0.8))
	var ocean: MeshInstance3D = trial.ocean
	var mat: ShaderMaterial = ocean.mesh.material
	var dry: Color = await _pixel()
	ocean.hide()
	var without_sea: Color = await _pixel()
	ocean.show()
	trial.sea_mask.count = 0
	mat.set_shader_parameter("ship_water_nodes",0)
	var old_sea: Color = await _pixel()
	print("WATER RENDER: dry/hidden/unmasked ",dry," / ",without_sea," / ",old_sea)
	ok = _expect(_delta(dry,without_sea)<0.01 and _delta(dry,old_sea)>0.08,
		"dry floor matches the floor without ocean; unmasked ocean covers it") and ok
	trial.sea_mask.build(trial.ship.flood_render_boxes())
	trial._sync_sea_mask(true)

	view.global_position = trial.hull.to_global(Vector3(-17.,2.4,8.0))
	aim.call(Vector3(-17.,0.,8.0))
	var outside: Color = await _pixel()
	ocean.hide()
	var background: Color = await _pixel()
	ocean.show()
	ok = _expect(_delta(outside,background)>0.08,"ocean remains visible outside") and ok

	view.global_position = trial.hull.to_global(Vector3(-17.,2.4,0.8))
	aim.call(Vector3(-17.,0.2,0.8))
	var first: int = trial.ship.make_breach(0,0.2,0.35)
	trial.ship.advance_ticks(1200)
	# Судно движется с водой: камеру вновь ставим над тем же участком днища.
	view.global_position = trial.hull.to_global(Vector3(-17.,2.4,0.8))
	aim.call(Vector3(-17.,0.2,0.8))
	trial.inside.refresh(true)
	var flooded: Color = await _pixel()
	print("WATER RENDER: flooded ",flooded," at ",trial.ship.flood_volume_m3()," m³")
	ok = _expect(first>=0 and trial.ship.flood_volume_m3()>1.0 and
		trial.inside.mesh!=null and _delta(dry,flooded)>0.1,
		"a real breach shows water over the previously dry floor") and ok
	# Обычная камера, без прогулки и прозрачной обшивки. Смотрим
	# на то же зеркало воды, как через открытый участок сверху.
	walker.stop()
	var orbit: Camera3D = trial.get_node("Camera")
	orbit.set_process(false)
	orbit.global_transform=view.global_transform
	orbit.global_position=trial.hull.to_global(Vector3(-17.,4.0,0.8))
	orbit.make_current()
	var exterior: Color = await _pixel()
	var exterior_visible: bool = trial.inside.visible
	trial.inside.hide()
	var unrendered: Color = await _pixel()
	trial.inside.visible=exterior_visible
	print("WATER RENDER: exterior/without mesh ",exterior," / ",unrendered,
		"; visible: ",exterior_visible,"; original material: ",trial.hull.material_override==trial.inside.original)
	ok = _expect(not trial.inside.button.button_pressed and not walker.active and
		trial.inside.visible and trial.hull.material_override==trial.inside.original and
		_delta(unrendered,exterior)>0.1,
		"normal camera sees flood water without x-ray or walking") and ok
	print("ACCEPTANCE WATER RENDER: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
