extends Node3D
## Декорации и подсказки портовой пробы. Стенки и этапы задаёт ядро.
var stone := ShaderMaterial.new()
var rubber := StandardMaterial3D.new()
var paint := StandardMaterial3D.new()
var blue := StandardMaterial3D.new()
var amber := StandardMaterial3D.new()
var green := StandardMaterial3D.new()
var steel := StandardMaterial3D.new()
var berth_buoys := Node3D.new()
var turn_buoys := Node3D.new()
var map := Camera3D.new()
const CURRENT_OPTIONS := [Vector2.ZERO,Vector2(0.65,0.0),Vector2(-0.65,0.0),Vector2(0.45,-0.65)]
var map_button := CheckButton.new()
var current_menu := OptionButton.new()
var current_arrows := Node3D.new()
var flow_ship: Node
var _chart_flow := Vector2(INF,INF)
var orbit: Camera3D
var basin := Rect2()
var map_y := 0.0
const ROPE_LINKS := 8
const ROPE_NAMES := ["Носовой", "Кормовой"]
var rope_buttons: Array[Button] = []
var ropes: Array[Node3D] = []
var rope_materials: Array[StandardMaterial3D] = []

func build(p: Dictionary) -> void:
	var a: float=p.x_min
	var b: float=p.x_max
	var coast: float=p.shore_z
	var outer: float=p.outer_z
	var length: float=p.length
	var water_y: float=p.water_y
	basin=Rect2(Vector2(a,coast),Vector2(b-a,outer-coast))
	map_y=water_y
	var edge:=clampf(0.013*length+0.9,1.05,3.8)
	var width:=clampf(0.16*length+5.0,7.0,36.0)
	var middle:=0.5*(a+b)
	var depth:=b-a
	var crossing:=outer-coast
	stone.shader=preload("res://shaders/yard_concrete.gdshader")
	stone.set_shader_parameter("dry",Color("#878675"))
	stone.set_shader_parameter("grime",Color("#404946"))
	rubber.albedo_color=Color("#232a2c")
	rubber.roughness=0.87
	paint.albedo_color=Color("#d2af55")
	steel.albedo_color=Color("#596a72")
	steel.metallic=0.62
	_color_signal(blue,Color("#4ac6df"))
	_color_signal(amber,Color("#f1a947"))
	_color_signal(green,Color("#79d5a5"))
	_wall("Причальная стенка",Vector2(middle,coast-width*0.5),Vector2(depth+width*2,width),edge,water_y)
	_wall("Южный мол",Vector2(middle,outer+width*0.5),Vector2(depth+width*2,width),edge*0.58,water_y)
	_wall("Западный торец",Vector2(a-width*0.5,coast+crossing*0.5),Vector2(width,crossing),edge*0.72,water_y)
	_wall("Восточный торец",Vector2(b+width*0.5,coast+crossing*0.5),Vector2(width,crossing),edge*0.72,water_y)
	var x: float=p.berth_x
	var half:=length*0.53
	_box(self,Vector3(x,water_y+edge+0.016,coast-width*0.15),Vector3(2.0*half,0.036,0.25),paint)
	for side in [-1,1]:
		var sign_x: float=x+float(side)*half
		_box(self,Vector3(sign_x,water_y+edge+0.018,coast-width*0.46),Vector3(0.27,0.036,width*0.64),paint)
		_mark(self,"ПРИЧАЛ",Vector3(sign_x,water_y+edge+2.2,coast-width*0.28),amber.albedo_color)
	var spacing:=clampf(length*0.115,3.2,16.0)
	for i in range(-ceili(half/spacing),ceili(half/spacing)+1):
		var at:=x+i*spacing
		_box(self,Vector3(at,water_y+0.4*edge,coast+0.13),Vector3(spacing*0.26,edge*0.95,0.26),rubber)
		if absf(absf(at-x)-0.60*length)>0.56:
			_post(Vector3(at,water_y+edge+0.32,coast-0.7),0.7,0.23,steel,self)
	for raw in p.bollards:
		var bollard := _xyz(raw)
		_post(bollard-Vector3.UP*0.17,0.58,0.23,steel,self)
		_post(bollard+Vector3.UP*0.17,0.14,0.32,paint,self)
	# Складские корпуса, дорожная полоса и ориентиры масштаба за краем
	# учебной площадки. Их геометрия не влияет на физику воды.
	for i in 5:
		var at:=lerpf(a+width,b-width,float(i)/4.0)
		var shed_width:=clampf(length*0.16,4.0,22.0)
		_box(self,Vector3(at,water_y+edge+width*0.104,coast-width*0.78),
			Vector3(shed_width,width*0.20,width*0.25),steel)
		_box(self,Vector3(at,water_y+edge+width*0.205,coast-width*0.78),
			Vector3(shed_width*1.04,0.26,width*0.28),rubber)
		if i<4:
			_box(self,Vector3(lerpf(at,b-width,0.14),water_y+edge+0.01,coast-width*0.48),
				Vector3(shed_width*0.45,0.026,0.14),paint)

	berth_buoys.name="BerthMarkers"
	turn_buoys.name="TurnMarkers"
	add_child(berth_buoys)
	add_child(turn_buoys)
	var off: float=p.breadth+p.dock_gap+maxf(0.9,0.018*length)
	for side in [-1,1]:
		_buoy(berth_buoys,Vector3(x+side*half,water_y,coast+off),green)
	var center:=Vector3(x+0.82*length,water_y,coast+float(p.turn_gap)+0.75*float(p.breadth))
	for i in 4:
		var at:=TAU*float(i)/4.0 + PI*0.25
		var point:=center+Vector3(cos(at),0,sin(at))*clampf(0.19*length,3.8,46.0)
		_buoy(turn_buoys,point,blue)
	_mark(turn_buoys,"ЗОНА РАЗВОРОТА",center+Vector3.UP*2.7,blue.albedo_color)

func bind_current(container: Control,ship: Node) -> void:
	flow_ship=ship
	current_menu.name="PortCurrent"
	current_menu.focus_mode=Control.FOCUS_NONE
	current_menu.tooltip_text="Течение влияет на винт, руль и снос корпуса. Швартовка оценивается относительно причала."
	current_menu.add_item("Течение: нет")
	current_menu.add_item("Вдоль причала →")
	current_menu.add_item("Вдоль причала ←")
	current_menu.add_item("К причалу ↗")
	container.add_child(current_menu)
	current_menu.item_selected.connect(func(id: int):
		var flow: Vector2=CURRENT_OPTIONS[id]
		ship.set_port_current(flow.x,flow.y)
		update_port(JSON.parse_string(ship.port_trial_report())))
	current_arrows.name="CurrentArrows"
	add_child(current_arrows)
	current_arrows.hide()

func bind_moorings(container: Control, ship: Node) -> void:
	var row := HBoxContainer.new()
	row.name="PortMooring"
	container.add_child(row)
	var mesh := CylinderMesh.new()
	mesh.top_radius=1.0
	mesh.bottom_radius=1.0
	mesh.height=1.0
	mesh.radial_segments=6
	for i in 2:
		var b := Button.new()
		b.name=["BowMooring","SternMooring"][i]
		b.size_flags_horizontal=Control.SIZE_EXPAND_FILL
		b.focus_mode=Control.FOCUS_NONE
		row.add_child(b)
		rope_buttons.append(b)
		b.pressed.connect(func():
			var p: Dictionary=JSON.parse_string(ship.port_trial_report())
			var lines: Array=p.get("moorings",[])
			if lines.size()==2:
				ship.set_port_mooring(i,lines[i].rest==null)
				update_port(JSON.parse_string(ship.port_trial_report())))
		var rope := Node3D.new()
		rope.name=["BowRope","SternRope"][i]
		add_child(rope)
		ropes.append(rope)
		var mat := StandardMaterial3D.new()
		mat.shading_mode=BaseMaterial3D.SHADING_MODE_UNSHADED
		rope_materials.append(mat)
		for j in ROPE_LINKS:
			var segment := MeshInstance3D.new()
			segment.mesh=mesh
			segment.material_override=mat
			segment.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			rope.add_child(segment)
		rope.hide()


func _xyz(a: Array) -> Vector3:
	return Vector3(a[0],a[1],a[2])


func _update_moorings(p: Dictionary) -> void:
	var lines: Array=p.get("moorings",[])
	if lines.size()!=2 or rope_buttons.size()!=2:
		return
	for i in 2:
		var line: Dictionary=lines[i]
		var secured: bool=line.rest!=null
		var b := rope_buttons[i]
		b.disabled=bool(p.broken) or not bool(line.available)
		b.text="Отдать: %s"%ROPE_NAMES[i].to_lower() if secured else ROPE_NAMES[i]+" трос"
		if secured:
			b.tooltip_text="Натяжение %.2f кН. Нажми, чтобы отдать швартов."%(float(line.tension)/1000.0)
		else:
			b.tooltip_text="Закрепить у отмеченного причала. Подойди параллельно и сбавь ход."
		var rope := ropes[i]
		rope.visible=secured and not bool(p.broken)
		if not rope.visible:
			continue
		var a:=_xyz(line.from)
		var end:=_xyz(line.to)
		var distance:=a.distance_to(end)
		var sag:=minf(0.9,sqrt(maxf(0.0,float(line.rest)-distance)*distance)*0.45)
		var radius:=clampf(0.0016*float(p.length),0.032,0.16)
		rope_materials[i].albedo_color=Color("#efbd73") if float(line.tension)>0.1 else Color("#bc9c79")
		var last:=a
		for j in ROPE_LINKS:
			var t:=float(j+1)/ROPE_LINKS
			var point:=a.lerp(end,t)-Vector3.UP*(4.0*t*(1.0-t)*sag)
			var delta:=point-last
			var segment: MeshInstance3D=rope.get_child(j)
			segment.visible=delta.length_squared()>0.00001
			if segment.visible:
				var basis:=Basis(Quaternion(Vector3.UP,delta.normalized()))
				segment.transform=Transform3D(basis.scaled_local(Vector3(radius,delta.length()+radius*0.4,radius)),(last+point)*0.5)
			last=point


func _update_current(p: Dictionary) -> String:
	if not flow_ship:
		return ""
	var data: Array=p.get("current_setting",[0.,0.])
	var setting:=Vector2(data[0],data[1])
	for i in CURRENT_OPTIONS.size():
		if setting.is_equal_approx(CURRENT_OPTIONS[i]):
			current_menu.select(i)
			break
	if not setting.is_equal_approx(_chart_flow):
		_chart_flow=setting
		_rebuild_current_arrows()
	current_arrows.visible=map_button.button_pressed and not setting.is_zero_approx()
	if setting.is_zero_approx():
		return ""
	var here: Array=p.get("current_here",[0.,0.])
	var v:=Vector2(here[0],here[1])
	return "
Течение у судна %.2f уз · ход по воде %.2f уз" % [
		v.length()*1.943844,float(p.through_water)*1.943844]

func _rebuild_current_arrows() -> void:
	for child in current_arrows.get_children():
		current_arrows.remove_child(child)
		child.queue_free()
	if _chart_flow.is_zero_approx():
		return
	var tint:=StandardMaterial3D.new()
	tint.albedo_color=Color("#78dfd7")
	tint.shading_mode=BaseMaterial3D.SHADING_MODE_UNSHADED
	for i in 5:
		for j in 3:
			var at:=basin.position+basin.size*Vector2(0.12+0.19*i,0.19+0.30*j)
			var flow: Vector2=flow_ship.port_current_at(at.x,at.y)
			if flow.length()<0.03:
				continue
			var arrow:=Node3D.new()
			current_arrows.add_child(arrow)
			arrow.position=Vector3(at.x,map_y+0.75,at.y)
			arrow.rotation.y=-atan2(flow.y,flow.x)
			var l:=clampf(0.075*basin.size.y,2.2,15.0)*clampf(flow.length()/0.8,0.35,1.3)
			var w:=0.09*l
			var shaft:=_box(arrow,Vector3.ZERO,Vector3(l,w,w),tint)
			shaft.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			for side in [-1,1]:
				var tip:=_box(arrow,Vector3(0.38*l,0.0,side*0.12*l),Vector3(l*0.34,w,w),tint)
				tip.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
				tip.rotation.y=side*0.72

func bind_map(container: Control,previous: Camera3D) -> void:
	orbit=previous
	map.name="HarborMap"
	map.projection=Camera3D.PROJECTION_ORTHOGONAL
	map.far=maxf(750.0,basin.size.length()*3.0)
	add_child(map)
	_fit_map()
	get_viewport().size_changed.connect(_fit_map)
	map_button.name="HarborMapToggle"
	map_button.text="План порта"
	map_button.focus_mode=Control.FOCUS_NONE
	container.add_child(map_button)
	map_button.toggled.connect(func(on: bool):
		current_arrows.visible=on and _chart_flow.is_finite() and not _chart_flow.is_zero_approx()
		if on:
			_fit_map()
			map.make_current()
		else:
			orbit.make_current())


func _fit_map() -> void:
	var at:=basin.get_center()
	var vp:=get_viewport().get_visible_rect().size
	var aspect:=vp.x/maxf(1.0,vp.y)
	var sidebar := smoothstep(1.25,1.65,aspect)
	map.size=lerpf(1.16,1.40,sidebar)*maxf(basin.size.y,basin.size.x/maxf(0.65,aspect))
	# Сдвигаем акваторию за левую панель: стартовый причал
	# и катер остаются видимыми при открытом плане.
	at.x-=0.15*map.size*aspect*sidebar
	map.position=Vector3(at.x,map_y+maxf(65.0,basin.size.length()*0.8),at.y)
	map.look_at(Vector3(at.x,map_y,at.y),Vector3.FORWARD)


func _wall(title: String, center: Vector2, dimensions: Vector2, height: float, y: float) -> void:
	var node:=_box(self,Vector3(center.x,y+height-2.0,center.y),Vector3(dimensions.x,4.0,dimensions.y),stone)
	node.name=title


func _post(at: Vector3,height: float,radius: float,mat: Material,parent: Node3D) -> void:
	var obj:=MeshInstance3D.new()
	var shape:=CylinderMesh.new()
	shape.top_radius=radius
	shape.bottom_radius=radius
	shape.height=height
	shape.radial_segments=9
	obj.mesh=shape
	obj.material_override=mat
	obj.position=at
	parent.add_child(obj)


func _box(parent: Node3D, at: Vector3, size: Vector3, mat: Material) -> MeshInstance3D:
	var node:=MeshInstance3D.new()
	var mesh:=BoxMesh.new()
	mesh.size=size
	node.mesh=mesh
	node.material_override=mat
	node.position=at
	parent.add_child(node)
	return node


func _color_signal(mat: StandardMaterial3D,color: Color) -> void:
	mat.albedo_color=color
	mat.emission_enabled=true
	mat.emission=color*0.42


func _buoy(parent: Node3D, at: Vector3, mat: Material) -> void:
	_post(at+Vector3.UP*0.28,0.76,0.40,mat,parent)
	_post(at+Vector3.UP*0.78,0.35,0.14,steel,parent)


func _mark(parent: Node3D, name_text: String, at: Vector3, color: Color) -> void:
	var label := Label3D.new()
	label.text=name_text
	label.font_size=42
	label.pixel_size=0.020
	label.outline_size=9
	label.modulate=color
	label.billboard=BaseMaterial3D.BILLBOARD_ENABLED
	label.position=at
	parent.add_child(label)


func update_port(p: Dictionary) -> String:
	if p.is_empty():
		return ""
	_update_moorings(p)
	if p.broken:
		return "[color=#eb8b7b]Портовая проба прервана[/color]"
	var phase:=int(p.stage)
	turn_buoys.visible=phase<=1
	berth_buoys.visible=phase!=1
	var title: String=["1/3 · Отход от причала","2/3 · Разворот в бассейне","3/3 · Возврат к причалу","Подход к причалу засчитан"][phase]
	var task: String=["Отойди от стенки не менее чем на %.1f м или выйди вдоль неё."%p.turn_gap,
		"Разверни нос в обратную сторону на свободной воде.",
		"Вернись к отметкам. Выровняй борт и держи ход ниже %.2f уз."%(p.dock_speed*1.943844),
		"Судно остановилось у своего причала."][phase]
	var line:="[color=#97e6d3][b]%s[/b][/color]\n%s" % [title,task]
	line+="\nЗазор %.1f м · ход %.2f уз\nУгол к причалу %.1f° · касания %d" % [
		maxf(0.0,p.gap),p.speed*1.943844,p.error_deg,int(p.contacts)]
	var seconds:=int(p.elapsed)
	line+=" · %d:%02d" % [floori(seconds/60.0),seconds%60]
	if phase==2 and float(p.hold)>0.0:
		line+="\nУдерживай: %.1f / %.1f с" % [p.hold,p.done_hold]
	var lines: Array=p.get("moorings",[])
	if lines.size()==2 and (lines[0].rest!=null or lines[1].rest!=null):
		var loads: Array[String]=[]
		for i in 2:
			if lines[i].rest!=null:
				loads.append("%s %.2f кН"%[ROPE_NAMES[i],float(lines[i].tension)/1000.0])
		line+="\nШвартовы: "+" · ".join(loads)
	return line+_update_current(p)
