extends Node
var e
var y
var ok:=true
func _ready():
	call_deferred("exercise")

func check(value:bool,what:String):
	print("YARD ",what," ",value)
	ok=ok and value

func settle():
	for i in 4: await get_tree().process_frame

func snap(title:String):
	await settle()
	var path:=OS.get_environment("YARD_FRAMES")
	if path!="":
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(path.path_join(title+".png"))

func exercise():
	e=load("res://scenes/editor.tscn").instantiate()
	add_child(e)
	y=e.yard
	await settle()
	check(e.hull.name=="Ладога" and e.hull.frames.size()==17,"Корпус")
	var stage=e.bench.stage
	var m=stage.frame_profiles
	check(m.stations.size()==71 and m.walls.mesh!=null,"71 рама и стены")
	check(not stage.grid.visible and not stage.building,"Без блочной кисти и сетки")
	var report: Dictionary=e.refresh_panel()
	print("DESIGN ",report.get("draft_m")," ",report.get("gm_m")," ",e._status.text)
	check(not report.is_empty(),"Гидростатика")
	var probe:Dictionary=e.run_probe(1.)
	print("PROBE ",probe," ",e._probe_label.text)
	check(probe.ok,"Спуск")
	check(e.ship.load_trial_design(e.canonical) and e.ship.attach_build(),"Ходовая проба")
	var drive:PackedFloat64Array=e.ship.installed_drive_report()
	print("DRIVE ",drive)
	check(drive.size()==5 and drive[1]==18 and drive[4]>0.,"Связь вала с винтом")
	e.ship.set_controls(e.ship.trial_thrust_limit()*0.55,0.)
	e.ship.advance_ticks(360)
	print("YARD speed ",e.ship.forward_water_speed())
	check(e.ship.forward_water_speed()>0.01,"Движение с замкнутым контуром")
	var cut:Dictionary=e.bench.data.duplicate(true)
	cut.links=cut.links.filter(func(l):return l.channel!="fluid")
	var offline:String=e.ship.edit_blueprint(e.canonical,JSON.stringify({"kind":"workbench","data":cut}))
	check(e.ship.load_trial_design(offline) and e.ship.installed_drive_report()[1]==-1,"Без возврата воды нет тяги")
	var orig:String=e.canonical
	await snap("outside")
	for i in [1,2,3,4,5,6]:
		y.tabs[i].pressed.emit()
		await snap("page%d"%i)
	check(e.canonical==orig,"Режимы не меняют судно")
	y.open_page(5)
	y._inspect(1)
	e.bench._fit_boxes(e.bench.data.blocks.slice(0,5))
	await snap("engine")
	y.fields.Y.value=-0.3
	var mat:=OptionButton.new()
	mat.add_item("Сталь")
	y._put(mat)
	mat.free()
	check(e.bench._find(1).at[1]==-120 and e.bench.data.links.size()==7,"Перенос машины со связями")
	e.undo()
	check(e.canonical==orig,"Отмена монтажа")
	y.open_page(1)
	y._run_select(2)
	y.fields.pitch.value=0.6
	y._runs_apply(false)
	check(m.stations.size()==83 and e.hull.frames.size()==17,"Шпация при тех же обводах")
	e.undo()
	check(e.canonical==orig,"Отмена шпации")
	e.redo()
	check(m.stations.size()==83,"Повтор")
	y.open_page(3)
	e._edit_plan(y.Parts.wall(false,1.2,-11.,-8.,0.,4.6,"steel"))
	check(e.hull.parts.size()==5,"Продольная стенка")
	var copy:String=e.canonical
	check(e.save_to("user://yard-test.json"),"Сохранение")
	e.load_preset("Пустой стапель")
	await snap("empty")
	y._seed()
	await settle()
	check(not stage.building and not stage.grid.visible,"Пустой стапель без кисти")
	check(e.hull.frames.size()==17 and e.hull.profiled_keel,"Собственный киль")
	y._runs_apply(false)
	check(m.stations.size()==65,"Серия с пустого стапеля")
	y.open_page(2)
	y._add_deck("Второе дно")
	await settle()
	check(e.hull.get("decks",[]).size()==1 and e.hull.decks[0].follow_hull,"Второе дно между бортами")
	y.open_page(1)
	y.chosen="beam"
	y._rebuild()
	y.fields.Z.value=2.
	y._fit_beam()
	check(y.fields.y.value>6. and y.fields.y.value<8.4,"Длина бимса по раме")
	var steel:=OptionButton.new()
	steel.add_item("Сталь")
	y._put(steel)
	steel.free()
	check(e.bench.data.blocks.size()==1 and e.bench.data.blocks[0].kind=="beam","Монтаж на собственном корпусе")
	check(e.load_from("user://yard-test.json") and copy==e.canonical,"Загрузка")
	print("ACCEPTANCE YARD ","PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)
