extends Node3D
## Открытое плавание: берег, ориентир и команды тяги. Состояние судна ведёт ShipSim.
const ORDERS := [-0.5,-0.25,0.0,0.28,0.55,1.0]
const TITLES := ["Полный назад","Малый назад","Стоп","Малый вперёд","Средний вперёд","Полный вперёд"]
const STOP := 2

var selected := STOP
var quay := Vector3.ZERO
var shore_center := Vector2.ZERO
var fender_edge := PackedVector2Array()
var open_water := false
var details := CheckButton.new()
var onboard_hint := Label.new()


func build(edges: PackedVector3Array, column: VBoxContainer) -> void:
	# Край уже существующей прогулочной набережной; ничего не ставим
	# поперёк стапельных дорожек или пути из русла.
	var i := edges.size() >> 1
	quay=edges[i]
	shore_center=Vector2(quay.x,quay.z)
	var label := Label3D.new()
	label.text="ПРИЧАЛ ВЕРФИ"
	label.pixel_size=0.012
	label.font_size=152
	label.outline_size=16
	label.modulate=Color("#ffdd9e")
	label.rotation_degrees.y=-90.0
	label.position=quay+Vector3(-0.02,0.91,0)
	add_child(label)
	for j in range(i-4,i+5):
		var edge := edges[j]
		# Порог контакта 0,45 м в море от линии основания кранца.
		fender_edge.append(Vector2(edge.x,edge.z))
		if j<i+4:
			var next := edges[j+1]
			for f in [0.26,0.74]:
				var at := edge.lerp(next,f)
				_post(Vector3(at.x-0.18,-0.65,at.z),
					Vector3(0.50,minf(at.y+0.58,2.4),0.38),Color("#25292b"),false)
	for f in [-1,1]:
		var p := edges[i+f*4]+Vector3(0.52,0,0)
		_post(p,Vector3(0.24,2.1,0.24),Color("#343e44"),false)
		_post(p+Vector3.UP*2.08,Vector3(0.42,0.38,0.42),Color("#ffcf82"),true)
	details.name="FreeSailDetails"
	details.text="Подробные приборы"
	details.focus_mode=Control.FOCUS_NONE
	column.add_child(details)


func _post(base: Vector3, size: Vector3, color: Color, emissive: bool) -> void:
	var material := StandardMaterial3D.new()
	material.albedo_color=color
	material.emission_enabled=emissive
	material.emission=color
	var mesh := BoxMesh.new()
	mesh.size=size
	mesh.material=material
	var instance := MeshInstance3D.new()
	instance.mesh=mesh
	instance.position=base+Vector3.UP*size.y*0.5
	add_child(instance)


func mount_hint(layer: CanvasLayer) -> void:
	layer.add_child(onboard_hint)
	onboard_hint.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	onboard_hint.grow_horizontal=Control.GROW_DIRECTION_BOTH
	onboard_hint.offset_top=19.0
	onboard_hint.horizontal_alignment=HORIZONTAL_ALIGNMENT_CENTER
	onboard_hint.mouse_filter=Control.MOUSE_FILTER_IGNORE
	onboard_hint.add_theme_color_override("font_outline_color",Color("#111b24"))
	onboard_hint.add_theme_constant_override("outline_size",7)


func order_key(code: Key) -> bool:
	match code:
		KEY_UP: selected=mini(selected+1,ORDERS.size()-1)
		KEY_DOWN: selected=maxi(selected-1,0)
		KEY_END: selected=STOP
		_: return false
	return true


func order() -> float:
	return ORDERS[selected]


func update_area(ship_position: Vector3,length: float,coast: float) -> void:
	open_water=ship_position.x<coast-maxf(45.0,length*1.1)


func follow_ocean(ocean: MeshInstance3D, focus: Vector3, near_window: Vector2) -> void:
	# Сетка держится вокруг камеры/судна без края моря посреди курса.
	# Сдвиг всегда на целое число ячеек; фаза считается в мировых осях.
	var size := near_window
	var center := Vector2(ocean.position.x,ocean.position.z)
	var at := Vector2(focus.x,focus.z)
	if (at-center).abs().x<size.x*0.21 and (at-center).abs().y<size.y*0.21:
		return
	var cell := size/200.0
	var step := cell*16.0
	var next := at.snapped(step)
	ocean.position=Vector3(next.x,ocean.position.y,next.y)


func summary(knots: float, ship_position: Vector3, independent: bool, fenders: PackedFloat64Array, depth := PackedFloat64Array(), flow := PackedFloat64Array()) -> String:
	var near := "Открытая вода" if open_water else "Акватория верфи"
	var gap := Vector2(ship_position.x,ship_position.z).distance_to(shore_center)
	var command: String = "Раздельно по валам" if independent else TITLES[selected]
	onboard_hint.text="%s   ·   %.1f уз   ·   %s\n↑/↓ — тяга · ←/→ — руль · End — стоп" % [near,knots,command] if not independent else "%s   ·   %.1f уз   ·   %s\n←/→ — руль · F — к телеграфу" % [near,knots,command]
	var quay_hint := "До «Причала верфи»: %.0f м" % gap
	if fenders.size()==2 and fenders[1]>0.0:
		quay_hint="Борт касается кранцев"
		onboard_hint.text+="  ·  Касание кранцев"
	elif fenders.size()==2 and fenders[0]<8.0:
		quay_hint="Зазор до причала: %.1f м" % fenders[0]
	if flow.size()==3:
		var east: float=flow[0]
		var z: float=flow[1]
		var course:=fposmod(rad_to_deg(atan2(east,-z)),360.0)
		var drift: String="Течение %.1f уз на %03d° · Ход относительно берега %.1f уз" % [
			Vector2(east,z).length()*1.943844,roundi(course)%360,flow[2]*1.943844]
		onboard_hint.text+="\n"+drift
		quay_hint+="\nОтносительно воды по курсу: %+.1f уз\n%s" % [knots,drift]
	if depth.size()==4:
		var grounded:=depth[3]>0.0
		var text: String="Дно %.2f м · Под килем %.2f м" % [depth[0],maxf(0.0,depth[1])]
		if grounded:
			text="КАСАНИЕ ДНА  ·  M — проверить фарватер"
		elif depth[1]<0.65:
			text+=" · МЕЛКО"
		onboard_hint.text+="\n"+text
		quay_hint+="\n[color=%s]%s[/color]" % ["#ffc17b" if grounded or depth[1]<0.65 else "#9cdde6",text]
	return "[color=#95D8ED][b]СВОБОДНЫЙ ВЫХОД[/b][/color]\n%s · %.1f уз\nПриказ: %s\n%s" % [near,knots,command,quay_hint]
