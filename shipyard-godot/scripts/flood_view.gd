extends MeshInstance3D
## Локальная геометрия трюма приходит из ShipSim. Никаких записей в мир.
const Grid := preload("res://scripts/bench/chunks.gd")
const SHELL_SHADER := preload("res://shaders/inspection_shell.gdshader")
var bounds := AABB()
var shell_ids := {}
var button := Button.new()
var gauge := Label.new()
var balance := preload("res://scripts/side_balance.gd").new()
var section := preload("res://scripts/slosh_section.gd").new()
var panel: PanelContainer
var pause := Button.new()
const INSPECT := preload("res://shaders/inside_water.gdshader")
const SURFACE := preload("res://shaders/inside_surface.gdshader")
var water := ShaderMaterial.new()
var shell_material := ShaderMaterial.new()
var painted := ShaderMaterial.new()
var original: Material
var last_tick := -1
var strength_visible := false
var _onboard := false
var _outside_surface := false
var trial
const BreachView := preload("res://scripts/side_breaches.gd")
var breaches: BreachView
var hold := preload("res://scripts/hold_light.gd").new()

func setup(scene, panels: Array) -> void:
	trial=scene
	name="Вода"
	hide()
	cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	water.shader=SURFACE
	material_override=water
	original=trial.hull.material_override
	shell_material.shader=SHELL_SHADER
	if trial.skin_steel:
		breaches=BreachView.new()
		add_child(breaches)
		breaches.setup(trial.hull,shell_material)
		if trial.fasteners.count > 0:
			breaches.bind_strap(trial.fasteners.plate)
	painted.shader=SHELL_SHADER
	painted.set_shader_parameter("painted",true)
	shell_material.set_shader_parameter("opacity",0.2)
	painted.set_shader_parameter("opacity",0.2)
	var boxes := {}
	bounds=trial.hull.get_aabb()
	for b in panels:
		var low := Grid.xyz(b.at)
		var high := low+Grid.xyz(b.size)
		var part := AABB(Grid.pos(Vector3(low.x,high.y,low.z)),Grid.pos(Vector3(high-low)).abs())
		boxes[int(b.id)] = part
		if not trial.hull.mesh:
			bounds=part if boxes.size()==1 else bounds.merge(part)
	# Прозрачны внешние борта, торцы и крыша. Внутренние листы
	# остаются различимыми даже в том же чанке, что и борт.
	for id in boxes:
		var part: AABB = boxes[id]
		var thickness := part.size[part.size.min_axis_index()]
		for axis in 3:
			if not is_equal_approx(part.size[axis],thickness):
				continue
			var upper := is_equal_approx(part.end[axis],bounds.end[axis])
			var lower := axis!=1 and is_equal_approx(part.position[axis],bounds.position[axis])
			if upper or lower:
				shell_ids[id]=true
				break

func controls(container: VBoxContainer) -> void:
	panel=container.get_parent()
	button.text="Вода внутри  ·  V"
	button.toggle_mode=true
	button.tooltip_text="Показать воду, сделать обшивку на 80% прозрачной. V возвращает обычный вид."
	button.toggled.connect(_toggle)
	button.disabled=not trial.ship.has_flooding()
	var bar := HBoxContainer.new()
	container.add_child(bar)
	bar.add_child(button)
	button.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	bar.add_child(pause)
	pause.hide()
	pause.pressed.connect(trial._toggle_pause)
	container.add_child(gauge)
	gauge.horizontal_alignment=HORIZONTAL_ALIGNMENT_CENTER
	gauge.add_theme_color_override("font_color",Color("89e9ff"))
	gauge.add_theme_font_size_override("font_size",14)
	gauge.hide()
	container.add_child(section)
	container.add_child(balance)

func show_onboard(on: bool) -> void:
	_onboard=on
	_sync_mode()

func show_outside_surface(on: bool) -> void:
	_outside_surface=on
	_sync_mode()

func _sync_mode() -> void:
	# Этот режим оставляет только зеркало воды и струи, без стенок
	# расчётных ячеек. Обычная непрозрачная обшивка скрывает их от камеры.
	var inspect := button.button_pressed
	var shader := INSPECT if inspect else SURFACE
	if water.shader != shader:
		# Маска должна оставаться и после переключения варианта материала.
		var values := {}
		for key in ["loft_sections","loft_frames","loft_points","loft_min","loft_max","impacts","hold_pulses","hold_base"]:
			values[key] = water.get_shader_parameter(key)
		water.shader = shader
		for key in values:
			water.set_shader_parameter(key,values[key])
	water.set_shader_parameter("surface_only",not inspect)
	visible=(_onboard or _outside_surface or inspect) and trial.ship.has_flooding() and not trial.ship.is_broken()
	if not visible:
		mesh=null
		last_tick=-1
	else:
		refresh(true)

func clear_view() -> void:
	if breaches:
		breaches.sync(PackedVector4Array())
		breaches.update_edges(PackedVector4Array())
	_outside_surface=false
	button.button_pressed=false
	button.disabled=true
	show_onboard(false)

func _toggle(on: bool) -> void:
	if on and (not trial.ship.has_flooding() or trial.ship.is_broken()):
		button.set_pressed_no_signal(false)
		return
	pause.visible=on
	gauge.visible=on
	section.hide()
	balance.hide()
	trial.hull.material_override=shell_material if on else original
	trial.blocks.inspect_shell(painted if on else null)
	trial.sea_material.set_shader_parameter("inspecting",on)
	trial.get_node("Camera").inspect(bounds,trial.dcc if on else null)
	if on:
		strength_visible=trial.strength_panel.visible
	trial.strength_panel.visible=false if on else strength_visible
	trial.overview_panel.visible=not on
	if trial.voyage_panels:
		trial.voyage_panels.queue_layout()
	else:
		panel.position.x=16 if on else 394
	_sync_mode()
	if on:
		trial._update_hud()

func refresh(force := false) -> void:
	if not visible:
		return
	if trial.ship.is_broken():
		_sync_mode()
		return
	pause.text="Пауза" if trial.ship.can_process() else "Пуск"
	var tick: int = trial.ship.tick()
	var seconds: float = trial.ship.simulation_time()
	water.set_shader_parameter("sim_time",seconds)
	# Обычному дальнему виду достаточно 10 обновлений в секунду модели.
	# В трюме при прогулке обновляем тонкую кромку на каждом новом шаге.
	var interval := 4 if _onboard or button.button_pressed else 12
	if hold.floor_mat and _onboard:
		interval=1
	if not force and tick-last_tick<interval and tick>=last_tick:
		return
	if breaches and (trial.fasteners.count > 0 or not trial.skin_form.fractures.is_empty() or breaches.has_edges()):
		breaches.update_edges(trial.skin_form.follow_edges(trial.ship.rivet_slits()))
	if breaches and breaches.sync(trial.ship.side_breach_marks()):
		last_tick=-1
	if tick!=last_tick or button.button_pressed:
		var volume: float = trial.ship.flood_volume_m3()
		if tick!=last_tick:
			var points := breaches.projections if breaches else PackedVector4Array()
			mesh=trial.ship.flood_mesh_at(points) if volume>0.00000001 else null
			var hits: PackedVector4Array = trial.ship.flood_impacts_at(points)
			water.set_shader_parameter("impacts",hits)
			hold.update(seconds,hits,water)
			last_tick=tick
		if button.button_pressed:
			gauge.text="%02d:%04.1f    ·    %.3f м³" % [floori(seconds/60.0),fmod(seconds,60.0),volume]
