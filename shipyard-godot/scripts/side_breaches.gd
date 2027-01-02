extends Node3D
## Только видимая обшивка. Исходные отверстия, включая сухие и заделанные,
## принадлежат графу затопления. Между изменениями геометрия не перестраивается.
var projections := PackedVector4Array()
var _last := PackedVector4Array()
var _skins: Array[ShaderMaterial] = []
var _hull: MeshInstance3D
const SEGMENTS := 48
const CUT := 1.14

func setup(hull: MeshInstance3D, inspection: ShaderMaterial) -> void:
	_hull = hull
	_skins = [hull.material_override, inspection]

var _edges := PackedVector4Array()
var _edge_image: ImageTexture

func bind_strap(material: ShaderMaterial) -> void:
	_skins.append(material)

func has_edges() -> bool:
	return not _edges.is_empty()

func update_edges(edges: PackedVector4Array) -> void:
	if edges == _edges:
		return
	_edges = edges
	var count := edges.size() / 2
	if count:
		var pixels := PackedFloat32Array()
		pixels.resize(count * 8)
		for i in edges.size():
			var base := ((i / 2) + (i % 2)*count)*4
			for c in 4:
				pixels[base+c] = edges[i][c]
		var img := Image.create_from_data(count,2,false,Image.FORMAT_RGBAF,pixels.to_byte_array())
		if _edge_image and _edge_image.get_width() == count:
			_edge_image.update(img)
		else:
			_edge_image = ImageTexture.create_from_image(img)
	else:
		_edge_image = null
	for skin in _skins:
		skin.set_shader_parameter("opened_edges", _edge_image)
		skin.set_shader_parameter("opened_edge_count", count)

func invalidate() -> void:
	# Изменились грани листа, заново находим посадочное место пластыря.
	_last = PackedVector4Array([Vector4.ZERO])

func sync(marks: PackedVector4Array) -> bool:
	if marks == _last:
		return false
	_last = marks
	projections.clear()
	for child in get_children():
		remove_child(child)
		child.queue_free()
	var pixels := PackedFloat32Array()
	var faces := _hull.mesh.get_faces() if not marks.is_empty() else PackedVector3Array()
	for i in range(0,marks.size(),2):
		var raw := marks[i]
		var point := Vector3(raw.x,raw.y,raw.z)
		var anchor := _sheet(point,faces)
		var hit := anchor.origin
		if hit == Vector3.ZERO:
			continue
		projections.append(Vector4(raw.x,raw.y,raw.z,hit.z))
		var radius := sqrt(raw.w/PI)
		pixels.append_array(PackedFloat32Array([hit.x,hit.y,hit.z,radius*CUT]))
		var mount := Node3D.new()
		mount.name = "Breach%d" % int(marks[i+1].z)
		add_child(mount)
		mount.transform = anchor
		_rim(mount,radius,marks[i+1].y)
	var count := projections.size()
	var texture: ImageTexture
	if count:
		texture = ImageTexture.create_from_image(Image.create_from_data(
			count,1,false,Image.FORMAT_RGBAF,pixels.to_byte_array()))
	for skin in _skins:
		skin.set_shader_parameter("breach_count",count)
		skin.set_shader_parameter("breach_discs",texture)
	return true

# Пересечение по поперечной оси именно с отрисованными треугольниками.
# Точка расчётной ячейки может оказаться по любую сторону листа.
func _sheet(point: Vector3, faces: PackedVector3Array) -> Transform3D:
	var side := signf(point.z)
	if side == 0.0:
		return Transform3D.IDENTITY
	var origin := Vector3(point.x,point.y,0)
	var nearest := Transform3D.IDENTITY
	var distance := INF
	for i in range(0,faces.size(),3):
		var hit = Geometry3D.ray_intersects_triangle(origin,Vector3.BACK*side,faces[i],faces[i+1],faces[i+2])
		if hit != null and absf(hit.z-point.z) < distance:
			var n := (faces[i+1]-faces[i]).cross(faces[i+2]-faces[i]).normalized()
			if absf(n.z)<0.001:
				continue
			distance = absf(hit.z-point.z)
			# Плоскость листа через центр выреза, локальная Z наружу.
			var basis := Basis(Vector3(1,0,-n.x/n.z),Vector3(0,1,-n.y/n.z),Vector3.BACK*side)
			nearest = Transform3D(basis,hit)
	return nearest

func _material(color: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = 0.66
	m.metallic = 0.16
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m

func _part(parent: Node3D, label: String, mesh: Mesh, pos: Vector3, material: Material) -> void:
	var part := MeshInstance3D.new()
	part.name = label
	part.mesh = mesh
	part.position = pos
	part.material_override = material
	parent.add_child(part)

func _rim(mount: Node3D, radius: float, factor: float) -> void:
	if factor <= 0.0:
		_patch(mount,radius)
		return
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var previous := PackedVector3Array()
	var paint := Color("ac5a34") if factor<1.0 else Color("423633")
	var edge := paint if factor<1.0 else Color("889096")
	var colors := [paint,edge,Color("abb2b7"),edge,paint]
	for i in SEGMENTS+1:
		var a := TAU*i/SEGMENTS
		var d := Vector3(cos(a),sin(a),0)*radius
		var torn := 0.055*sin(7*a)+0.045*sin(13*a)+0.023*cos(21*a)
		var lip := d*sqrt(factor)*(1.0+torn)
		var fold := (0.07+0.19*sin(9*a))*radius
		var outer := d*(1.35+0.07*cos(13*a)+0.04*sin(5*a))
		var row := PackedVector3Array([
			outer+Vector3.BACK*0.002, d*1.16+Vector3.BACK*0.008,
			lip+Vector3.BACK*(fold+0.006),lip+Vector3.BACK*(fold-0.006),
			d*1.16-Vector3.BACK*0.008,outer-Vector3.BACK*0.002])
		if i>0:
			for j in row.size()-1:
				st.set_color(colors[j])
				for v in [previous[j],row[j],row[j+1],previous[j],row[j+1],previous[j+1]]:
					st.add_vertex(v)
		previous = row
	st.generate_normals()
	var steel := _material(Color.WHITE)
	steel.vertex_color_use_as_albedo = true
	_part(mount,"TornEdge",st.commit(),Vector3.ZERO,steel)

func _patch(mount: Node3D, radius: float) -> void:
	# Сжатая прокладка между двумя накладками. Только визуальные меши.
	var gasket := BoxMesh.new()
	gasket.size = Vector3(3.2*radius,3.2*radius,0.024)
	_part(mount,"Gasket",gasket,Vector3.ZERO,_material(Color("252526")))
	var plate := BoxMesh.new()
	plate.size = Vector3(3.0*radius,3.0*radius,0.036)
	_part(mount,"Patch",plate,Vector3.ZERO,_material(Color("a45732")))
	var bolt := CylinderMesh.new()
	bolt.top_radius = radius*0.135
	bolt.bottom_radius = bolt.top_radius
	bolt.radial_segments = 6
	bolt.height = 0.055
	bolt.material = _material(Color("858f8e"))
	for x in [-1,0,1]:
		for y in [-1,0,1]:
			if x==0 and y==0:
				continue
			var pin := MeshInstance3D.new()
			pin.mesh = bolt
			pin.rotation.x = PI/2.0
			pin.position = Vector3(x,y,0)*radius*1.22
			mount.add_child(pin)
