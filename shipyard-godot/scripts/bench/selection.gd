extends RefCounted
## Операции над выделенной сборкой в целых сантиметрах.
const Grid := preload("res://scripts/bench/chunks.gd")

static func bounds(blocks: Array) -> AABB:
	var box := AABB()
	for i in blocks.size():
		var b: Dictionary = blocks[i]
		var piece := AABB(Vector3(Grid.xyz(b.at)),Vector3(Grid.xyz(b.size)))
		box = piece if i==0 else box.merge(piece)
	return box

static func extract(data: Dictionary, ids: Array) -> Dictionary:
	return {
		"blocks":data.blocks.filter(func(b):return int(b.id) in ids).duplicate(true),
		"spans":data.get("spans",[]).filter(func(s):return int(s.a) in ids and int(s.b) in ids).duplicate(true),
		"links":data.links.filter(func(l):return int(l.a) in ids and int(l.b) in ids).duplicate(true)
	}

static func remove(data: Dictionary, ids: Array) -> void:
	data.blocks = data.blocks.filter(func(b):return int(b.id) not in ids)
	if data.has("spans"):
		data.spans=data.spans.filter(func(s):return int(s.a) not in ids and int(s.b) not in ids)
	data.links = data.links.filter(func(l):return int(l.a) not in ids and int(l.b) not in ids)

static func _points(line:Dictionary)->Array:
	var pts:Array=line.get("via_cm",[]).duplicate()
	if line.has("manifold"):
		pts.append(line.manifold.junction_cm)
		for branch in line.manifold.get("branches",[]): pts.append_array(branch.via_cm)
	return pts

static func paste(data: Dictionary, fragment: Dictionary, at: Vector3i) -> Array:
	var shift := at - Vector3i(bounds(fragment.blocks).position)
	var ids := {}
	var serial := 1
	for b in data.blocks:
		serial = maxi(serial,int(b.id)+1)
	for b in fragment.blocks:
		var placed: Dictionary = b.duplicate(true)
		ids[int(b.id)] = serial
		placed.id = serial
		placed.at = Grid.array(Grid.xyz(b.at)+shift)
		data.blocks.append(placed)
		serial += 1
	for s in fragment.get("spans",[]):
		var span: Dictionary=s.duplicate()
		span.a=ids[int(s.a)]
		span.b=ids[int(s.b)]
		if not data.has("spans"):
			data.spans=[]
		data.spans.append(span)
	for l in fragment.links:
		var link:Dictionary=l.duplicate(true)
		link.a=ids[int(l.a)]
		link.b=ids[int(l.b)]
		var line:Dictionary=link.get("pipe",link.get("bilge",{}))
		for point in _points(line):
			for i in 3: point[i]+=shift[i]
		data.links.append(link)
	return ids.values()

static func transform(blocks: Array, axis: int, flip: bool, links:Array=[]) -> void:
	var box := bounds(blocks)
	var axis_a := axis if flip else (axis+1)%3
	var axis_b := axis if flip else (axis+2)%3
	# Трасса переносится вместе с парой механизмов. При движении одного
	# механизма промежуточные точки остаются привязанными к корпусу.
	if not links.is_empty():
		var ids:=blocks.map(func(b):return int(b.id))
		for link in links:
			if link.a not in ids or link.b not in ids: continue
			var line:Dictionary=link.get("pipe",link.get("bilge",{}))
			for point in _points(line):
				var previous:int=point[axis_a]
				point[axis_a]=int(box.position[axis_a]+box.end[axis_b])-point[axis_b]
				if not flip: point[axis_b]=int(box.position[axis_b]-box.position[axis_a])+previous
	for b in blocks:
		if flip and b.kind=="propeller" and b.has("drive"):
			b.drive.left_hand=not b.drive.get("left_hand",false)
			if axis==1 and b.drive.get("channel","auto") in ["port","starboard"]:
				b.drive.channel="starboard" if b.drive.channel=="port" else "port"
		var lo := Grid.xyz(b.at)
		if b.has("tip"):
			if flip:
				if axis<2:
					b.tip[axis]=-b.tip[axis]
				else:
					lo.x+=b.tip[0]
					lo.y+=b.tip[1]
					b.tip=[-b.tip[0],-b.tip[1]]
			elif axis==2:
				b.tip=[-b.tip[1],b.tip[0]]
		var dims := Grid.xyz(b.size)
		var pos := lo
		pos[axis_a] = int(box.position[axis_a]+box.end[axis_b])-lo[axis_b]-dims[axis_b]
		if not flip:
			pos[axis_b] = int(box.position[axis_b]-box.position[axis_a])+lo[axis_a]
			b.size[axis_a] = dims[axis_b]
			b.size[axis_b] = dims[axis_a]
		b.at = Grid.array(pos)
		for i in 3:
			var direction := int(b.axes[i])
			if absi(direction)==axis_b+1:
				b.axes[i] = -signi(direction)*(axis_a+1)
			elif absi(direction)==axis_a+1:
				b.axes[i] = signi(direction)*(axis_b+1)
		for property in ["colors","glow"]:
			var old: Array = b[property].duplicate()
			for side in 2:
				b[property][2*axis_a+side] = old[2*axis_b+1-side]
				if not flip:
					b[property][2*axis_b+side] = old[2*axis_a+side]

## Вычитаем прямоугольный объём. Сохраняем до шести непересекающихся
## фрагментов, их материал и окраску. В проёме не остаётся детали.
static func carve(data: Dictionary, hole: AABB) -> void:
	var pieces := []
	var serial := 1
	for b in data.blocks:
		serial = maxi(serial,int(b.id)+1)
	for b in data.blocks:
		var box := AABB(Vector3(Grid.xyz(b.at)),Vector3(Grid.xyz(b.size)))
		if b.kind not in ["block","solid"] or not hole.intersects(box):
			pieces.append(b)
			continue
		var inside := box.intersection(hole)
		for axis in 3:
			for side in 2:
				var slab := box
				if side==0:
					slab.size[axis] = inside.position[axis]-box.position[axis]
					box.size[axis] -= slab.size[axis]
					box.position[axis] = inside.position[axis]
				else:
					slab.position[axis] = inside.end[axis]
					slab.size[axis] = box.end[axis]-inside.end[axis]
					box.size[axis] -= slab.size[axis]
				if slab.size[axis] > 0:
					var new_piece: Dictionary = b.duplicate(true)
					new_piece.id = serial
					serial += 1
					new_piece.at = Grid.array(Vector3i(slab.position))
					new_piece.size = Grid.array(Vector3i(slab.size))
					pieces.append(new_piece)
	data.blocks = pieces
