extends Node
## Полный ход, боковой ветер, отдельная проверка заливания и клапанов.
var ok:=true
var path:=OS.get_environment("PLUME_FRAMES")
var ship:Node
var trial:Node
var cam:Camera3D
var movie:=OS.get_environment("PLUME_MOVIE")
var frame:=0

# В ролике сохраняем каждый шестой тик, т.е. 20 кадров в секунду.
func film(seconds:float):
	if movie=="": return
	for i in roundi(seconds*20):
		ship.advance_ticks(6)
		trial.stack_plume.sync(ship)
		aim()
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(movie.path_join("%03d.png"%frame))
		frame+=1


func _ready():
	run.call_deferred()

func check(good:bool,what:String):
	print("PLUME ",what," ",good)
	ok=ok and good

func shot(title:String):
	if path=="": return
	for i in 2: await get_tree().process_frame
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(path.path_join(title+".png"))

func aim():
	var mid:Vector3=ship.global_position+Vector3(0.,10.75,-3.3)
	cam.global_position=mid+Vector3(14.,1.4,6.)
	cam.look_at(mid)
	cam.fov=39.

func run():
	var source:=FileAccess.get_file_as_string("res://blueprints/steam_trial.json")
	var tree:=get_tree()
	tree.current_scene=null
	TrialSession.launch(source)
	await tree.scene_changed
	trial=tree.current_scene
	ship=trial.ship
	if ship.can_process(): trial._toggle_pause()
	var plume=trial.stack_plume
	cam=Camera3D.new()
	trial.add_child(cam)
	cam.current=true
	trial.get_node("HUD").hide()
	aim()
	check(ship.stack_plume().is_empty(),"Холодные трубы")
	check(ship.set_wind_only(4.,90.) and ship.stoke(2),"Ветер и прогретая установка")
	ship.set_controls(ship.trial_thrust_limit(),0.)
	ship.advance_ticks(720)
	plume.sync(ship)
	aim()
	var snapshot:PackedFloat64Array=ship.stack_plume()
	var saved:String=ship.trial_save()
	print("SMOKE ",snapshot.size()/8," ",snapshot.slice(0,8)," ",snapshot.slice(-8))
	check(plume.smoke_count==360 and plume.steam_count==0 and snapshot[5]<-15.,"Два шлейфа уходят по ветру")
	await shot("plume")
	check(ship.stack_plume()==snapshot,"Пауза сохраняет рисунок")
	check(ship.stoke(0),"Погасить")
	ship.advance_ticks(120)
	var coast:PackedFloat64Array=ship.stack_plume()
	check(coast.size()==snapshot.size() and coast[-6]>=0.999,"Подача прекращена, остаточный шлейф движется")
	check(ship.load_trial(saved) and ship.stack_plume()==snapshot,"Восстановление шлейфа из повтора")
	await relief(source)
	await flooding(source)
	print("ACCEPTANCE PLUME ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)

func relief(source:String):
	check(ship.load_trial_design(source) and ship.stoke(2) and ship.stoke(3),"Форсаж на стоянке")
	ship.set_blackbox_stride(12)
	ship.set_wind_only(3.,90.)
	ship.advance_ticks(120*150)
	var state:Dictionary=JSON.parse_string(ship.steam_report())
	var plume=trial.stack_plume
	plume.sync(ship)
	trial.steam_panel.refresh()
	var lost:float=state.boilers[0].vented+state.boilers[1].vented
	check(trial.steam_panel.summary.text.contains("%.2f кг"%lost),"Суммарные потери через клапаны на панели")
	print("VALVE ",state.boilers[0].vented," kg, ",plume.steam_count)
	check(state.boilers[0].relief and plume.steam_count>0,"Выпуск пара при открытии клапанов")
	aim()
	await shot("relief")
	await film(2.)
	ship.stoke(1)
	if movie!="": await film(3.)
	else: ship.advance_ticks(360)
	plume.sync(ship)
	check(plume.steam_count==0 and plume.smoke_count>0,"Клапаны закрылись, остаток пара рассеялся")

# Godot читает все числа как float. При упаковке вернём целые индексы и координаты.
func integers(value):
	if value is Dictionary:
		for key in value: value[key]=integers(value[key])
	elif value is Array:
		for i in value.size(): value[i]=integers(value[i])
	elif value is float and value==floor(value):
		return int(value)
	return value

func flooding(source:String):
	# Тяжёлая обшивка для большей осадки, отдельная выгородка котла №3.
	var design:Dictionary=JSON.parse_string(source)
	for f in design.frames: f.plate_thickness=0.052
	for pair in [[[-1.35,-4.2,0.75],[-1.35,0.,4.6]],[[3.1,-4.2,0.75],[3.1,0.,4.6]],[[-1.35,0.,0.75],[3.1,0.,4.6]]]:
		design.parts.append({"kind":"wall","a":pair[0],"b":pair[1],"material":"steel"})
	if not ship.load_trial_design(JSON.stringify(integers(design),"",true,true)) or not ship.attach_build():
		check(false,ship.last_error())
		return
	print("DRAFT ",JSON.parse_string(ship.state_report()).draft_m," m ",JSON.parse_string(ship.trial_save()).recipe.mass_kg," kg")
	ship.set_blackbox_stride(12)
	ship.set_wind_only(4.,90.)
	ship.stoke(2)
	ship.set_controls(ship.trial_thrust_limit(),0.)
	var cells:Array=JSON.parse_string(ship.flooding_report()).compartments
	var opening:=-1
	for i in cells.size():
		var b:Array=cells[i].bounds_m
		if b[0]<=0. and b[3]>0. and b[1]<0. and b[2]<=1. and b[5]>1.:
			opening=ship.make_breach(i,0.25,0.95)
			break
	check(opening>=0,"Пробоина у котла №3")
	var plume=trial.stack_plume
	if movie!="":
		ship.advance_ticks(120*22)
		await film(2.)
	var wet:=-1.
	for i in 120:
		if movie!="": await film(0.5)
		else: ship.advance_ticks(60)
		var state:Dictionary=JSON.parse_string(ship.steam_report())
		if state.boilers[0].wet:
			wet=ship.simulation_time()
			print("QUENCH ",wet," s ",ship.flood_volume_m3()," m3")
			break
	check(wet>0.,"Вода достигла топки")
	if wet<=0.: return
	plume.sync(ship)
	aim()
	await shot("wet")
	if movie!="": await film(4.)
	ship.advance_ticks(120*(5 if movie!="" else 9))
	plume.sync(ship)
	var trail:PackedFloat64Array=ship.stack_plume()
	var only_second:=not trail.is_empty()
	for i in range(0,trail.size(),8): only_second=only_second and int(trail[i])==39
	check(only_second,"Через девять секунд дымит только труба №39")
	aim()
	await shot("single")
