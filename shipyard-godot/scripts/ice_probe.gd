extends VBoxContainer
## Испытание через тот же журнал команд, что удар по клёпке.
var aim := Button.new()
var energy := OptionButton.new()
var report := Label.new()
var notice := Label.new()
var last_tick := -1

func _init() -> void:
	var line := HBoxContainer.new()
	add_child(line)
	aim.text="Удар льдом"
	aim.toggle_mode=true
	aim.tooltip_text="Один удар по стальному листу в текущем рейсе. Чтобы отменить выбор, нажмите Esc."
	aim.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	line.add_child(aim)
	for kj in [5,25,100,250]:
		energy.add_item("%d кДж" % kj,kj)
	energy.select(1)
	line.add_child(energy)
	for label in [report,notice]:
		label.add_theme_font_size_override("font_size",14)
		label.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
		add_child(label)
	report.add_theme_color_override("font_color",Color("9bdfe5"))
	notice.add_theme_color_override("font_color",Color("ffc47d"))
	notice.hide()
	aim.toggled.connect(func(active):
		notice.text="ЛКМ по стальному листу · Esc отмена"
		notice.visible=active)

func refresh(ship, afloat: bool) -> void:
	var stats: PackedFloat64Array=ship.skin_damage()
	visible=not stats.is_empty()
	if not visible:
		return
	# Блокировка действует только до следующего шага. При загрузке рейса
	# номер тика может вновь совпасть с уже отработавшим ударом.
	if last_tick!=ship.tick():
		last_tick=-1
	aim.disabled=not afloat or ship.is_broken() or last_tick>=0
	if aim.disabled and aim.button_pressed:
		aim.button_pressed=false
	report.visible=stats[0]>0.
	if report.visible:
		report.text="Вмятин %d · лист %.0f мм · рама %.0f мм" % [stats[0],stats[1]*1000.,stats[2]*1000.]
		report.tooltip_text="Наибольший остаточный прогиб листа и шпангоута за рейс."
		if stats[3]>0.:
			report.text+="\nПерекос рамы двери · секций %d" % stats[3]

func strike(game, screen: Vector2) -> void:
	if aim.disabled or not aim.button_pressed:
		return
	var camera: Camera3D=game.get_viewport().get_camera_3d()
	var hull: MeshInstance3D=game.hull
	var origin:=hull.to_local(camera.project_ray_origin(screen))
	var ray:=hull.global_basis.inverse()*camera.project_ray_normal(screen)
	var picked: Array=game.skin_form.pick(hull.mesh,origin,ray)
	if picked.is_empty() or not game.ship.can_dent_skin(picked[0],picked[1]):
		notice.text="Выберите целый стальной лист · Esc отмена"
		return
	aim.button_pressed=false
	notice.show()
	var kj:=energy.get_selected_id()
	if not game.ship.queue_impact(kj*20.,10.,picked[0],picked[1],"ice"):
		notice.text=game.ship.last_error()
		return
	last_tick=game.ship.tick()
	aim.disabled=true
	var data: Dictionary=JSON.parse_string(game.ship.last_impact_report())
	notice.text="Удар %d кДж · без пробития" % kj
	for hole in data.get("breaches",[]):
		if hole.primary:
			notice.text="Удар %d кДж · пробоина %.1f см²" % [kj,hole.area_m2*10000.]
