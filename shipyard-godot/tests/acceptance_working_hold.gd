extends Node
## Полный интерфейс рейса, переход к причалу ускорен перестановкой точки допуска.
var ok:=true

func _ready() -> void:
	exercise.call_deferred()

func check(okay: bool, message: String) -> void:
	print("WORKING HOLD: ", message, ": ", okay)
	ok=ok and okay


func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file(TrialSession.EDITOR)
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Грузовой пароход · 136 м"):
		printerr(editor._status.text)
		tree.quit(1)
		return
	editor.find_child("ProjectMenu",true,false).get_popup().id_pressed.emit(10)
	await tree.scene_changed
	var trial=tree.current_scene
	var trade=trial.working_hold
	if trade==null:
		printerr("Трюм не появился в свободном рейсе")
		tree.quit(1)
		return
	trial.slipway.start.pressed.emit()
	trial.slipway._process(trial.slipway.duration)
	trade.refresh(true)
	var empty: Dictionary=JSON.parse_string(trial.ship.working_hold_report())
	check(trade._load.disabled and empty.manifest==null,"у стапеля нельзя принять груз мимо причала")
	check(trial.onboard._parts.any(func(p): return p.kind=="stairs" and p.name=="Трап в грузовой трюм"),
		"в проекте есть трап через грузовой люк")
	var berth := _nearby(trade)
	trade._origin=berth
	trade.refresh(true)
	check(trade._load.disabled,"погрузка требует открытый люк")
	var hatch: int=empty.hatches[0].index
	check(trial.ship.order_opening(hatch,true,0.0),"действующий приказ открыть крышку")
	trial.ship.advance_ticks(2)
	trade.refresh(true)
	check(not trade._load.disabled,"у причала с открытым люком можно принять заказ")
	trade._stow.select(1)
	trade._load.pressed.emit()
	var loaded: Dictionary=JSON.parse_string(trial.ship.working_hold_report())
	check(loaded.manifest!=null and loaded.manifest.kg>=300000. and loaded.manifest.layout=="fore",
		"погрузка стали меняет массу судна")
	check(trade._boxes.get_child_count()>0,"груз виден в трюме и имеет коллизию")
	trial.onboard.request_start()
	for i in 12:
		await tree.physics_frame
	check(trial.onboard.active,"можно выйти на палубу для осмотра трюма")
	if trial.onboard.active:
		# Встаём перед трапом, но спускаемся обычным управлением игрока.
		trial.onboard.actor.position=Vector3(33.65,9.12,2.55)
		trial.onboard.actor.rotation.y=PI/2.0
		trial.onboard.fall_speed=0.0
		Input.action_press("walk_forward")
		for i in 480:
			await tree.physics_frame
			if trial.onboard.actor.position.y<5.24 or not trial.onboard.active:
				break
		Input.action_release("walk_forward")
		print("WORKING HOLD walk: ",trial.onboard.actor.position)
		check(trial.onboard.active and trial.onboard.actor.position.y<5.35,
			"игрок спускается по трапу через открытый люк")
		trial.onboard.stop()
	trial.ship.advance_ticks(2400)
	var report: Dictionary=JSON.parse_string(trial.ship.working_hold_report())
	print("WORKING HOLD hydro: ",empty.draft," -> ",report.draft," trim ",empty.trim," -> ",report.trim)
	check(report.draft>empty.draft+0.07 and report.trim>empty.trim+0.07,
		"осадка растёт, нос садится глубже")
	var saved: String=trial.ship.trial_save()
	check(not saved.is_empty() and trial.ship.load_trial(saved),"рейс с грузом восстанавливается")
	if not trial.ship.last_error().is_empty():
		printerr(trial.ship.last_error())
	var restored: Dictionary=JSON.parse_string(trial.ship.working_hold_report())
	check(restored.manifest==loaded.manifest,"размещение и масса восстановились из записи рейса")
	trade._origin={}
	trade._destination={}
	trade.refresh(true)
	check(trade._unload.disabled,"нельзя выгрузить груз и получить плату в море")
	trade._destination=_nearby(trade)
	trade.refresh(true)
	check(not trade._unload.disabled,"у точки назначения доступна выгрузка")
	trade._unload.pressed.emit()
	var sold: Dictionary=JSON.parse_string(trial.ship.working_hold_report())
	check(sold.manifest==null and sold.earnings==1600 and trade._boxes.get_child_count()==0,
		"в точке назначения трюм пуст, выплата начислена один раз")
	trade._unload.pressed.emit()
	check(JSON.parse_string(trial.ship.working_hold_report()).earnings==sold.earnings,
		"повторная выгрузка не начисляет деньги")
	print("ACCEPTANCE WORKING HOLD: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)


func _nearby(trade: Node3D) -> Dictionary:
	var p:=Vector2(trade.global_position.x,trade.global_position.z)
	var along:=Vector2(trade.global_basis.x.x,trade.global_basis.x.z).normalized()
	var water:=along.orthogonal()
	return {"point":p-water*10.0,"tangent":along,"water":water,"half":150.0}
