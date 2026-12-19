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
	ok=(await liner_waterline()) and ok
	print("ACCEPTANCE WATER RENDER: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)


func _frame() -> Image:
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	return get_viewport().get_texture().get_image()


func liner_waterline() -> bool:
	var tree:=get_tree()
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Лайнер · 270 м"):
		return false
	editor.handoff_to_simulation()
	await tree.scene_changed
	var trial=tree.current_scene
	if trial.ship.can_process():
		trial._toggle_pause()
	var cam: Camera3D=trial.get_node("Camera")
	cam.set_process(false)
	cam.global_position=Vector3(10,260,90)
	cam.look_at(Vector3.ZERO,Vector3(0,0.2,1.0))
	cam.make_current()
	trial.get_node("HUD").hide()
	var mesh: MeshInstance3D=trial.ocean
	var mat: ShaderMaterial=mesh.mesh.material
	var sections: int=mat.get_shader_parameter("loft_frames")
	var hull: MeshInstance3D=trial.hull
	var visible_sea := await _frame()
	var at_tips: Array[Vector2i] = []
	for fraction in [0.035,0.965]:
		var box := hull.get_aabb()
		var p := hull.to_global(Vector3(lerpf(box.position.x,box.end.x,fraction),0,box.size.z*0.36))
		at_tips.append(Vector2i(cam.unproject_position(Vector3(p.x,0.0,p.z))))
	# Сравнение со старой маской ОГП: она отрезает море в обоих углах,
	# хотя в этих точках нет ни борта, ни затопленного отсека.
	trial.has_loft_mask=false
	mat.set_shader_parameter("loft_frames",0)
	trial.sea_mask.build(trial.ship.flood_render_boxes())
	trial._sync_sea_mask(true)
	var old_mask := await _frame()
	trial.sea_mask.build(PackedVector3Array())
	trial._sync_sea_mask()
	var bare_ocean := await _frame()
	var ok := sections>2
	for p in at_tips:
		ok=_expect(_delta(visible_sea.get_pixelv(p),bare_ocean.get_pixelv(p))<0.015 and
			_delta(visible_sea.get_pixelv(p),old_mask.get_pixelv(p))>0.06,
			"liner tip: exact contour leaves water where the old box exposed the sky") and ok
	trial.has_loft_mask=true
	mat.set_shader_parameter("loft_frames",sections)
	trial._sync_sea_mask()
	# Проверяем реальную растеризацию пены, но задаём прямолинейное
	# движение напрямую, чтобы не зависеть от тяги и времени отрисовки.
	trial.set_process(false)
	var pose := hull.global_transform
	for i in 12:
		pose.origin+=Vector3(0.7,0,0)
		trial.wake.follow(pose,0.10,true)
	var with_wake := await _frame()
	var tail: Vector2i=Vector2i(cam.unproject_position(Vector3(hull.get_aabb().position.x-17.0,0,0)))
	ok=_expect(trial.wake.strength>0.5 and
		_delta(with_wake.get_pixelv(tail),visible_sea.get_pixelv(tail))>0.04,
		"moving liner visibly leaves foam behind on the rendered ocean") and ok
	trial.wake.follow(pose,0.10,false)
	var still := await _frame()
	ok=_expect(_delta(still.get_pixelv(tail),visible_sea.get_pixelv(tail))<0.015,
		"stopping the effect restores clean water with no extra geometry") and ok
	# Отдельная струя не требует движения корпуса или следа от его хода.
	var aft := hull.get_aabb().position.x
	mat.set_shader_parameter("prop_origin",Vector2(aft,0))
	mat.set_shader_parameter("prop_axis",Vector2(-1,0))
	mat.set_shader_parameter("prop_size",Vector2(45,5))
	mat.set_shader_parameter("prop_strength",0.85)
	var foam := await _frame()
	var strongest := 0.0
	for x in range(9,24,2):
		var pixel := Vector2i(cam.unproject_position(Vector3(aft-x,0,0)))
		strongest=maxf(strongest,_delta(foam.get_pixelv(pixel),still.get_pixelv(pixel)))
	ok=_expect(strongest>0.06,"propeller jet foams independently of hull movement") and ok
	mat.set_shader_parameter("prop_strength",0.0)
	return ok
