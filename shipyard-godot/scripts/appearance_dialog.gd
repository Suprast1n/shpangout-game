extends Control

const Appearance := preload("res://scripts/player_appearance.gd")
signal selected
var options := ItemList.new()
var description := Label.new()
var model: Node3D
var world := Node3D.new()
var pending := 0
var cancel_button := Button.new()
var _ok := Button.new()


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var dimmer := ColorRect.new()
	dimmer.color=Color(0.026,0.047,0.066,0.72)
	dimmer.mouse_filter=Control.MOUSE_FILTER_STOP
	add_child(dimmer)
	dimmer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var center := CenterContainer.new()
	center.mouse_filter=Control.MOUSE_FILTER_IGNORE
	add_child(center)
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var panel := PanelContainer.new()
	center.add_child(panel)
	var enamel := StyleBoxFlat.new()
	enamel.bg_color=Color("#142835")
	enamel.border_color=Color("#547283")
	enamel.set_border_width_all(1)
	enamel.border_width_top=3
	enamel.set_corner_radius_all(4)
	enamel.set_content_margin_all(15)
	panel.add_theme_stylebox_override("panel",enamel)
	var form := VBoxContainer.new()
	form.add_theme_constant_override("separation",12)
	panel.add_child(form)
	var title := Label.new()
	title.text="Внешность игрока"
	title.add_theme_font_size_override("font_size",23)
	form.add_child(title)
	var content := HBoxContainer.new()
	content.custom_minimum_size=Vector2(549,278)
	content.add_theme_constant_override("separation",18)
	form.add_child(content)

	var card := PanelContainer.new()
	var background := StyleBoxFlat.new()
	background.bg_color=Color("#142d3c")
	background.set_corner_radius_all(3)
	card.add_theme_stylebox_override("panel",background)
	content.add_child(card)
	var screen := SubViewportContainer.new()
	screen.custom_minimum_size=Vector2(228,278)
	screen.stretch=true
	screen.mouse_default_cursor_shape=Control.CURSOR_DRAG
	card.add_child(screen)
	var viewport := SubViewport.new()
	viewport.own_world_3d=true
	viewport.transparent_bg=true
	viewport.render_target_update_mode=SubViewport.UPDATE_WHEN_VISIBLE
	viewport.msaa_3d=Viewport.MSAA_2X
	screen.add_child(viewport)
	viewport.add_child(world)
	var camera := Camera3D.new()
	world.add_child(camera)
	camera.projection=Camera3D.PROJECTION_ORTHOGONAL
	camera.size=2.18
	camera.position=Vector3(0,1.30,3.8)
	camera.look_at(Vector3(0,0.93,0))
	camera.make_current()
	for i in 2:
		var lamp := DirectionalLight3D.new()
		lamp.rotation_degrees=Vector3(-33.0,-29.0 if i==0 else 49.0,0.0)
		lamp.light_color=Color("#fff0d6") if i==0 else Color("#c2e0ff")
		lamp.light_energy=0.93 if i==0 else 0.62
		world.add_child(lamp)
	var plinth := MeshInstance3D.new()
	var drum := CylinderMesh.new()
	drum.top_radius=0.43
	drum.bottom_radius=0.43
	drum.height=0.072
	drum.radial_segments=40
	plinth.mesh=drum
	var surface := StandardMaterial3D.new()
	surface.albedo_color=Color("#566771")
	surface.roughness=0.95
	plinth.material_override=surface
	plinth.position.y=-0.022
	world.add_child(plinth)
	screen.gui_input.connect(func(event: InputEvent):
		if event is InputEventMouseMotion and event.button_mask&MOUSE_BUTTON_MASK_LEFT and is_instance_valid(model):
			model.rotation.y+=event.relative.x*0.015)

	var column := VBoxContainer.new()
	column.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	column.add_theme_constant_override("separation",12)
	content.add_child(column)
	var caption := Label.new()
	caption.text="ФОРМА ДЛЯ ПРОГУЛОК"
	caption.modulate=Color("#dba67e")
	caption.add_theme_font_size_override("font_size",14)
	column.add_child(caption)
	options.custom_minimum_size.y=158
	options.add_theme_constant_override("v_separation",11)
	for kit in Appearance.KITS:
		options.add_item(kit.name)
	options.item_selected.connect(show_kit)
	column.add_child(options)
	description.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	description.custom_minimum_size.x=197
	column.add_child(description)
	var hint := Label.new()
	hint.text="Повернуть модель: потяните мышью."
	hint.modulate=Color("#adc2cd")
	hint.autowrap_mode=TextServer.AUTOWRAP_WORD_SMART
	column.add_child(hint)

	var buttons := HBoxContainer.new()
	buttons.alignment=BoxContainer.ALIGNMENT_END
	form.add_child(buttons)
	cancel_button.text="Отмена"
	cancel_button.pressed.connect(hide)
	buttons.add_child(cancel_button)
	_ok.text="Выбрать"
	_ok.pressed.connect(_apply)
	buttons.add_child(_ok)
	options.focus_next=options.get_path_to(_ok)
	options.focus_previous=options.get_path_to(cancel_button)
	_ok.focus_next=_ok.get_path_to(cancel_button)
	_ok.focus_previous=_ok.get_path_to(options)
	cancel_button.focus_next=cancel_button.get_path_to(options)
	cancel_button.focus_previous=cancel_button.get_path_to(_ok)
	hide()



func open() -> void:
	show_kit(Appearance.current())
	options.select(pending)
	show()
	options.grab_focus()


func show_kit(index: int) -> void:
	pending=index
	if is_instance_valid(model):
		world.remove_child(model)
		model.queue_free()
	model=Appearance.make_model(index)
	model.rotation.y=0.28
	world.add_child(model)
	description.text=Appearance.KITS[index].detail


func get_ok_button() -> Button:
	return _ok


func _unhandled_input(event: InputEvent) -> void:
	if visible and event is InputEventKey and event.pressed and event.keycode==KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		hide()


func _apply() -> void:
	if Appearance.save(pending):
		hide()
		selected.emit()
	else:
		description.text="Не удалось сохранить выбор."
