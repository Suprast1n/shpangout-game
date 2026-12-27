extends Node
var ok:=true

func _ready():
	exercise.call_deferred()

func check(value:bool,label:String):
	print("LEAK ",label," ",value)
	ok=ok and value

func snap(title:String):
	var path:=OS.get_environment("LEAK_FRAMES")
	if path!="":
		for i in 3: await get_tree().process_frame
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(path.path_join(title+".png"))

func exercise():
	var tree:=get_tree()
	# В headless окно 64×64 оставляет нулевую высоту для области осмотра.
	if DisplayServer.get_name()=="headless": tree.root.size=Vector2i(1280,720)
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var e=tree.current_scene
	if not e.load_preset("Ладога · осушительная магистраль"):
		print(e._status.text)
		tree.quit(1)
		return
	for i in 3: await tree.process_frame
	e.handoff_to_simulation()
	if is_instance_valid(e) and e.is_inside_tree():
		print("ERROR ",e._status.text)
		tree.quit(1)
		return
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process(): trial._toggle_pause()
	check(ship.stoke(2),"Котлы под парами")
	trial.dcc.show()
	trial._update_hud()
	var rows:Array=trial._pump_rows
	var left=rows[0].intakes[0]
	var right=rows[1].intakes[0]
	left.breach.pressed.emit()
	right.breach.pressed.emit()
	ship.advance_ticks(120*12)
	trial._update_hud()
	right.button.pressed.emit()
	ship.advance_ticks(120*8)
	trial._update_hud()
	var initial:=read_pumps(ship,"до разрыва")
	var checkpoint:String=ship.trial_save()
	check(not initial[0].intakes[0].wet and initial[1].intakes[0].wet and initial[0].bilge.rate>0.,"Вода только у правого приёмника")
	ship.advance_ticks(120*6)
	var control:=read_pumps(ship,"исправная")
	var healthy:float=ship.flood_volume_m3()
	check(ship.load_trial(checkpoint),"Возврат к той же аварии")
	trial._update_hud()
	left.coupling.pressed.emit()
	ship.advance_ticks(120*6)
	trial._update_hud()
	var loss:=read_pumps(ship,"подсос")
	var t:Dictionary=loss[0].intakes[0]
	check(t.damaged and t.air_rate>0. and t.leak_rate==0. and t.total==0.,"Из сухой ветви идёт воздух")
	check(loss[0].bilge.rate<control[0].bilge.rate and ship.flood_volume_m3()>healthy,"Подсос снизил подачу воды")
	check(left.coupling.disabled and left.damage.visible and not ship.order_coupling(0,0,false),"Ремонт до закрытия недоступен")
	await snap("leak-air")
	var key:=Vector2i(40,0)
	var mesh=trial.blocks.bilges.couplings[key].sleeve
	check(not mesh.visible,"Муфта разошлась")
	if OS.get_environment("LEAK_FRAMES")!="":
		var cam:=Camera3D.new()
		trial.blocks.add_child(cam)
		cam.current=true
		cam.fov=52.
		cam.position=Vector3(-1.68,1.52,2.88)
		cam.look_at(trial.blocks.to_global(Vector3(-0.98,0.90,2.28)))
		trial.get_node("HUD").hide()
		await snap("leak-fitting")
		trial.get_node("HUD").show()
		cam.queue_free()
	left.button.pressed.emit()
	ship.advance_ticks(120*4)
	var waiting:=read_pumps(ship,"до закрытия")
	check(waiting[0].bilge.air_rate>0.,"Клапан ещё открыт")
	ship.advance_ticks(120*2)
	trial._update_hud()
	var recovered:=read_pumps(ship,"изолирована")
	check(recovered[0].bilge.air_rate==0. and recovered[0].bilge.rate>loss[0].bilge.rate and recovered[0].intakes[0].damaged,"Закрытие восстановило откачку")
	check(not left.coupling.disabled,"Хомут доступен")
	left.coupling.pressed.emit()
	ship.advance_ticks(120*5)
	trial._update_hud()
	check(left.button.disabled and left.coupling.disabled and not ship.order_intake(0,0,true,-1.),"Ветвь заблокирована на время ремонта")
	await snap("leak-repair")
	var saved:String=ship.trial_save()
	ship.advance_ticks(120*26)
	trial._update_hud()
	var fixed:=read_pumps(ship,"хомут")
	check(not fixed[0].intakes[0].damaged and not fixed[0].intakes[0].open and mesh.visible,"Муфта заделана, клапан остался закрытым")
	var expected:String=ship.state_hash()
	check(JSON.parse_string(ship.replay_verify()).ok,"Повтор с ремонтом")
	check(ship.load_trial(saved),"Загрузка во время ремонта")
	ship.advance_ticks(120*26)
	check(ship.state_hash()==expected,"Результат ремонта воспроизвёлся")
	trial._update_hud()
	left.button.pressed.emit()
	ship.advance_ticks(120*6)
	var after:=read_pumps(ship,"возврат в строй")
	check(after[0].intakes[0].open and after[0].bilge.air_rate==0.,"Повторное открытие без подсоса")
	print("ACCEPTANCE COUPLING ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)

func read_pumps(ship,label:String)->Array:
	var p:Array=JSON.parse_string(ship.flooding_report()).pumps
	var b:Dictionary=p[0].bilge
	var diff:float=b.total+p[1].bilge.total-p[0].intakes[0].total-p[1].intakes[0].total
	print("LEAK ",label," t ",ship.simulation_time()," water ",ship.flood_volume_m3()," Q ",b.rate," air ",b.air_rate," steam ",b.consumed," pumped ",b.total)
	check(absf(diff)<1e-8 and absf(ship.flood_balance()[5])<1e-8,"Баланс воды")
	return p
