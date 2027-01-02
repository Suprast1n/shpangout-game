extends VBoxContainer
## Испытание через тот же журнал команд, что удар по клёпке.
var aim := Button.new()
var energy := OptionButton.new()
var report := Label.new()
var panel_load := Label.new()
var notice := Label.new()
var last_tick := -1
var repeat_hit := Button.new()
var bottom := LineEdit.new()
var step_button := Button.new()
var _last_point: Array=[]
var _hit_tick := -1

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
	repeat_hit.text="Повторить"
	repeat_hit.tooltip_text="Ударить с выбранной энергией по той же точке листа, даже если борт сместился."
	repeat_hit.hide()
	line.add_child(repeat_hit)
	bottom.placeholder_text="Снизу · X Y в метрах + Enter"
	bottom.tooltip_text="Координаты в системе судна через пробел. X растёт к носу, Y — к правому борту. Enter наносит удар по днищу снизу."
	bottom.expand_to_text_length=false
	bottom.hide()
	add_child(bottom)
	step_button.text="Следующий шаг · 8,33 мс"
	step_button.tooltip_text="Оставить судно на паузе и рассчитать ещё один шаг рейса."
	step_button.hide()
	add_child(step_button)
	for label in [panel_load,report,notice]:
		label.add_theme_font_size_override("font_size",14)
		label.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
		add_child(label)
	report.add_theme_color_override("font_color",Color("9bdfe5"))
	notice.add_theme_color_override("font_color",Color("ffc47d"))
	notice.hide()
	aim.toggled.connect(func(active):
		notice.text="ЛКМ по стальному листу · Esc отмена"
		bottom.visible=active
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
	step_button.visible=afloat and not ship.is_broken() and ship.process_mode==Node.PROCESS_MODE_DISABLED
	if _hit_tick>ship.tick():
		_last_point.clear()
	repeat_hit.visible=not _last_point.is_empty()
	repeat_hit.disabled=aim.disabled
	if aim.disabled and aim.button_pressed:
		aim.button_pressed=false
	# Когда лист один, можно показать замер без выбора индекса.
	var panel: PackedFloat64Array=ship.panel_sample(0)
	panel_load.visible=not panel.is_empty() and ship.panel_sample(1).is_empty()
	if panel_load.visible:
		panel_load.text="Переборка · %.2f Па · %.3f мм" % [absf(panel[0]),absf(panel[3])*1000.]
		panel_load.text+="\nВода по сторонам · %.3f / %.3f м³" % [panel[9],panel[10]]
		panel_load.tooltip_text="Средний перепад давления по высоте листа, его прогиб и объёмы воды с обеих сторон."
		var pins: PackedFloat64Array=ship.panel_rivets(0)
		if not pins.is_empty():
			panel_load.text+="\nСорвано заклёпок · %d из %d"%[pins[2],pins[0]*pins[1]]
			panel_load.text+="\nЩель %.1f см² · %.2f л/с"%[pins[6]*10000.,absf(pins[7])*1000.]
			panel_load.tooltip_text+="\nПик на стержне %.2f кН при пределе %.2f кН. Расход через нижний шов."%[pins[3]*.001,pins[4]*.001]
	report.visible=stats[0]>0.
	if report.visible:
		report.text="Вмятин %d · лист %.0f мм · рама %.0f мм" % [stats[0],stats[1]*1000.,stats[2]*1000.]
		report.tooltip_text="Наибольший остаточный прогиб листа и шпангоута за рейс."
		if stats[3]>0.:
			report.text+="\nПерекос рамы двери · секций %d" % stats[3]

		var state: Dictionary=JSON.parse_string(ship.crush_report())
		if not state.is_empty():
			_reserve(ship,state)

func _reserve(ship,state: Dictionary) -> void:
	report.text+="\nПотеря объёма под водой · %.1f л" % (state.lost_m3*1000.)
	report.tooltip_text+="\nПоказан объём подводной вмятины при текущей посадке. Вода в трюме учитывается отдельно."
	if state.get("peak_lock_pa",0.)>0.:
		report.text+="\nПодпор воды · %.2f кПа" % (state.lock_pa*.001)
		report.text+="\nПик подпора · %.2f кПа" % (state.peak_lock_pa*.001)
		report.tooltip_text+="\nДобавочное давление запертой воды. Показаны максимум по помещениям на шаге и пик за рейс."
	if state.get("capacity_loss_m3",0.)>0.:
		report.text+="\nПотеря вместимости · %.1f л" % (state.capacity_loss_m3*1000.)
		report.text+="\nПодъём воды при ровной посадке · %.2f мм" % (state.level_rise_m*1000.)
		report.tooltip_text+="\nВместимость уменьшается и над водой. Подъём показан для наиболее затронутого помещения при том же объёме воды, без крена и дифферента."
	if state.broken==0:
		return
	report.text+="\nИзломов рам · %d" % int(state.broken)
	var details:=PackedStringArray()
	for plate in state.plates:
		var result: String="%.1f / %.1f кПа" % [plate.load*.001,plate.limit*.001]
		if plate.opening!=null:
			var sample: PackedFloat64Array=ship.opening_sample(int(plate.opening))
			result="пластырь" if sample.size()>1 and sample[1]==0. else "разрыв"
		details.append("x %.2f м · %.1f мм · %s" % [plate.x,plate.t*1000.,result])
	if not details.is_empty():
		report.text+="\n"+"\n".join(details.slice(0,3))
		if details.size()>3:
			report.text+="\nЕщё %d · наведите курсор" % (details.size()-3)
		report.tooltip_text+="\nСтанция, толщина, перепад давления и предел листа после потери опоры.\n"+"\n".join(details)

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
	_impact(game.ship,picked)

func strike_bottom(text: String,game) -> void:
	if aim.disabled or not aim.button_pressed or game.onboard.active:
		return
	var coords:=text.replace("−","-").replace(",",".").split(" ",false)
	if coords.size()!=2 or not coords[0].is_valid_float() or not coords[1].is_valid_float():
		notice.text="Два числа через пробел · X вдоль, Y поперёк"
		return
	var hull: MeshInstance3D=game.hull
	var origin:=Vector3(float(coords[0]),hull.mesh.get_aabb().position.y-1.,-float(coords[1]))
	if not origin.is_finite():
		notice.text="Проверьте координаты днища"
		return
	var picked: Array=game.skin_form.pick(hull.mesh,origin,Vector3.UP)
	if picked.is_empty() or not game.ship.can_dent_skin(picked[0],picked[1]):
		notice.text="Под этой точкой нет стального днища"
		return
	_impact(game.ship,picked)

func repeat_at_point(ship) -> void:
	if not repeat_hit.disabled and not _last_point.is_empty():
		_impact(ship,_last_point)

func _impact(ship,picked: Array) -> void:
	aim.button_pressed=false
	notice.show()
	var kj:=energy.get_selected_id()
	if not ship.queue_impact(kj*20.,10.,picked[0],picked[1],"ice"):
		notice.text=ship.last_error()
		return
	_last_point=picked
	last_tick=ship.tick()
	_hit_tick=last_tick
	aim.disabled=true
	repeat_hit.disabled=true
	var data: Dictionary=JSON.parse_string(ship.last_impact_report())
	notice.text="Удар %d кДж · прямого пробоя нет" % kj
	for hole in data.get("breaches",[]):
		if hole.primary:
			notice.text="Удар %d кДж · пробоина %.1f см²" % [kj,hole.area_m2*10000.]
