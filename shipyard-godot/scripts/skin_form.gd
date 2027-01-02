extends RefCounted
## Отображение поля остаточных перемещений Rust на исходные листы и набор.
## Новые точки добавляются только возле вмятины. При повторном ударе снова
## берём проектный меш: предыдущая стрелка уже входит в поле перемещений.
var original: ArrayMesh
var field := PackedVector4Array()
var frames := {}
var fractures := PackedVector4Array()
var rest := PackedVector3Array()
var _points := PackedVector3Array()
var _normals := PackedVector3Array()
var _uv := PackedVector2Array()
var _bands := PackedVector2Array()
var _indices := PackedInt32Array()
var _mids := {}

func shift(p: Vector3) -> Vector3:
	var d := Vector3.ZERO
	for i in range(0,field.size(),2):
		var c := field[i]
		var w := 1. - p.distance_squared_to(Vector3(c.x,c.y,c.z))/(c.w*c.w)
		if w > 0.:
			var n := field[i+1]
			d -= Vector3(n.x,n.y,n.z)*(w*w*n.w)
	return d

func _near(low: Vector3, high: Vector3) -> float:
	var radius := 0.
	for i in range(0,field.size(),2):
		var c := field[i]
		var p := Vector3(c.x,c.y,c.z)
		if p.distance_squared_to(p.clamp(low,high)) < c.w*c.w:
			radius = c.w
			break
	return radius

func _mid(a: int,b: int) -> int:
	var key := Vector2i(mini(a,b),maxi(a,b))
	if _mids.has(key):
		return _mids[key]
	var k := _points.size()
	_mids[key] = k
	_points.append((_points[a]+_points[b])*.5)
	_normals.append((_normals[a]+_normals[b]).normalized())
	if not _uv.is_empty():
		_uv.append((_uv[a]+_uv[b])*.5)
	if not _bands.is_empty():
		_bands.append((_bands[a]+_bands[b])*.5)
	return k

func _tri(a: int,b: int,c: int,depth: int) -> void:
	var p := _points[a]
	var q := _points[b]
	var r := _points[c]
	var size := _near(p.min(q).min(r),p.max(q).max(r))
	if size>0. and depth<24:
		var ab := p.distance_squared_to(q)
		var bc := q.distance_squared_to(r)
		var ca := r.distance_squared_to(p)
		if maxf(ab,maxf(bc,ca)) > size*size*.012:
			if bc>ab and bc>=ca:
				_split(b,c,a,depth)
			elif ca>ab and ca>bc:
				_split(c,a,b,depth)
			else:
				_split(a,b,c,depth)
			return
	_indices.append(a)
	_indices.append(b)
	_indices.append(c)

func _split(a: int,b: int,c: int,depth: int) -> void:
	var k := _mid(a,b)
	_tri(a,k,c,depth+1)
	_tri(k,b,c,depth+1)

func _mesh(source: ArrayMesh, shell: bool) -> ArrayMesh:
	if not source or field.is_empty():
		if shell:
			rest.clear()
		return source
	var arrays := source.surface_get_arrays(0)
	_points = arrays[Mesh.ARRAY_VERTEX]
	_normals = arrays[Mesh.ARRAY_NORMAL]
	_uv = arrays[Mesh.ARRAY_TEX_UV] if arrays[Mesh.ARRAY_TEX_UV] != null else PackedVector2Array()
	_bands = arrays[Mesh.ARRAY_TEX_UV2] if arrays[Mesh.ARRAY_TEX_UV2] != null else PackedVector2Array()
	_indices = PackedInt32Array()
	_mids.clear()
	if arrays[Mesh.ARRAY_INDEX] == null or arrays[Mesh.ARRAY_INDEX].is_empty():
		for i in range(0,_points.size(),3):
			_tri(i,i+1,i+2,0)
	else:
		var faces: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
		for i in range(0,faces.size(),3):
			_tri(faces[i],faces[i+1],faces[i+2],0)
	if shell:
		rest = _points.duplicate()
	for i in _points.size():
		var p := _points[i]
		var delta := shift(p)
		if delta.is_zero_approx():
			continue
		_points[i] = p+delta
		# Перенос нормали через касательные к деформированной поверхности.
		var n := _normals[i]
		var x := n.cross(Vector3.UP if absf(n.y)<.9 else Vector3.RIGHT).normalized()*.001
		var y := n.cross(x)
		_normals[i] = (x+shift(p+x)-delta).cross(y+shift(p+y)-delta).normalized()
	arrays[Mesh.ARRAY_VERTEX] = _points
	arrays[Mesh.ARRAY_TANGENT] = null
	arrays[Mesh.ARRAY_NORMAL] = _normals
	arrays[Mesh.ARRAY_INDEX] = _indices
	if not _uv.is_empty():
		arrays[Mesh.ARRAY_TEX_UV] = _uv
	if not _bands.is_empty():
		arrays[Mesh.ARRAY_TEX_UV2] = _bands
	var bent := ArrayMesh.new()
	bent.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,arrays)
	_mids.clear()
	return bent

# В месте излома два конца профиля отогнуты внутрь. Локальный
# зазор показываем только на разрушенной раме, без прорези в листе.
func _broken_tip(p: Vector3) -> Vector3:
	var displaced := p + shift(p)
	for fracture in fractures:
		if absf(p.x-fracture.x)>.001:
			continue
		var center:=Vector3(fracture.x,fracture.y,fracture.z)
		var d:=p.distance_to(center)
		if d<fracture.w:
			displaced+=shift(center).normalized()*minf(.055,.3*fracture.w)*pow(1.-d/fracture.w,2.)
	return displaced

func _gap(p: Vector3) -> bool:
	for fracture in fractures:
		if absf(p.x-fracture.x)<.001 and p.distance_to(Vector3(fracture.x,fracture.y,fracture.z))<minf(.03,.16*fracture.w):
			return true
	return false

func _bend_members(profiles: Node3D) -> void:
	for batch in profiles.get_children():
		if not batch is MultiMeshInstance3D:
			continue
		if not frames.has(batch):
			frames[batch] = batch.multimesh
		var base: MultiMesh = frames[batch]
		if field.is_empty():
			batch.multimesh = base
			continue
		var pieces: Array[Transform3D] = []
		for i in base.instance_count:
			var tr := base.get_instance_transform(i)
			var a := tr.origin-tr.basis.y*.5
			var b := tr.origin+tr.basis.y*.5
			var width := _near(a.min(b),a.max(b))
			if width == 0.:
				pieces.append(tr)
				continue
			var rib:=not fractures.is_empty() and absf(a.x-b.x)<.001 and is_equal_approx(tr.basis.x.length(),.04)
			var pitch:=width*(.022 if rib else .075)
			var n := clampi(ceili(a.distance_to(b)/pitch),1,1024)
			var start := _broken_tip(a) if rib else a+shift(a)
			for k in n:
				var p := a.lerp(b,float(k+1)/n)
				var end := _broken_tip(p) if rib else p+shift(p)
				if not rib or not _gap(a.lerp(b,(k+.5)/n)):
					pieces.append(profiles._segment(start,end,tr.basis.x.length()))
				start=end
		var mesh := MultiMesh.new()
		mesh.transform_format=MultiMesh.TRANSFORM_3D
		mesh.mesh=base.mesh
		mesh.instance_count=pieces.size()
		for i in pieces.size():
			mesh.set_instance_transform(i,pieces[i])
		batch.multimesh=mesh

# Внешняя вода, вода трюма и профиль шпангоута используют одну границу.
func _update_mask(game) -> void:
	var count:=field.size()/2
	var texture: ImageTexture
	var low:=Vector3.INF
	var high:=-Vector3.INF
	if count:
		var pixels:=PackedFloat32Array()
		pixels.resize(count*8)
		for i in count:
			var c:=field[2*i]
			var p:=Vector3(c.x,c.y,c.z)
			low=low.min(p-Vector3.ONE*c.w)
			high=high.max(p+Vector3.ONE*c.w)
			for k in 8:
				pixels[i*8+k]=field[2*i+k/4][k%4]
		var img:=Image.create_from_data(2,count,false,Image.FORMAT_RGBAF,pixels.to_byte_array())
		texture=ImageTexture.create_from_image(img)
	for mat in [game.frame_steel,game.sea_material,game.inside.water]:
		if mat:
			mat.set_shader_parameter("dent_count",count)
			mat.set_shader_parameter("dent_field",texture)
			if count:
				mat.set_shader_parameter("dent_low",low)
				mat.set_shader_parameter("dent_high",high)

func sync(game, changed_heads: bool) -> void:
	var next: PackedVector4Array=game.ship.skin_dents()
	var changed := next != field
	if not changed and (field.is_empty() or not changed_heads):
		return
	field=next
	if changed:
		fractures=game.ship.rib_breaks()
		if not original:
			original=game.hull.mesh
		game.hull.mesh=_mesh(original,true)
		_update_mask(game)
		var profiles = game.hull.get_node_or_null("LoftMembers")
		if profiles:
			_bend_members(profiles)
		if game.inside and game.inside.breaches:
			game.inside.breaches.invalidate()
			game.inside.last_tick=-1
	var model=game.fasteners
	if model.count>0:
		if not changed_heads:
			model.render()
		model.straps.mesh=_mesh(model.straps.mesh,false)
		var caps: MultiMesh=model.heads.multimesh
		if caps:
			for i in caps.instance_count:
				var tr := caps.get_instance_transform(i)
				tr.origin+=shift(tr.origin)
				caps.set_instance_transform(i,tr)

func follow_edges(edges: PackedVector4Array) -> PackedVector4Array:
	if field.is_empty():
		return edges
	var out:=PackedVector4Array()
	for i in range(0,edges.size(),2):
		var a:=Vector3(edges[i].x,edges[i].y,edges[i].z)
		var b:=Vector3(edges[i+1].x,edges[i+1].y,edges[i+1].z)
		var n:=1 if _near(a.min(b),a.max(b))==0. else ceili(a.distance_to(b)/.04)
		var start:=a+shift(a)
		for j in n:
			var p:=a.lerp(b,float(j+1)/n)
			var end:=p+shift(p)
			out.append(Vector4(start.x,start.y,start.z,edges[i].w))
			out.append(Vector4(end.x,end.y,end.z,edges[i+1].w))
			start=end
	return out

# Щелчок по прогнувшемуся листу возвращает материальную точку чертежа.
func pick(mesh: ArrayMesh,origin: Vector3,ray: Vector3) -> Array:
	var arrays:=mesh.surface_get_arrays(0)
	var xyz: PackedVector3Array=arrays[Mesh.ARRAY_VERTEX]
	var ids: PackedInt32Array=arrays[Mesh.ARRAY_INDEX]
	var flat:=xyz if rest.is_empty() else rest
	var best:=INF
	var result: Array=[]
	for i in range(0,ids.size(),3):
		var a:=ids[i]
		var b:=ids[i+1]
		var c:=ids[i+2]
		var p=Geometry3D.ray_intersects_triangle(origin,ray,xyz[a],xyz[b],xyz[c])
		if p==null or origin.distance_squared_to(p)>=best:
			continue
		var w:=Geometry3D.get_triangle_barycentric_coords(p,xyz[a],xyz[b],xyz[c])
		var normal: Vector3=(flat[c]-flat[a]).cross(flat[b]-flat[a]).normalized()
		result=[flat[a]*w.x+flat[b]*w.y+flat[c]*w.z,normal]
		best=origin.distance_squared_to(p)
	# На криволинейном участке пересечение плоского треугольника даёт
	# небольшую ошибку обратного переноса. В пределах 2 мм берём ближайший
	# уже известный центр. Само поле и предельная работа остаются в Rust.
	if not result.is_empty():
		var hit: Vector3=result[0]
		var tolerance:=.002*.002
		for i in range(0,field.size(),2):
			var c:=field[i]
			var center:=Vector3(c.x,c.y,c.z)
			if hit.distance_squared_to(center)<tolerance:
				var n:=field[i+1]
				tolerance=hit.distance_squared_to(center)
				result=[center,Vector3(n.x,n.y,n.z)]
	return result
