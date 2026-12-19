extends Control
## Простой вид от первого лица: один рукав; шаг, присед и прыжок
## сдвигают руку в перспективе, но не поворачивают камеру.
const Appearance := preload("res://scripts/player_appearance.gd")
var kit: Dictionary
var gait := 0.0
var pace := 0.0
var crouch := 0.0
var lift := 0.0
var landing := 0.0


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter=Control.MOUSE_FILTER_IGNORE
	kit=Appearance.KITS[Appearance.current()]
	visibility_changed.connect(_refresh)


func _refresh() -> void:
	if is_visible_in_tree():
		kit=Appearance.KITS[Appearance.current()]
		queue_redraw()


func set_pose(step: float, movement: float, sneaking: float, airborne: float, impact: float) -> void:
	gait=step
	pace=movement
	crouch=sneaking
	lift=airborne
	landing=impact
	queue_redraw()


func _draw() -> void:
	if kit.is_empty():
		return
	var unit := clampf(size.y/720.0,0.65,2.1)
	var push := sin(gait)*pace
	var down := minf(lift,1.0)*11.0+landing*140.0
	var point := Vector2(size.x-minf(82.0*unit,size.x*0.15),size.y+10.0*unit)
	point+=Vector2(-push*18.0,-push*15.0+crouch*8.5+down)*unit
	var lens := unit*(1.0-push*0.105)
	draw_set_transform(point,0,Vector2(lens,lens))
	var cloth := Color(kit.coat)
	var cuff := cloth if kit.id=="deck_officer" else Color(kit.trim)
	var hand := Color(kit.hands)
	# Верхняя и боковая грани дают руке глубину без второго персонажа в сцене.
	_face([Vector2(-9,33),Vector2(-65,-45),Vector2(-42,-58),Vector2(39,7),Vector2(47,33)],cloth)
	_face([Vector2(-65,-45),Vector2(-74,-28),Vector2(-19,39),Vector2(-9,33)],cloth.darkened(0.39))
	_face([Vector2(-65,-45),Vector2(-73,-55),Vector2(-51,-68),Vector2(-42,-58)],cuff)
	_face([Vector2(-74,-28),Vector2(-82,-38),Vector2(-73,-55),Vector2(-65,-45)],cuff.darkened(0.34))
	var stripes := int(kit.get("stripes",0))
	for i in stripes:
		var lengthwise := Vector2(0.75,0.62)
		var start := Vector2(-60,-41)+lengthwise*(2.0+float(i)*7.0)
		var line := Vector2(21,-12)
		var stripe := Color(kit.trim) if kit.id=="deck_officer" else cloth
		_face([start,start+line,start+line+lengthwise*2.7,start+lengthwise*2.7],stripe)
	_face([Vector2(-73,-55),Vector2(-88,-70),Vector2(-67,-81),Vector2(-51,-68)],hand.lightened(0.14))
	_face([Vector2(-82,-38),Vector2(-96,-55),Vector2(-88,-70),Vector2(-73,-55)],hand.darkened(0.32))
	_face([Vector2(-96,-55),Vector2(-92,-68),Vector2(-88,-70)],hand.darkened(0.44))
	draw_set_transform(Vector2.ZERO)


func _face(points: Array[Vector2], color: Color) -> void:
	draw_colored_polygon(PackedVector2Array(points),color)
