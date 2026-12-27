extends CanvasLayer
## Осмотр машины во время рейса. В отдельном мире видна только копия механизма.
var engines:Dictionary
var selected:int
var model
var screen:=SubViewport.new()
var surface:=SubViewportContainer.new()
var camera:=Camera3D.new()
var readout:=Label.new()
var cut:Button
var yaw:=-0.52
var pitch:=0.22
var zoom:=1.

func _button(row:Control,title:String,action:Callable)->Button:
	var button:=Button.new()
	button.text=title
	button.focus_mode=Control.FOCUS_NONE
	button.pressed.connect(action)
	row.add_child(button)
	return button

func setup(sources:Dictionary):
	engines=sources
	layer=24
	var bg:=ColorRect.new()
	bg.color=Color("0b1824")
	bg.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(bg)
	var frame:=VBoxContainer.new()
	bg.add_child(frame)
	frame.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT,Control.PRESET_MODE_MINSIZE,16)
	var head:=HBoxContainer.new()
	frame.add_child(head)
	var title:=Label.new()
	title.text="Машина тройного расширения"
	title.add_theme_color_override("font_color",Color("ecc783"))
	title.add_theme_font_size_override("font_size",22)
	title.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	head.add_child(title)
	if sources.size()>1:
		var list:=OptionButton.new()
		for id in sources: list.add_item("Машина №%d"%id)
		list.item_selected.connect(func(index):select(engines.keys()[index]))
		head.add_child(list)
	cut=_button(head,"Показать поршни",_toggle)
	_button(head,"Вписать",_reset)
	_button(head,"Закрыть · Esc",queue_free)
	var view:=surface
	view.size_flags_vertical=Control.SIZE_EXPAND_FILL
	view.stretch=true
	frame.add_child(view)
	view.gui_input.connect(_orbit)
	screen.own_world_3d=true
	screen.msaa_3d=Viewport.MSAA_2X
	view.add_child(screen)
	screen.add_child(camera)
	camera.current=true
	camera.fov=32.
	var env:=Environment.new()
	env.background_mode=Environment.BG_COLOR
	env.background_color=Color("162b3b")
	env.ambient_light_source=Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color=Color("bccdde")
	env.ambient_light_energy=0.51
	camera.environment=env
	_light(Vector3(-48,-34,0),Color("fff0d4"),1.12)
	_light(Vector3(-32,142,0),Color("a7d9ff"),0.85)
	_light(Vector3(12,33,0),Color("ffce93"),0.31)
	var foot:=HBoxContainer.new()
	frame.add_child(foot)
	readout.size_flags_horizontal=Control.SIZE_EXPAND_FILL
	readout.add_theme_color_override("font_color",Color("72ddd0"))
	foot.add_child(readout)
	var hint:=Label.new()
	hint.text="ЛКМ · вращение     Колесо · масштаб"
	foot.add_child(hint)
	select(engines.keys()[0])
	view.resized.connect(_aim)

func _light(orientation:Vector3,tint:Color,energy:float):
	var lamp:=DirectionalLight3D.new()
	screen.add_child(lamp)
	lamp.rotation_degrees=orientation
	lamp.light_color=tint
	lamp.light_energy=energy
	if energy>1.:
		lamp.shadow_enabled=true
		lamp.directional_shadow_mode=DirectionalLight3D.SHADOW_ORTHOGONAL
		lamp.directional_shadow_max_distance=24.
		lamp.shadow_bias=0.035

func select(id:int):
	selected=id
	var covered:bool=not model or model.jackets.visible
	if model: model.queue_free()
	model=preload("res://scripts/bench/steam_engine.gd").new()
	screen.add_child(model)
	model.build(engines[id].size)
	model.jackets.visible=covered
	_process(0.)
	_aim()

func _process(_delta:float):
	if not is_instance_valid(engines.get(selected)):
		queue_free()
		return
	var actual=engines[selected]
	model.pose(actual.angle,actual.rpm)
	readout.text="Машина №%d     ·     %+.1f об/мин     ·     %.1f°"%[selected,actual.rpm,rad_to_deg(actual.angle)]

func _aim():
	if not model: return
	var dim:Vector3=model.size
	var center:=Vector3.UP*dim.y*0.5
	var aspect:=screen.size.x/float(maxi(1,screen.size.y))
	# Габарит целиком в кадре при любом повороте. Учитываем перспективу каждого угла.
	var axes:=Basis(Vector3.UP,yaw)*Basis(Vector3.RIGHT,-pitch)
	var slope:=tan(deg_to_rad(camera.fov*0.5))
	var distance:=0.
	var box:=AABB(-dim*0.5,dim)
	for j in 8:
		var v:=axes.transposed()*box.get_endpoint(j)
		distance=maxf(distance,v.z+1.075*maxf(absf(v.x)/maxf(0.1,aspect),absf(v.y))/slope)
	camera.transform=Transform3D(axes,center+axes.z*distance*zoom)

func _toggle():
	model.jackets.visible=not model.jackets.visible
	cut.text="Показать поршни" if model.jackets.visible else "Закрыть цилиндры"

func _reset():
	yaw=-0.52
	pitch=0.22
	zoom=1.
	_aim()

func _orbit(event:InputEvent):
	if event is InputEventMouseMotion and event.button_mask&MOUSE_BUTTON_MASK_LEFT:
		yaw-=event.relative.x*0.008
		pitch=clampf(pitch+event.relative.y*0.008,-1.45,1.45)
	elif event is InputEventMouseButton and event.pressed and event.button_index in [MOUSE_BUTTON_WHEEL_UP,MOUSE_BUTTON_WHEEL_DOWN]:
		zoom=clampf(zoom*(0.89 if event.button_index==MOUSE_BUTTON_WHEEL_UP else 1./0.89),0.32,3.)
	else: return
	_aim()

func _input(event:InputEvent):
	if event is InputEventKey and event.pressed:
		if event.keycode==KEY_ESCAPE:
			get_viewport().set_input_as_handled()
			queue_free()
		elif event.keycode not in [KEY_P,KEY_W,KEY_S,KEY_A,KEY_D]:
			get_viewport().set_input_as_handled()
