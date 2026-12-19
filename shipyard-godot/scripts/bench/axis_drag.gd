extends RefCounted
## Hold one section axis until Shift is released. The locked coordinate is not snapped.
const HORIZONTAL := 0
const VERTICAL := 1
var axis := -1
var held := false
var anchor := Vector2.ZERO
var offset := Vector2.ZERO

func begin(cursor: Vector2, point: Vector2) -> void:
	anchor = point
	offset = point - cursor
	axis = -1
	held = false

func target(cursor: Vector2, current: Vector2, shift: bool, centerline: bool, threshold: float) -> Vector2:
	var raw := cursor + offset
	if not shift:
		axis = -1
		held = false
		return raw
	if not held:
		anchor = current
		held = true
	if axis < 0:
		var delta := raw - anchor
		if delta.length_squared() < threshold * threshold:
			return anchor
		axis = VERTICAL if centerline or absf(delta.y) > absf(delta.x) else HORIZONTAL
	if axis == HORIZONTAL:
		raw.y = anchor.y
	else:
		raw.x = anchor.x
	return raw
