extends Node3D
## Два уровня одной баржи. Физику и показания датчиков даёт ShipSim.
const Grid := preload("res://scripts/bench/chunks.gd")
var ship = ClassDB.instantiate("ShipSim")
var water: MeshInstance3D
var paint := ShaderMaterial.new()
var gate := -1
var boxes: PackedVector3Array
var running := false
var opened := false
var close_up := false
var remainder := 0.
var door: MeshInstance3D
var camera := Camera3D.new()
var controls := CanvasLayer.new()
var toggle := Button.new()
var pause := Button.new()
var report := Label.new()
var mode := OptionButton.new()
var lower := Button.new()
var offset := 0.0
var lower_gate := -1
var lower_open := false
var lower_door: MeshInstance3D
var lower_wall: MeshInstance3D
var section := Node3D.new()
var peak := 0.0
var hint := Label.new()

func panel(kind: String,a: Array,b: Array) -> Dictionary:
	return {"kind":kind,"a":a,"b":b,"material":"steel"}

func design() -> Dictionary:
	var hull:Dictionary=JSON.parse_string(FileAccess.get_file_as_string("res://blueprints/barge.json"))
	hull.parts=[
		panel("floor",[-10,-3,1.44],[10,3,1.44]),
		panel("stairs",[-1.2,-0.8,1.44],[1.2,0.8,1.44]),
		panel("wall",[3.2,-0.8,1.44],[3.2,0.8,3]),
		panel("wall",[-1.2,-0.8,1.44],[-1.2,0.8,3]),
		panel("wall",[1.2,-0.8,0],[1.2,0.8,3]),
		panel("door",[1.2,-0.8,1.44],[1.2,0.8,3])]
	for y in [-0.8,0.8]:
		hull.parts.append(panel("wall",[-10,y,0],[10,y,3]))
	var flight:={"kind":"stairs","at":[-120,-80,0],"size":[240,160,144],"axes":[1,2,3],
		"material":"steel","id":1,"name":"Трап","limit":90.,"active":false,
		"colors":["657582","657582","657582","657582","657582","657582"],"glow":[false,false,false,false,false,false]}
	hull.workbench={"step_cm":10,"bounds":[2400,800,400],"blocks":[flight],"links":[]}
	if offset != 0.:
		hull.parts.append(panel("door",[-3.6,-0.8,0],[-3.6,0.8,1.44]))
		hull.parts.append(panel("wall",[-5.6,-0.8,0],[-5.6,0.8,1.44]))
		for part in hull.parts:
			if part.kind != "floor":
				part.a[1] += offset
				part.b[1] += offset
		flight.at[1] += roundi(offset * 100.)
	return hull

func _ready() -> void:
	add_child(ship)
	ship.process_mode=Node.PROCESS_MODE_DISABLED
	_build()
	_controls()
	reset()

func reset() -> void:
	opened=false
	running=false
	remainder=0.
	lower_open = false
	peak = 0.
	offset = [0., -1.2, 1.2][mode.selected]
	section.position.z = -offset
	lower.visible = offset != 0.
	hint.visible = lower.visible
	lower_wall.visible = lower.visible
	_position_view()
	var hull:=design()
	if not ship.load_blueprint(JSON.stringify(hull),145000.,1.1) or not ship.attach_build():
		push_error(ship.last_error())
		report.text=ship.last_error()
		return
	var net:Dictionary=JSON.parse_string(JSON.parse_string(ship.trial_save()).recipe.flooding_json)
	for c in net.compartments:
		if absf(c.y_center-offset) > 0.001:
			continue
		if offset != 0. and absf(c.x_start+5.6)<0.00001 and absf(c.base_z)<0.00001:
			c.water=0.16*c.breadth*c.length
		if absf(c.x_start-1.2)<0.00001 and absf(c.base_z-1.44)<0.00001:
			c.water=0.32*c.breadth*c.length
	prepare_openings(net)
	if gate<0 or (offset != 0. and lower_gate<0) or not ship.attach_flooding(JSON.stringify(net)):
		push_error("Дверь или загрузка "+ship.last_error())
		report.text=ship.last_error()
		return
	boxes=ship.flood_render_boxes()
	ship.advance_ticks(120)
	refresh()

# После JSON.parse_string индексы и счётчики представлены числами с плавающей точкой.
func prepare_openings(net: Dictionary) -> void:
	gate = -1
	lower_gate = -1
	for panel in net.get("panels", []):
		panel.seam = int(panel.seam)
		panel.axis = int(panel.axis)
		if panel.get("weld")!=null:
			var weld: Dictionary = panel.weld
			weld.growing_halves = int(weld.get("growing_halves",0))
			if weld.has("turns"):
				for j in weld.turns.size():
					weld.turns[j] = int(weld.turns[j])
		if panel.door != null:
			panel.door = int(panel.door)
	for i in net.openings.size():
		var o: Dictionary=net.openings[i]
		for port in [o.a,o.b]:
			if port is Dictionary:
				port.Compartment=int(port.Compartment)
		if o.get("door_seal")!=null:
			o.door_seal.axis=int(o.door_seal.axis)
		if net.openings[i].kind=="Door":
			if o.xy[0] < 0.:
				lower_gate=i
			else:
				gate=i
			net.openings[i].open=false

func set_gate(on:bool) -> void:
	if gate<0 or not ship.order_opening(gate,on,0.):
		return
	opened=on
	running=true
	ship.advance_ticks(1)
	refresh()

func toggle_lower() -> void:
	if lower_gate < 0 or not ship.order_opening(lower_gate, not lower_open, 0.):
		return
	lower_open = not lower_open
	running = true
	ship.advance_ticks(1)
	refresh()

func _process(delta:float) -> void:
	if not running:
		return
	remainder+=minf(delta,0.15)*120.
	var count:=floori(remainder)
	if count>0:
		if lower_gate >= 0 and ship.has_method("meeting_sample"):
			# Короткий пик между двумя кадрами не должен потеряться.
			for i in count:
				ship.advance_ticks(1)
				peak = maxf(peak, ship.meeting_sample()[0])
		else:
			ship.advance_ticks(count)
		remainder-=count
		refresh()

func refresh() -> void:
	water.mesh=ship.flood_mesh()
	paint.set_shader_parameter("sim_time",ship.simulation_time())
	door.visible=not opened
	toggle.text="Закрыть дверь" if opened else "Открыть дверь"
	if lower.visible:
		toggle.text = "Закрыть верхнюю" if opened else "Открыть верхнюю"
		lower.text = "Закрыть нижнюю" if lower_open else "Открыть нижнюю"
	lower_door.visible = lower.visible and not lower_open
	pause.text="Пауза" if running else "Пуск"
	if controls.visible:
		var v:=volumes()
		var sample:=flight_sample()
		report.text="%.2f с     Наверху %.1f л     На трапе %.1f л     Внизу %.1f л"%[ship.simulation_time()-1.,v[0],v[1],v[2]]
		report.text+="\nВ полёте %.1f л     Удар %.2f кН     Реакция по Z %+.2f кН"%[sample[0]*1000.,sample[1]*0.001,sample[2]*0.001]
		if ship.has_method("wall_loads_n"):
			var loads: PackedFloat64Array = ship.wall_loads_n()
			report.text += "\nНабег на стены %.1f Н     На ступени %.1f Н     Разгрузка %.1f Н" % [
				loads[0], loads[1], loads[2]]
			report.tooltip_text = "Суммы изменений нагрузки от движения воды по всем граням. Разгрузка показывает спад давления при оттоке."

		if lower_gate >= 0 and ship.has_method("meeting_sample"):
			var m: PackedFloat64Array = ship.meeting_sample()
			peak = maxf(peak, m[0])
			report.text += "\nКрен %+.3f°     Момент течений %+.2f кН·м     Пик подпора %.1f см" % [
				rad_to_deg(m[4]), m[5]*0.001, peak*100.]
			report.tooltip_text += "\nПодпор — наибольшая прибавка глубины при встрече потоков с начала опыта."

func flight_sample() -> PackedFloat64Array:
	# Этот же стенд запускается с архивным мостом для сравнения версий.
	if not ship.has_method("falling_water_sample"):
		return PackedFloat64Array([0.,0.,0.])
	return ship.falling_water_sample()

func volumes() -> Array:
	var data: Dictionary=JSON.parse_string(ship.flooding_report())
	var v:=[0.,0.,0.,0.]
	for i in data.compartments.size():
		var p := boxes[2*i]
		var q := boxes[2*i+1]
		var liters:float=data.compartments[i].water_m3*1000.
		v[0 if p.x>=1.199 else (1 if q.x> -1.199 else 2)]+=liters
		v[3]+=liters
	v[3]+=flight_sample()[0]*1000.
	return v

func _switch_view() -> void:
	close_up=not close_up
	_position_view()

func _position_view() -> void:
	if offset != 0.:
		camera.position = (Vector3(-2.55,0.72,2.4) if close_up else Vector3(-2.3,3.8,9.3)) + section.position
		var aim := Vector3(-2.4,0.24,0) if close_up else Vector3(-1.2,2.18,0)
		camera.look_at(ship.to_global(aim+section.position),ship.global_basis.y)
		return
	camera.position=Vector3(-2.87,1.31,1.75) if close_up else Vector3(-2.52,2.52,4.76)
	camera.look_at(ship.to_global(Vector3(-0.15,0.65,0) if close_up else Vector3(0.,1.02,0)),ship.global_basis.y)

func _controls() -> void:
	add_child(controls)
	var panel:=PanelContainer.new()
	controls.add_child(panel)
	panel.position=Vector2(12,12)
	var bg:=StyleBoxFlat.new()
	bg.bg_color=Color("0c1a28e6")
	bg.set_corner_radius_all(7)
	for i in 4:
		bg.set_content_margin(i,9)
	panel.add_theme_stylebox_override("panel",bg)
	var layout:=VBoxContainer.new()
	panel.add_child(layout)
	mode.add_item("Спуск по трапу")
	mode.add_item("Встречные потоки · левый борт")
	mode.add_item("Встречные потоки · правый борт")
	mode.tooltip_text = "Смена опыта запускает его заново. Откройте верхнюю дверь, через 2,5 с — нижнюю."
	mode.item_selected.connect(func(_index): reset())
	layout.add_child(mode)
	hint.text = "Откройте верхнюю дверь, через 2,5 с — нижнюю."
	hint.add_theme_color_override("font_color",Color("ecc688"))
	layout.add_child(hint)
	lower.pressed.connect(toggle_lower)
	var row:=HBoxContainer.new()
	layout.add_child(row)
	var restart:=Button.new()
	restart.text="Сначала"
	restart.pressed.connect(reset)
	toggle.pressed.connect(func():set_gate(not opened))
	pause.pressed.connect(func():running=not running;refresh())
	var view:=Button.new()
	view.text="Камера"
	view.pressed.connect(_switch_view)
	var back:=Button.new()
	back.text="Назад"
	back.pressed.connect(func():get_tree().change_scene_to_file("res://scenes/breach_lab.tscn"))
	for b in [toggle,lower,pause,view,restart,back]:
		b.focus_mode=Control.FOCUS_NONE
		row.add_child(b)
	report.add_theme_color_override("font_color",Color("d4ebee"))
	layout.add_child(report)

func _plate(at:Vector3,size:Vector3,tint:Color,light:=false) -> MeshInstance3D:
	var plate:=MeshInstance3D.new()
	var box:=BoxMesh.new()
	box.size=size
	plate.position=at
	plate.mesh=box
	var mat:=StandardMaterial3D.new()
	mat.albedo_color=tint
	mat.roughness=0.55
	mat.metallic=0.22
	if light:
		mat.emission_enabled=true
		mat.emission=tint
		mat.emission_energy_multiplier=2.2
	plate.material_override=mat
	section.add_child(plate)
	return plate

func _build() -> void:
	var env:=Environment.new()
	env.background_mode=Environment.BG_COLOR
	env.background_color=Color("13212c")
	env.ambient_light_source=Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color=Color("cbe4fa")
	env.ambient_light_energy=0.38
	camera.environment=env
	ship.add_child(camera)
	camera.fov=41.
	camera.current=true
	close_up=true
	_switch_view()
	ship.add_child(section)
	var dark:=Color("303f49")
	var steel:=Color("637580")
	var stripe:=Color("d19b54")
	# Разрез по ближней стене, чтобы видеть обе площадки.
	_plate(Vector3(0,-0.05,0),Vector3(20,0.10,1.60),steel)
	_plate(Vector3(0,1.5,-0.85),Vector3(20,3.,0.10),Color("536975"))
	_plate(Vector3(2.2,1.38,0),Vector3(2.,0.12,1.6),steel)
	_plate(Vector3(1.235,0.66,0),Vector3(0.07,1.32,1.6),dark)
	_plate(Vector3(3.24,2.22,0),Vector3(0.08,1.56,1.6),dark)
	_plate(Vector3(0,2.88,-0.77),Vector3(20,0.12,0.11),dark)
	_plate(Vector3(0,2.35,-0.794),Vector3(20,0.06,0.012),stripe)
	for i in range(-5,6):
		var x:=0.8*i
		_plate(Vector3(x,1.5,-0.785),Vector3(0.065,3.,0.03),dark)
		_plate(Vector3(x,0.001,0),Vector3(0.006,0.002,1.60),dark)
		for j in 10:
			_plate(Vector3(x,0.16+j*0.29,-0.76),Vector3(0.018,0.018,0.018),steel)
	lower_door = _plate(Vector3(-3.6,0.72,0),Vector3(0.04,1.44,1.6),Color("a14834"))
	lower_wall = _plate(Vector3(-5.64,0.72,0),Vector3(0.08,1.44,1.6),dark)
	door=_plate(Vector3(1.20,2.22,0),Vector3(0.04,1.56,1.6),Color("a14834"))
	for side in [-1,1]:
		_plate(Vector3(1.2,2.22,0.79*side),Vector3(0.065,1.56,0.04),stripe)
	var stairs:=Grid.new()
	section.add_child(stairs)
	stairs.sync(design().workbench.blocks,Vector3i(10000,10000,10000))
	for i in 8:
		_plate(Vector3(-1.177+i*0.3,0.18*(i+1),0),Vector3(0.034,0.002,1.6),stripe)
	for x in [-2.,0.4,2.8]:
		var lamp:=OmniLight3D.new()
		lamp.position=Vector3(x,2.72,-0.47)
		lamp.light_color=Color("ffddad") if x!=0.4 else Color("d3f0ff")
		lamp.omni_range=4.5
		lamp.light_energy=2.
		section.add_child(lamp)
		_plate(Vector3(x,2.77,-0.57),Vector3(0.70,0.055,0.13),lamp.light_color,true)
	var sun:=DirectionalLight3D.new()
	sun.rotation_degrees=Vector3(-46,-25,0)
	sun.light_energy=0.55
	ship.add_child(sun)
	water=MeshInstance3D.new()
	ship.add_child(water)
	paint.shader=preload("res://shaders/inside_surface.gdshader")
	paint.set_shader_parameter("surface_only",false)
	water.material_override=paint
	water.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
