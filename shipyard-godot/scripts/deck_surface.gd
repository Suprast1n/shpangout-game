extends Node3D
## Один меш Rust используется на верстаке, на воде и для коллизии игрока.
var meshes: Array[Mesh] = []
var hatches := {}
var outlines: Array[PackedVector3Array] = []
var rail_faces := PackedVector3Array()
var saloon_doors := {}
const PLANKS := preload("res://shaders/deck_planks.gdshader")
const INNER_DECK := preload("res://shaders/inner_deck.gdshader")
const LOFT_VOLUME := preload("res://scripts/loft_volume.gd")

func set_dusk(on: bool) -> void:
	for deck in get_children():
		var gallery := deck.get_node_or_null("DeckPromenade")
		if gallery:
			gallery.set_dusk(on)
	for room in saloon_doors.values():
		room.set_dusk(on)


static func hatch_id(index: int) -> int:
	# Отдельный диапазон от индексов стен и штатных деталей.
	return -1000001-index

func sync_hatches(openings: Array) -> void:
	for o in openings:
		if o.get("profile_hatch")==null:
			continue
		var id := hatch_id(int(o.profile_hatch))
		if hatches.has(id):
			var leaf: Dictionary=hatches[id]
			leaf.open=bool(o.open)
			leaf.pivot.basis=Basis(leaf.axis,deg_to_rad(100.) if leaf.open else 0.)


const CAMBER_HANDLE := 100
const MAX_PROFILE_POINTS := 129

static func controls(d: Dictionary) -> Array:
	var profile: Array=d.get("profile",[])
	return profile if not profile.is_empty() else [[0.0,d.edge_z[0]],[0.5,d.edge_z[1]],[1.0,d.edge_z[2]]]

static func _slope(points: Array,i: int) -> float:
	var p: Array = points[i]
	if i==0:
		return (points[1][1]-p[1])/(points[1][0]-p[0])
	var h0: float = p[0]-points[i-1][0]
	var d0: float = (p[1]-points[i-1][1])/h0
	if i+1==points.size():
		return d0
	var h1: float = points[i+1][0]-p[0]
	var d1: float = (points[i+1][1]-p[1])/h1
	if d0*d1<=0.0:
		return 0.0
	var a := 2.0*h1+h0
	var b := h1+2.0*h0
	return (a+b)/(a/d0+b/d1)

static func edge_height(d: Dictionary,x: float) -> float:
	var u := clampf((x-d.x[0])/(d.x[1]-d.x[0]),0.0,1.0)
	var points := controls(d)
	var i := 0
	while i+1<points.size()-1 and u>points[i+1][0]:
		i+=1
	var a: Array = points[i]
	var b: Array = points[i+1]
	var h: float = b[0]-a[0]
	var t: float = (u-a[0])/h
	if d.get("straight",false):
		return lerpf(a[1],b[1],t)
	var m0 := _slope(points,i)
	var m1 := _slope(points,i+1)
	return a[1]+t*((b[1]-a[1])*(3.0-2.0*t)*t+h*(1.0-t)*(m0*(1.0-t)-m1*t))

# Оценка для меток чертежа и начальной точки игрока. Сам контакт идёт по мешу.
static func height(d: Dictionary, x: float, y: float=0.0) -> float:
	var side := clampf(2.0*y/d.width,-1.0,1.0)
	return edge_height(d,x)+d.camber*(1.0-side*side)

const DeckPromenade := preload("res://scripts/deck_promenade.gd")
const DeckSaloon := preload("res://scripts/deck_saloon.gd")
const SALOON_DOOR_BASE := -1000000
const PromenadeWood := preload("res://shaders/promenade_wood.gdshader")


func rebuild(design: Dictionary, json: String, ship: Node) -> void:
	meshes.clear()
	hatches.clear()
	outlines.clear()
	rail_faces.clear()
	saloon_doors.clear()
	for child in get_children():
		remove_child(child)
		child.queue_free()
	var decks: Array=design.get("decks",[])
	var clipped_decks: Array[ShaderMaterial] = []
	for i in decks.size():
		var m: Mesh = ship.deck_mesh(json,i)
		meshes.append(m)
		var outline := PackedVector3Array()
		var promenade: bool=decks[i].has("promenade")
		if decks[i].get("follow_hull",false) or decks[i].get("guardrails",false) or promenade:
			outline = ship.deck_outline(json, i)
		outlines.append(outline)
		if m==null:
			continue
		var node := MeshInstance3D.new()
		node.name="Deck%d" % i
		node.mesh=m
		var tint := Color("a3a097") if i%2==0 else Color("8ba3ae")
		if decks[i].get("planked",false):
			var plank_material := ShaderMaterial.new()
			plank_material.shader = PromenadeWood if promenade else PLANKS
			node.material_override=plank_material
		elif decks[i].get("follow_hull",false) and design.has("lofted_shell"):
			var inner := ShaderMaterial.new()
			inner.shader = INNER_DECK
			inner.set_shader_parameter("deck_tint",tint)
			inner.set_shader_parameter("hold_floor", true)
			node.material_override = inner
			clipped_decks.append(inner)
		else:
			var mat := StandardMaterial3D.new()
			mat.albedo_color = tint
			mat.metallic = 0.13
			mat.roughness = 0.78
			node.material_override = mat
		add_child(node)
		if promenade and outline.size()>=4:
			var gallery:=DeckPromenade.new()
			gallery.name="DeckPromenade"
			node.add_child(gallery)
			gallery.build(decks[i],outline)
			rail_faces.append_array(gallery.contacts)
		elif decks[i].get("guardrails",false):
			_add_rails(node,outline)
		if promenade and decks[i].has("saloon") and outline.size()>=4:
			var room:=DeckSaloon.new()
			room.name="PromenadeSaloon"
			node.add_child(room)
			var at:=lerpf(decks[i].x[0],decks[i].x[1],float(decks[i].saloon.at)*0.01)
			room.build(decks[i],outline,edge_height(decks[i],at))
			saloon_doors[SALOON_DOOR_BASE-i]=room
			rail_faces.append_array(room.faces)

		if not decks[i].has("hatch"):
			continue
		var hatch_mesh: Mesh=ship.deck_hatch_mesh(json,i)
		if hatch_mesh==null:
			continue
		var hinge: PackedVector3Array = ship.deck_hatch_hinge(json,i)
		if hinge.size()!=2:
			continue
		var a := hinge[0]
		var b := hinge[1]
		var pivot:=Node3D.new()
		pivot.name="DeckHatch%d" % i
		add_child(pivot)
		pivot.position=a
		var lid:=MeshInstance3D.new()
		lid.mesh=hatch_mesh
		pivot.add_child(lid)
		lid.position=-a
		var finish:=StandardMaterial3D.new()
		finish.albedo_color=Color("51656a")
		finish.metallic=0.38
		finish.roughness=0.62
		lid.material_override=finish
		hatches[hatch_id(i)]={"pivot":pivot,"axis":(b-a).normalized(),"mesh":lid,"open":false}
	if not clipped_decks.is_empty():
		# One immutable ring texture for all matched steel decks on this hull.
		LOFT_VOLUME.bind(LOFT_VOLUME.rings_for(design,null,0),clipped_decks)


func span_at(index: int, x: float, fallback_width: float) -> Vector2:
	if index<0 or index>=outlines.size():
		return Vector2(-fallback_width*0.5,fallback_width*0.5)
	var outline := outlines[index]
	for i in range(2,outline.size(),2):
		if outline[i].x>=x:
			var u := clampf(inverse_lerp(outline[i-2].x,outline[i].x,x),0.0,1.0)
			return Vector2(-lerpf(outline[i-2].z,outline[i].z,u),-lerpf(outline[i-1].z,outline[i+1].z,u))
	return Vector2(-fallback_width*0.5,fallback_width*0.5)


func _bar(a: Vector3,b: Vector3,diameter: float,overlap := 0.0) -> Transform3D:
	var direction := (b-a).normalized()
	var along := direction * ((b-a).length()+overlap)
	var cross := direction.cross(Vector3.UP if absf(direction.y)<0.95 else Vector3.FORWARD).normalized()
	return Transform3D(Basis(cross*diameter,along,cross.cross(direction)*diameter),(a+b)*0.5)


func _add_rails(deck: Node3D, outline: PackedVector3Array) -> void:
	if outline.size()<4:
		return
	var transforms: Array[Transform3D] = []
	for side in range(2):
		var last := Vector3.ZERO
		var distance_to_post := 0.0
		for i in range(side,outline.size(),2):
			var point := outline[i].lerp(outline[i ^ 1],minf(0.20,0.17/maxf(0.001,outline[i].distance_to(outline[i ^ 1]))))
			if i>side:
				for level in [0.48,1.02]:
					transforms.append(_bar(last+Vector3.UP*level,point+Vector3.UP*level,0.046,0.052))
				var length := point.distance_to(last)
				while distance_to_post<=length:
					var foot := last.lerp(point,distance_to_post/maxf(length,0.001))
					transforms.append(_bar(foot-Vector3.UP*0.03,foot+Vector3.UP*1.04,0.055))
					distance_to_post+=2.35
				distance_to_post-=length
			last=point
		if side==1 and outline[-1].is_equal_approx(outline[-2]): continue
		transforms.append(_bar(last-Vector3.UP*0.03,last+Vector3.UP*1.04,0.055))
	var box := BoxMesh.new()
	var steel := StandardMaterial3D.new()
	steel.albedo_color=Color("929993")
	steel.roughness=0.61
	box.material=steel
	var batch := MultiMesh.new()
	batch.transform_format=MultiMesh.TRANSFORM_3D
	batch.mesh=box
	batch.instance_count=transforms.size()
	var cube := box.get_faces()
	for i in transforms.size():
		var rail := transforms[i]
		batch.set_instance_transform(i,rail)
		for p in cube:
			rail_faces.append(rail*p)
	var rails := MultiMeshInstance3D.new()
	rails.name="Guardrails"
	rails.multimesh=batch
	deck.add_child(rails)
