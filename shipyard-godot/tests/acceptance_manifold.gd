extends Node
var ok:=true

func _ready():
	exercise.call_deferred()

func check(value:bool,label:String):
	print("MAIN ",label," ",value)
	ok=ok and value

func snap(title:String):
	var path:=OS.get_environment("MAIN_FRAMES")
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
	var y=e.yard
	y.open_page(5)
	var original:String=e.canonical
	y._show_pipes(true,true)
	var tool=y.pipe_tool
	var stage=y.stage
	check(tool.pumps.size()==2 and tool.joints.size()==1,"Два привода и одна коробка")
	stage.yaw=-1.57
	stage.pitch=1.54
	stage.target=Vector3(-1.35,1.3,0.)
	stage.extent=5.45
	stage._camera()
	await snap("main-yard")
	tool.point.select(tool.via.size())
	tool._select(tool.via.size())
	tool.coords[0].value=-1.35
	var changed_links:Array=tool._links(tool._pump())
	check(changed_links.filter(func(l):return l.has("bilge") and int(l.bilge.manifold.junction_cm[0])==-135).size()==2 and e.canonical==original,"Перенос обеих подводок в предпросмотре")
	tool.coords[0].value=-1.40
	tool._add_branch()
	tool.coords[0].value=-1.30
	tool.dia.value=80
	tool.apply.pressed.emit()
	var changed:String=e.canonical
	check(changed!=original and e.undo() and original==e.canonical and e.redo() and changed==e.canonical,"Добавление ветви, отмена и повтор")
	for i in 3: await tree.process_frame
	check(e.save_to("user://manifold-test.json") and e.load_from("user://manifold-test.json") and e.canonical==changed,"Сохранение ветви")
	for i in 3: await tree.process_frame
	y.open_page(5)
	y._show_pipes(true,true)
	tool=y.pipe_tool
	check(tool.routes.size()==2 and tool.routes[1].diameter_mm==80,"Два приёмника на одном насосе")
	tool._choose_branch(1)
	tool._drop_branch()
	tool.apply.pressed.emit()
	check(y.b.data.links.filter(func(l):return l.has("bilge") and not l.bilge.manifold.get("branches",[]).is_empty()).is_empty(),"Демонтаж отдельной ветви")
	# Порядок связей после повторного монтажа может измениться.
	if not e.load_preset("Ладога · осушительная магистраль"):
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
	var a:=report(ship,"левый")
	check(a[0].intakes[0].open and not a[0].intakes[0].wet and a[1].intakes[0].wet and not a[1].intakes[0].open and a[0].bilge.consumed==0. and a[1].bilge.consumed==0.,"Сухая левая и закрытая правая ветви не расходуют пар")
	await snap("main-dry")
	left.button.pressed.emit()
	right.button.pressed.emit()
	ship.advance_ticks(120*4)
	var b:=report(ship,"задержка")
	check(b[0].intakes[0].open and not b[1].intakes[0].open,"Клапаны ждут экипаж")
	ship.advance_ticks(120*6)
	trial._update_hud()
	var c:=report(ship,"правый")
	check(not c[0].intakes[0].open and c[1].intakes[0].total>0. and c[1].bilge.total==0.,"Насос левого борта работает через правую ветвь")
	await snap("main-switch")
	rows[0].button.pressed.emit()
	var before_switch:String=ship.trial_save()
	ship.advance_ticks(120*20+1)
	var control:float=ship.flood_volume_m3()
	var off:=report(ship,"без резерва")
	check(off[1].bilge.consumed==0. and not off[0].on and not off[1].on,"Оба насоса остановлены")
	check(ship.load_trial(before_switch),"Возврат к остановке основного насоса")
	trial._update_hud()
	rows[1].button.pressed.emit()
	ship.advance_ticks(120*10+1)
	var d:=report(ship,"смена")
	ship.advance_ticks(120*10)
	trial._update_hud()
	var f:=report(ship,"резерв")
	check(ship.flood_volume_m3()<control and f[0].bilge.total==off[0].bilge.total,"Меньше воды при том же времени отключения основного насоса")
	check(f[0].bilge.consumed==d[0].bilge.consumed and f[1].bilge.total>0. and f[1].intakes[0].total>d[1].intakes[0].total and f[0].bilge.total==d[0].bilge.total,"Резерв продолжает забор через ту же правую ветвь")
	await snap("main-reserve")
	right.button.pressed.emit()
	ship.advance_ticks(120*2)
	var saved:String=ship.trial_save()
	var hash_at_save:String=ship.state_hash()
	ship.advance_ticks(120*5)
	var last:=report(ship,"закрыты")
	check(not last[0].intakes[0].open and not last[1].intakes[0].open and last[1].bilge.rate==0.,"Клапаны перекрыты")
	var end_hash:String=ship.state_hash()
	check(JSON.parse_string(ship.replay_verify()).ok,"Повтор")
	check(ship.load_trial(saved) and ship.state_hash()==hash_at_save,"Восстановление с отложенным приказом")
	ship.advance_ticks(120*5)
	check(end_hash==ship.state_hash(),"Итоговый хеш после загрузки")
	print("ACCEPTANCE MANIFOLD ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)

func report(ship,label:String)->Array:
	var p:Array=JSON.parse_string(ship.flooding_report()).pumps
	var diff:float=p[0].bilge.total+p[1].bilge.total-p[0].intakes[0].total-p[1].intakes[0].total
	print("WET ",label," ",p[0].intakes[0].wet," ",p[1].intakes[0].wet)
	print("MAIN ",label," water ",ship.flood_volume_m3()," pumps ",p[0].bilge.total," ",p[1].bilge.total," pickups ",p[0].intakes[0].total," ",p[1].intakes[0].total)
	check(absf(diff)<1e-8 and absf(ship.flood_balance()[5])<1e-8,"Баланс")
	return p
