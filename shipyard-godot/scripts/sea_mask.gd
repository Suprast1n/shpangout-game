extends RefCounted
## Статическая маска наружной воды. В листе — точный AABB ячейки,
## в ветке — объединение детей. Индекс после ветки позволяет тестировать
## точку в шейдере без стека и без перебора всех ячеек за бортом.
const WIDTH := 256
var _nodes: Array[Vector4] = []
var texture: ImageTexture
var count := 0

func build(points: PackedVector3Array) -> void:
	var boxes: Array[AABB] = []
	for i in range(0,points.size(),2):
		boxes.append(AABB(points[i],points[i+1]-points[i]))
	_nodes.clear()
	if not boxes.is_empty():
		_branch(boxes)
	count = _nodes.size()/2
	texture = null
	if count == 0:
		return
	var pixels := PackedFloat32Array()
	pixels.resize(WIDTH*ceili(float(_nodes.size())/WIDTH)*4)
	for i in _nodes.size():
		var a := _nodes[i]
		pixels[i*4] = a.x
		pixels[i*4+1] = a.y
		pixels[i*4+2] = a.z
		pixels[i*4+3] = a.w
	texture = ImageTexture.create_from_image(Image.create_from_data(
		WIDTH,pixels.size()/(WIDTH*4),false,Image.FORMAT_RGBAF,pixels.to_byte_array()))

func _branch(boxes: Array[AABB]) -> void:
	var bounds := boxes[0]
	for b in boxes:
		bounds = bounds.merge(b)
	var i := _nodes.size()
	_nodes.append(Vector4(bounds.position.x,bounds.position.y,bounds.position.z,0.0))
	_nodes.append(Vector4(bounds.end.x,bounds.end.y,bounds.end.z,0.0))
	if boxes.size()>1:
		var axis := bounds.size.max_axis_index()
		boxes.sort_custom(func(a: AABB,b: AABB) -> bool:
			return a.get_center()[axis]<b.get_center()[axis])
		var mid := boxes.size()/2
		_branch(boxes.slice(0,mid))
		_branch(boxes.slice(mid))
	_nodes[i].w = float(_nodes.size()/2)
