extends Node
## Район, карта, контракт и отметки глубин используют одну схему.
var ok:=true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("STRAIT: ",label,": ",value)
	ok=ok and value


func exercise() -> void:
	var tree:=get_tree()
	tree.root.size=Vector2i(1280,720)
	tree.current_scene=null
	tree.change_scene_to_file(TrialSession.EDITOR)
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Грузовой пароход · 136 м"):
		tree.quit(1)
		return
	editor.find_child("ProjectMenu",true,false).get_popup().id_pressed.emit(10)
	await tree.scene_changed
	var trial=tree.current_scene
	if not trial.coastal_region or not trial.working_hold or not trial.nautical_chart:
		tree.quit(1)
		return
	var region=trial.coastal_region
	var ship=trial.ship
	check(ship.has_strait() and region.strait_enabled and region.strait_shores.size()==2 and region.coal_crane!=null,
		"гавань и остров имеют отображение и береговой контакт")
	var routes: Array=region.strait_lines
	check(routes.size()==2 and routes[0].length<routes[1].length
		and routes[0].length>2800.,"короткий и внешний ходы различаются по длине")
	var water:=true
	for route: Dictionary in routes:
		var pts: PackedVector2Array=route.points
		for i in range(1,pts.size()):
			for k in range(17):
				var at:=pts[i-1].lerp(pts[i],float(k)/16.0)
				for ring: PackedVector2Array in region.chart_land:
					water=water and not Geometry2D.is_point_in_polygon(at,ring)
	check(water,"обе подсказки проходят по воде, а не сквозь остров")
	var bank: Dictionary=region.strait_bank
	var x: float=bank.center[0]
	check(is_equal_approx(ship.coastal_sounding(x,-90.),4.65)
		and is_equal_approx(ship.coastal_sounding(x,32.),8.5),
		"банка 4,65 м и проход 8,5 м существуют в ядре")
	trial._toggle_chart(true)
	var chart=trial.nautical_chart
	chart.strait_button.pressed.emit()
	var port: Vector2=region.strait_ports[1].point
	var screen: Vector2=chart.project(port)
	check(chart.visible and chart.strait_button.visible and screen.x>0. and screen.x<chart.size.x
		and screen.y>84. and screen.y<chart.size.y-55.,"кнопка Пролив вмещает новую гавань")
	var click:=InputEventMouseButton.new()
	click.button_index=MOUSE_BUTTON_LEFT
	click.pressed=true
	click.position=screen
	chart._gui_input(click)
	check(chart.marker==region.strait_ports[1].approach and chart.marker_name=="Угольная гавань",
		"метка гавани ставится в воде перед стенкой")
	await tree.process_frame
	trial._toggle_chart(false)
	trial.slipway.start.pressed.emit()
	trial.slipway._process(trial.slipway.duration)
	trial.working_hold.refresh(true)
	check(trial.working_hold._strait_hint.visible and not trial.working_hold._strait_action.visible
		and not ship.order_strait(0,0),"у стапеля есть подсказка, но груз пролива не выдают")
	var saved: String=ship.trial_save()
	check(not saved.is_empty() and ship.load_trial(saved) and ship.has_strait()
		and is_equal_approx(ship.coastal_sounding(x,32.),8.5),"геометрия пролива сохраняется вместе с рейсом")
	print("ACCEPTANCE STRAIT: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
