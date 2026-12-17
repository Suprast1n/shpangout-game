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
var water := ShaderMaterial.new()
var shell_material := ShaderMaterial.new()
var painted := ShaderMaterial.new()
var original: Material
var last_tick := -1
var strength_visible := false
var trial

func setup(scene, panels: Array) -> void:
	trial=scene
	name="Вода"
	hide()
	cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	water.shader=preload("res://shaders/inside_water.gdshader")
	material_override=water
	original=trial.hull.material_override
	shell_material.shader=SHELL_SHADER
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
	water.set_shader_parameter("onboard",on)
	# Изнутри оставляем саму воду, но не включаем рентген обшивки и разрез.
	visible = (on or button.button_pressed) and trial.ship.has_flooding() and not trial.ship.is_broken()
	if not visible:
		mesh = null
		last_tick = -1
	else:
		refresh(true)

func clear_view() -> void:
	button.button_pressed=false
	button.disabled=true
	show_onboard(false)

func _toggle(on: bool) -> void:
	if on and (not trial.ship.has_flooding() or trial.ship.is_broken()):
		button.set_pressed_no_signal(false)
		return
	visible=on
	pause.visible=on
	gauge.visible=on
	section.hide()
	balance.hide()
	trial.hull.material_override=shell_material if on else original
	trial.blocks.inspect_shell(painted if on else null)
	trial.ocean.mesh.material.set_shader_parameter("inspecting",on)
	trial.get_node("Camera").inspect(bounds,trial.dcc if on else null)
	if on:
		strength_visible=trial.strength_panel.visible
	trial.strength_panel.visible=false if on else strength_visible
	trial.get_node("HUD/Panel").visible=not on
	panel.position.x=16 if on else 394
	if on:
		trial._update_hud()
	else:
		mesh=null
		last_tick=-1

func refresh(force := false) -> void:
	if not visible:
		return
	pause.text="Пауза" if trial.ship.can_process() else "Пуск"
	var tick: int = trial.ship.tick()
	var seconds: float = trial.ship.simulation_time()
	water.set_shader_parameter("sim_time",seconds)
	# Обновление по модельным тикам. На паузе меш сохраняется.
	if not force and tick-last_tick<4 and tick>=last_tick:
		return
	if tick!=last_tick:
		mesh=trial.ship.flood_mesh()
		last_tick=tick
	var volume: float = trial.ship.flood_volume_m3()
	gauge.text="%02d:%04.1f    ·    %.3f м³" % [floori(seconds/60.0),fmod(seconds,60.0),volume]
