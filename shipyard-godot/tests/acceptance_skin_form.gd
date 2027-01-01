extends Node
## Попадаем через F7 по исходной и деформированной геометрии в свободном рейсе.
const Members := preload("res://scripts/bench/loft_members.gd")
var ok := true
var tree: SceneTree
var game
var lens: Camera3D
var capture := OS.get_environment("DENT_FRAMES")

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	if not value:
		ok=false
		push_error(label)

func look(point: Vector3, offset: Vector3) -> void:
	lens.global_position=game.hull.to_global(point+offset)
	lens.look_at(game.hull.to_global(point))

func photo(label: String, point: Vector3, offset: Vector3) -> void:
	var single:=OS.get_environment("DENT_SHOT")
	if capture.is_empty() or (not single.is_empty() and single!=label):
		return
	look(point,offset)
	game._sync_sea_mask()
	for i in 3:
		await RenderingServer.frame_post_draw
		var scroll=game.strength_panel.get_child(0)
		if scroll is ScrollContainer:
			scroll.scroll_vertical=0
	tree.root.get_texture().get_image().save_png(capture.path_join(label+".png"))

func click(p: Vector3) -> void:
	var probe=game.ice_probe
	look(p,Vector3(0.,.04,1.3))
	probe.aim.button_pressed=true
	var event:=InputEventMouseButton.new()
	event.button_index=MOUSE_BUTTON_LEFT
	event.pressed=true
	event.position=lens.unproject_position(game.hull.to_global(p))
	game._unhandled_input(event)
	check(not probe.aim.button_pressed and probe.aim.disabled,"Удар через F7")
	game.ship.advance_ticks(120)
	game._steel_state()
	game.inside.refresh(true)
	game._update_strength()
	print("УДАР ",probe.notice.text," ",probe.report.text," ",game.ship.skin_dents())

func exercise() -> void:
	tree=get_tree()
	tree.current_scene=null
	tree.root.content_scale_size=Vector2i(1440,900)
	tree.root.size=Vector2i(1440,900)
	var previous=ClassDB.instantiate("ShipSim")
	var prior:=FileAccess.get_file_as_string("res://tests/fixtures/skin-213c914.json")
	check(previous.load_trial(prior) and previous.state_hash()=="9715c9fc525422fc" and JSON.parse_string(previous.replay_verify()).ok,"Повтор до пластической деформации")
	previous.free()
	var file:=FileAccess.get_file_as_string("res://blueprints/rivet_seam.json")
	TrialSession.reset()
	if TrialSession.launch(file,false,-1,true,false,false,false,true)!=OK:
		tree.quit(1)
		return
	await tree.scene_changed
	game=tree.current_scene
	game.slipway.start.pressed.emit()
	game.slipway._process(game.slipway.duration)
	game.slipway.effects.stop(true)
	game.process_mode=Node.PROCESS_MODE_DISABLED
	game.ship.advance_ticks(8)
	game._update_hud()
	game.strength_panel.visible=true
	for key in ["overview","voyage","helm"]:
		game.voyage_panels.entries[key].hidden=true
	game.voyage_panels._refresh_visibility()
	game._sync_sea_mask()
	game._update_strength()
	lens=tree.root.get_camera_3d()
	lens.near=.025
	var ship=game.ship
	var form=game.skin_form
	var base: String=ship.trial_save()
	var pin: Array=game.fasteners.by_key[40].pins[0]
	var target: OptionButton=game.rivet_probe.target
	target.select(target.get_item_index(40))
	target.item_selected.emit(target.selected)
	game.rivet_probe.number.value=1
	var point:=Members.world(pin[0])
	var center:=point+Vector3(-.25,.04,0.)
	var camera:=Vector3(-1.5,.38,1.1)
	var shell: Mesh=game.hull.mesh
	var batches=game.hull.get_node("LoftMembers").find_children("*","MultiMeshInstance3D",false,false)
	var ribs: MultiMeshInstance3D=batches[0]
	var count:=ribs.multimesh.instance_count
	await photo("intact",center,camera)
	var prev:=0.
	for i in 4:
		click(point+form.shift(point))
		var stats: PackedFloat64Array=ship.skin_damage()
		check(stats[0]==1 and stats[1]>prev and stats[2]>0.,"Одна вмятина растёт, шпангоут гнётся")
		check(ship.side_breach_marks().is_empty(),"Лист удержал нагрузку")
		prev=stats[1]
	check(game.hull.mesh!=shell and game.hull.mesh.surface_get_array_len(0)>shell.surface_get_array_len(0),"Лист подразделён")
	# Dummy возвращает Transform3D.IDENTITY вместо матрицы экземпляра.
	if DisplayServer.get_name()!="headless":
		check(ribs.multimesh.instance_count>count,"Подразделены шпангоуты")
	check(absf(form.shift(point).length()-prev)<.0001,"Глубина совпадает с Rust")
	check(form.shift(Vector3(point.x,point.y,-point.z))==Vector3.ZERO,"Второй борт цел")
	check(game.frame_steel.get_shader_parameter("dent_count")==1 and game.sea_material.get_shader_parameter("dent_count")==1,"Маска набора и моря следует за бортом")
	var nearby:=point+Vector3(.04,0.,0.)
	var aimed: Array=form.pick(game.hull.mesh,nearby+Vector3.BACK,Vector3.FORWARD)
	check(not aimed.is_empty() and aimed[0].distance_to(point)>.03,"Отдельный удар рядом не притягивается к центру")
	var dry: PackedFloat64Array=ship.rivet_detail(40)
	check(dry[0]==5 and dry[4]>0. and dry[5]==0. and ship.flood_volume_m3()==0.,"Открытый шов выше ватерлинии остаётся сухим")
	await photo("dent",center,camera)
	await photo("frame",point+Vector3(.16,.15,0.),Vector3(1.13,.14,-.96))
	var before: String=ship.trial_save()
	var hash_at_dent: String=ship.state_hash()
	game.ice_probe.energy.select(2)
	click(point+form.shift(point))
	check(not ship.side_breach_marks().is_empty(),"Удар 100 кДж по вмятине пробивает лист")
	check(JSON.parse_string(ship.replay_verify()).ok,"Повтор попаданий")
	await photo("pierced",center,camera)
	check(ship.load_trial(before) and ship.state_hash()==hash_at_dent,"Открытие рейса с вмятиной")
	game._steel_state()
	game.inside.refresh(true)
	check(absf(form.shift(point).length()-prev)<.0001 and ship.side_breach_marks().is_empty(),"Восстановление формы до пробоя")
	check(ship.load_trial(base),"Возврат к целому судну")
	game._steel_state()
	game.inside.refresh(true)
	game._update_strength()
	check(game.frame_steel.get_shader_parameter("dent_count")==0,"Маска набора восстановлена")
	check(game.hull.mesh==shell and ribs.multimesh.instance_count==count,"Восстановлены исходный лист и набор")
	click(point)
	check(ship.side_breach_marks().is_empty(),"Та же энергия по целому листу без пробоя")
	await underwater_seam(base)
	game.queue_free()
	await tree.process_frame
	await tree.process_frame
	print("SKIN FORM PASS ",ok)
	tree.quit(0 if ok else 1)

# Нижний ряд на том же борту. Сопоставляем начало реальной полосы струи
# с помятой кромкой, затем ставим пластырь и сверяем объём воды.
func underwater_seam(base: String) -> void:
	var ship=game.ship
	check(ship.load_trial(base),"Загрузка перед ударом в скулу")
	game._steel_state()
	game.inside.refresh(true)
	game._update_strength()
	game.ice_probe.energy.select(1)
	var target: OptionButton=game.rivet_probe.target
	target.select(target.get_item_index(42))
	target.item_selected.emit(target.selected)
	game.rivet_probe.number.value=2
	var pin: Array=game.fasteners.by_key[42].pins[1]
	click(Members.world(pin[0]))
	var slots: PackedVector4Array=ship.rivet_slits()
	var water: float=ship.flood_volume_m3()
	var stats: PackedFloat64Array=ship.rivet_detail(42)
	if slots.size()!=2 or water<=0. or not game.inside.mesh:
		check(false,"После удара в скулу открылась одна мокрая кромка")
		return
	check(stats[5]>0. and ship.side_breach_marks().is_empty(),"Вода идёт только по шву")
	var p: Vector4=(slots[0]+slots[1])*.5
	var raw:=Vector3(p.x,p.y,p.z)
	var delta: Vector3=game.skin_form.shift(raw)
	var arrays: Array=game.inside.mesh.surface_get_arrays(0)
	var xyz: PackedVector3Array=arrays[Mesh.ARRAY_VERTEX]
	var uv: PackedVector2Array=arrays[Mesh.ARRAY_TEX_UV]
	var center:=Vector3.ZERO
	var n:=0
	for i in uv.size():
		if uv[i].x==0. and uv[i].y==11.25:
			center+=xyz[i]
			n+=1
	center/=maxi(n,1)
	var error:=center.distance_to(raw+delta)
	print("Шов под водой · сдвиг ",delta.length()," м · ошибка ",error," м · расход ",stats[5]," м³/с · объём ",water," м³")
	check(n>0 and delta.length()>.01 and error<.0001,"Центр струи на деформированной кромке")
	var hits: PackedVector4Array=ship.flood_impacts_at(PackedVector4Array())
	check(absf(hits[0].w-stats[5])<1e-8,"Рябь и расход совпадают")
	await photo("wet",raw+delta+Vector3(.06,.08,-.09),Vector3(.24,.22,-.48))
	check(ship.order_patch(int(slots[1].w),0.,0.),"Заделка шва")
	ship.advance_ticks(120)
	game._steel_state()
	game.inside.refresh(true)
	check(ship.flood_impacts_at(PackedVector4Array())[0].w==0. and ship.flood_volume_m3()==water,"Струя исчезла, вода осталась")
	check(game.skin_form.shift(raw)==delta,"Пластырь не выправил металл")
	check(JSON.parse_string(ship.replay_verify()).ok,"Повтор затопления после смятия")
