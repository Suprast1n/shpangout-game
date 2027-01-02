extends Node3D
## Одна сетка прогиба двигает лист, прикреплённые профили и дверную коробку.
const Builder = preload("res://scripts/skin_mesh.gd")
const Grid = preload("res://scripts/bench/chunks.gd")
const STEEL := preload("res://shaders/bent_steel.gdshader")
const PlainPanel = preload("res://scripts/plain_panel.gd")
const SeamHeads = preload("res://scripts/seam_heads.gd")
const Contact = preload("res://scripts/wall_contact.gd")
var sheets := []
var replaced_profiles := {}
var fixed_walls: Mesh
var last := -1
var ship

func setup(sim,design: Dictionary,chunks,original: MeshInstance3D=null) -> void:
	ship = sim
	var layouts: Array = JSON.parse_string(ship.wall_skin_layout())
	if layouts.is_empty() and original and original.mesh:
		layouts=PlainPanel.layout(ship,design)
	if layouts.is_empty():
		return
	var profiles := {}
	for b in design.get("workbench",{}).get("blocks",[]):
		profiles[int(b.id)] = b
	var triangles := PackedVector3Array()
	if original and original.mesh:
		triangles = original.mesh.get_faces()
	for w in layouts:
		var root := Node3D.new()
		var along := Vector3.FORWARD if w.axis==0 else Vector3.RIGHT
		var normal := along.cross(Vector3.UP)
		var orientation := 1. if w.axis==0 else -1.
		root.transform = Transform3D(Basis(along,Vector3.UP,normal),normal*orientation*float(w.at))
		root.name = "Wall%d"%w.slot
		add_child(root)
		var plate := Builder.new()
		w.faces = PackedVector3Array()
		w.holes = []
		w.profiles = []
		if original and original.mesh:
			var keep := PackedVector3Array()
			var tr := root.transform.affine_inverse()
			for i in range(0,triangles.size(),3):
				var a := tr*triangles[i]
				var b := tr*triangles[i+1]
				var c := tr*triangles[i+2]
				var mid := (a+b+c)/3.
				if maxf(absf(a.z),maxf(absf(b.z),absf(c.z)))<0.0001 and mid.x>=w.width[0] and mid.x<=w.width[1] and mid.y>=w.height[0] and mid.y<=w.height[1]:
					plate.split(a,b,c)
					w.faces.append_array(PackedVector3Array([a,b,c]))
				else:
					keep.append_array(triangles.slice(i,i+3))
			triangles = keep
		else:
			var holes: Array = w.holes
			for p in design.get("parts",[]):
				var axis := int(w.axis)
				if p.kind in ["door","window"] and is_equal_approx(p.a[axis],w.at) and is_equal_approx(p.b[axis],w.at):
					holes.append([p.a[1-axis],p.b[1-axis],p.a[2],p.b[2]])
			for door in w.doors:
				if not holes.has(door.frame):
					holes.append(door.frame)
			plate.flat_wall(w,holes)
		if plate.count==0:
			root.queue_free()
			continue
		var buffer := Image.create_empty(int(w.size[0]),int(w.size[1]),false,Image.FORMAT_RGF)
		var texture := ImageTexture.create_from_image(buffer)
		var base := ShaderMaterial.new()
		base.shader = STEEL
		base.set_shader_parameter("limits",Vector4(w.width[0],w.height[0],w.width[1],w.height[1]))
		base.set_shader_parameter("sign_axis",orientation)
		base.set_shader_parameter("skin",texture)
		var painted := base.duplicate() as ShaderMaterial
		painted.set_shader_parameter("plating",true)
		if w.slot<0:
			var pins: PackedFloat64Array=ship.panel_rivets(0)
			if not pins.is_empty():
				painted.set_shader_parameter("contour_gap",true)
				var heads:=SeamHeads.new()
				add_child(heads)
				heads.transform=root.transform
				heads.setup(w,pins)
				w.heads=heads
		_attach(root,plate,painted)
		var braces := Builder.new()
		var doors := []
		for raw_id in w.members:
			var id := int(raw_id)
			if not profiles.has(id):
				continue
			var block: Dictionary = profiles[id]
			var low := Grid.xyz(block.at)
			var strips: Array = chunks._profile(block,low,low+Grid.xyz(block.size))
			for strip in strips:
				var p: Vector3 = root.transform.affine_inverse()*(Grid.pos(Vector3(strip[0]))*0.05)
				var q: Vector3 = root.transform.affine_inverse()*(Grid.pos(Vector3(strip[1]))*0.05)
				braces.box(p.min(q),p.max(q),Color(block.colors[0]).darkened(0.35))
			if not strips.is_empty():
				var inv := root.transform.affine_inverse()
				var start: Vector3 = inv*Grid.pos(Vector3(low))
				var end: Vector3 = inv*Grid.pos(Vector3(low+Grid.xyz(block.size)))
				w.profiles.append(AABB(start.min(end),(end-start).abs()))
			var key := "profile%d"%id
			if chunks.meshes.has(key) and not strips.is_empty():
				chunks.meshes[key].hide()
				replaced_profiles[id] = true
		for door in w.doors:
			braces.jamb(door.frame)
			if door.component!=null:
				# У навесной детали уже есть собственное полотно и шарнир.
				continue
			var leaf := Builder.new()
			leaf.door(door.frame)
			var mat := base.duplicate() as ShaderMaterial
			var node := _attach(root,leaf,mat)
			doors.append({"panel":int(door.panel),"node":node,"frame":door.frame,"mat":mat})
		if braces.count>0:
			_attach(root,braces,base)
		if w.slot<0:
			w.weights=PlainPanel.shape(w)
		sheets.append({"slot":int(w.slot),"image":buffer,"texture":texture,"doors":doors,"root":root,"layout":w,"contacts":[],"contact_tick":-1,"data":PackedFloat32Array()})
	if original and original.mesh and not sheets.is_empty():
		# Все прочие стены остаются в неподвижной сетке и в её коллизии.
		original.hide()
		if not triangles.is_empty():
			var rest := Builder.new()
			for i in range(0,triangles.size(),3):
				rest.tri(triangles[i],triangles[i+1],triangles[i+2],Builder.STEEL)
			fixed_walls = _attach(self,rest,original.material_override).mesh
	refresh()

func _attach(parent: Node3D,builder: Builder,mat: Material) -> MeshInstance3D:
	var piece := MeshInstance3D.new()
	piece.mesh = builder.bake()
	piece.material_override = mat
	piece.extra_cull_margin = 1.
	parent.add_child(piece)
	return piece

func refresh(interval:=1) -> void:
	if sheets.is_empty():
		return
	var tick: int = ship.tick()
	# После одиночного шага на паузе следующего кадра расчёта может не быть.
	if not ship.is_inside_tree() or not ship.can_process():
		interval = 1
	if tick>=last and last>=0 and tick-last<interval:
		return
	last = tick
	for sheet in sheets:
		var image: Image = sheet.image
		var data: PackedFloat32Array = PlainPanel.pixels(sheet.layout,ship.panel_sample(0)) if sheet.slot<0 else ship.wall_skin_pixels(sheet.slot)
		if data.size()!=image.get_width()*image.get_height()*2:
			continue
		if sheet.layout.has("heads"):
			sheet.layout.heads.update(sheet.layout,ship.panel_rivets(0),data)
		sheet.data = data
		image.set_data(image.get_width(),image.get_height(),false,Image.FORMAT_RGF,data.to_byte_array())
		sheet.texture.update(image)
		for d in sheet.doors:
			var frame: Array = d.frame
			var values: PackedFloat64Array = ship.panel_sample(d.panel)
			if values.size()==14:
				d.node.visible = values[13]==0.
				d.mat.set_shader_parameter("leaf",Vector3(frame[2],frame[3],values[5]))

func bind_walk(body: StaticBody3D) -> void:
	for sheet in sheets:
		for piece in sheet.root.get_children():
			if not piece.mesh:
				continue
			var frame := []
			for door in sheet.doors:
				if door.node==piece:
					frame = door.frame
			var contact := Contact.new()
			contact.setup(body,piece,sheet.layout,frame)
			sheet.contacts.append(contact)
	sync_walk(true)

func sync_walk(force:=false, near:=Vector3.INF) -> void:
	if sheets.is_empty():
		return
	var paused: bool = not ship.can_process()
	refresh(1 if force or paused else 2)
	for sheet in sheets:
		if sheet.data.is_empty():
			continue
		# При обходе на паузе часы стоят. Игрок может подойти к листу,
		# для которого раньше пропустили дальнее обновление контакта.
		var age: int = last-sheet.contact_tick
		if not force and age>=0 and age<(1 if paused else 4):
			continue
		if near.is_finite() and not force:
			var local: Vector3 = sheet.root.transform.affine_inverse()*near
			var w: Dictionary = sheet.layout
			if absf(local.z)>4. or local.x<w.width[0]-4. or local.x>w.width[1]+4. or local.y<w.height[0]-4. or local.y>w.height[1]+4.:
				continue
		sheet.contact_tick = last
		for contact in sheet.contacts:
			contact.update(sheet.data)
