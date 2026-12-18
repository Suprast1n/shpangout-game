extends Control
## Небольшие рукава от первого лица, вне геометрии мира и коллизий.
const Appearance := preload("res://scripts/player_appearance.gd")
var kit: Dictionary
var _phase := 0.0
var _motion := 0.0


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter=Control.MOUSE_FILTER_IGNORE
	kit=Appearance.KITS[Appearance.current()]
	visibility_changed.connect(_refresh)
	_refresh()


func _refresh() -> void:
	set_process(is_visible_in_tree())
	if is_visible_in_tree():
		kit=Appearance.KITS[Appearance.current()]
		queue_redraw()


func _process(delta: float) -> void:
	var pace := Input.get_vector("walk_left","walk_right","walk_forward","walk_back").length()
	_motion=lerpf(_motion,pace,minf(delta*8.0,1.0))
	_phase=fposmod(_phase+delta*(4.4+pace*3.1),TAU)
	queue_redraw()


func _draw() -> void:
	if kit.is_empty():
		return
	var unit := clampf(size.y/720.0,0.7,1.7)
	for side: float in [-1.0,1.0]:
		var bob := sin(_phase+PI*0.5*side)*_motion
		var point := Vector2(size.x*(0.17 if side<0.0 else 0.83),size.y+7.0*unit + bob*10.0*unit)
		draw_set_transform(point,0.0,Vector2(unit*side,unit))
		draw_colored_polygon(PackedVector2Array([Vector2(-58,28),Vector2(-26,-25),Vector2(-3,-48),
			Vector2(26,-42),Vector2(39,-24),Vector2(55,30)]),Color(kit.coat).darkened(0.22))
		draw_colored_polygon(PackedVector2Array([Vector2(-25,-26),Vector2(-4,-49),Vector2(27,-43),
			Vector2(28,-34),Vector2(-16,-19)]),Color(kit.trim).darkened(0.23))
		draw_colored_polygon(PackedVector2Array([Vector2(-4,-50),Vector2(2,-63),Vector2(15,-67),
			Vector2(29,-59),Vector2(33,-48),Vector2(25,-42)]),Color(kit.hands).darkened(0.14))
	draw_set_transform(Vector2.ZERO)
