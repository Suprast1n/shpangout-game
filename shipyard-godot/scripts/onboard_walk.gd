extends Node3D
## Игрок и препятствия живут на том же ShipSim, что и видимый чертёж.
## Движение персонажа не меняет массу судна, сохранение и морской replay.
signal active_changed(active: bool)
signal notice(text: String)

const Grid := preload("res://scripts/bench/chunks.gd")
const WALK_LAYER := 1 << 8
const HEIGHT := 1.76
const RADIUS := 0.25
const EYE := 1.62
const SPEED := 3.1
const REACH := 2.5
const Motion := preload("res://scripts/walk_motion.gd")
const Arm := preload("res://scripts/player_sleeves.gd")
const SNEAK_HEIGHT := HEIGHT-Motion.SNEAK_DEPTH
var pose := Motion.new()
var arm := Arm.new()
var reduced := false
var jump_pending := false
var crouching := false
var body_shape := CollisionShape3D.new()
var standing_shape := CapsuleShape3D.new()

const SURFACES := ["block","solid","decor","window","beam","keel","girder","webframe","pillar",
	"battery","pump","motor","valve","display","sensor","switch","light","shaft","bunker","boiler","steamengine","condenser"]

var active := false
var available := false
var deck_candidates: Array[AABB] = []
var profiled_decks: Array = []
var profiled_meshes: Array = []
var fitted_walls: Mesh
var wall_skin
var preferred_deck := -1
var _choose_deck_for_entry := false
const DeckSurface := preload("res://scripts/deck_surface.gd")
var deck_low := 0.0
var door_state := {}
var actor := CharacterBody3D.new()
var view := Camera3D.new()
var capsule := CapsuleShape3D.new()
var overlay := CanvasLayer.new()
var hint := Label.new()
var orbit: Camera3D
var ship: Node3D
var drawing: Node3D
var start_ticks := 0
var previous_mouse := Input.MOUSE_MODE_VISIBLE
var fall_speed := 0.0
var last_message := ""
var message_time := 0.0

func setup(vessel: Node3D, orbit_camera: Camera3D, model: Node3D, parts: Array, skin: Mesh, decks := [], meshes := [], preferred := -1) -> void:
	ship = vessel
	process_mode = Node.PROCESS_MODE_ALWAYS
	orbit = orbit_camera
	drawing = model
	overlay.layer = 2
	add_child(overlay)
	overlay.add_child(arm)
	var cross := Label.new()
	overlay.add_child(cross)
	cross.mouse_filter = Control.MOUSE_FILTER_IGNORE
	cross.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	cross.text = "+"
	var ribbon := Label.new()
	overlay.add_child(ribbon)
	ribbon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ribbon.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	ribbon.grow_horizontal = Control.GROW_DIRECTION_BOTH
	ribbon.offset_top = -50
	ribbon.text = "WASD — ходьба · Пробел — прыжок · Shift — бег · Ctrl — красться · E — дверь или люк · F / Esc — обратно"
	overlay.add_child(hint)
	hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hint.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	hint.grow_horizontal = Control.GROW_DIRECTION_BOTH
	hint.offset_top = -76
	hint.modulate = Color("a9e9df")
	overlay.hide()

	capsule.height = HEIGHT
	capsule.radius = RADIUS
	standing_shape.height=HEIGHT
	standing_shape.radius=RADIUS
	actor.collision_layer = 0
	actor.collision_mask = WALK_LAYER
	actor.platform_floor_layers = 0 # ShipSim уже несёт игрока своим трансформом.
	actor.platform_wall_layers = 0
	actor.floor_max_angle = deg_to_rad(58.)
	actor.floor_snap_length = 0.19
	actor.floor_constant_speed = true
	add_child(actor)
	body_shape.shape = capsule
	body_shape.position.y = HEIGHT / 2.
	actor.add_child(body_shape)
	view.position.y = EYE
	view.near = 0.035
	view.fov = 77.0
	actor.add_child(view)
	# Сами коллизии строятся только по запросу, отдельно от морской физики.
	_parts = parts
	_skin = skin
	profiled_decks=decks
	profiled_meshes=meshes
	preferred_deck=preferred
	available = not profiled_decks.is_empty() or parts.any(func(p): return p.kind in ["solid","block"])

var _parts: Array = []
var span_layout: Array = []
var span_model
var deck_model
var _skin: Mesh
var _built := false

func _body(parent: Node3D) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.process_mode = Node.PROCESS_MODE_ALWAYS
	body.collision_layer = WALK_LAYER
	body.collision_mask = 0
	parent.add_child(body)
	return body

func _shape(parent: StaticBody3D, shape: Shape3D, center := Vector3.ZERO) -> void:
	var collider := CollisionShape3D.new()
	collider.shape = shape
	collider.position = center
	parent.add_child(collider)

func _box(body: StaticBody3D, lo: Vector3, hi: Vector3) -> void:
	var shape := BoxShape3D.new()
	shape.size = (hi - lo).abs()
	_shape(body, shape, (lo + hi) / 2.)

func _build() -> void:
	_built = true
	var fixed := _body(self)
	var walls := fitted_walls
	if wall_skin and not wall_skin.sheets.is_empty():
		wall_skin.bind_walk(fixed)
		walls = wall_skin.fixed_walls
	if walls:
		var wall_shape:=walls.create_trimesh_shape()
		if wall_shape:
			wall_shape.backface_collision=true
			_shape(fixed,wall_shape)
	if span_model:
		for contact in span_model.contacts:
			var body := fixed
			if contact.id!=-1:
				var leaf: Dictionary=span_model.leaves[contact.id]
				body=_body(leaf.pivot)
				body.set_meta("opening",contact.id)
				leaf["body"]=body
				if not door_state.has(contact.id):
					door_state[contact.id]={"open":false,"index":-1,"name":leaf.name}
			var panel := ConvexPolygonShape3D.new()
			panel.points=contact.points
			_shape(body,panel)
	if deck_model:
		if not deck_model.rail_faces.is_empty():
			var rail_contact := ConcavePolygonShape3D.new()
			rail_contact.set_faces(deck_model.rail_faces)
			rail_contact.backface_collision=true
			_shape(fixed,rail_contact)
		for id in deck_model.saloon_doors:
			var room: Node3D=deck_model.saloon_doors[id]
			var body:=_body(room.hinge)
			body.set_meta("opening",id)
			var panel:=ConvexPolygonShape3D.new()
			panel.points=room.door_points
			_shape(body,panel)
			door_state[id]={"open":false,"index":-1,"name":"Дверь в салон"}

		for id in deck_model.hatches:
			var leaf: Dictionary=deck_model.hatches[id]
			var lid: MeshInstance3D=leaf.mesh
			var shape := lid.mesh.create_trimesh_shape()
			if shape:
				shape.backface_collision=true
				var body := _body(lid)
				body.set_meta("opening",id)
				_shape(body,shape)
	var batches := {}
	if _skin:
		var concave := _skin.create_trimesh_shape()
		if concave:
			concave.backface_collision = true
			_shape(fixed, concave)
	for mesh in profiled_meshes:
		if mesh==null:
			continue
		var deck_shape: ConcavePolygonShape3D = mesh.create_trimesh_shape()
		if deck_shape:
			deck_shape.backface_collision=true
			_shape(fixed,deck_shape)
			deck_low=minf(deck_low,mesh.get_aabb().position.y)
	for p in _parts:
		if wall_skin and wall_skin.replaced_profiles.has(int(p.id)):
			continue
		var low: Vector3i = Grid.xyz(p.at)
		var size: Vector3i = Grid.xyz(p.size)
		var high := low + size
		var lo: Vector3 = Grid.pos(Vector3(low))
		var hi: Vector3 = Grid.pos(Vector3(high))
		if drawing.meshes.has("arch%d"%p.id):
			# В проходе под погибью и возле книц используется тот же профиль, что на верфи.
			var beam:Mesh=drawing.meshes["arch%d"%p.id].mesh
			if beam:
				var beam_shape:=beam.create_trimesh_shape()
				beam_shape.backface_collision=true
				_shape(fixed,beam_shape)
		elif p.has("tip"):
			var vertices := PackedVector3Array()
			var box := AABB(lo.min(hi),(hi-lo).abs())
			for i in 8:
				var v := box.get_endpoint(i)
				if v.y==box.end.y:
					v+=Vector3(p.tip[0],0,-p.tip[1])*0.01
				vertices.append(v)
			var post := ConvexPolygonShape3D.new()
			post.points=vertices
			_shape(fixed,post)
		elif p.kind in ["door","hatch"]:
			var id := int(p.id)
			if not drawing.joints.has(id):
				continue
			var pivot: Node3D = drawing.joints[id].node
			var body := _body(pivot)
			body.set_meta("opening", id)
			_box(body, Vector3.ZERO, hi - lo)
			if not door_state.has(id):
				door_state[id] = {"open": p.active, "index": -1, "name": p.name}
		elif p.kind == "stairs":
			var axis: int = Grid.stair_direction(p)
			var points := PackedVector3Array()
			for ends in [0, 1]:
				for side in [0, 1]:
					var point := Vector3(low)
					point[absi(axis) - 1] = high[absi(axis) - 1] if ends else low[absi(axis) - 1]
					var across := 2 - absi(axis)
					point[across] = high[across] if side else low[across]
					point.z -= 3
					points.append(Grid.pos(point))
					point.z = high.z if bool(ends) == (axis > 0) else low.z
					points.append(Grid.pos(point))
			var ramp := ConvexPolygonShape3D.new()
			ramp.points = points
			_shape(fixed, ramp)
		elif p.kind in ["uptake","stack"]:
			var duct:=CylinderShape3D.new()
			duct.height=hi.y-lo.y
			duct.radius=(hi.x-lo.x)*0.5
			_shape(fixed,duct,(lo+hi)*0.5)
		elif p.kind in SURFACES:
			var key := Vector3i((lo / 12.).floor())
			if not batches.has(key):
				batches[key] = _body(self)
			_box(batches[key], lo, hi)
			if p.kind in ["block","solid"] and mini(size.x,size.y) >= 60:
				deck_candidates.append(AABB(lo.min(hi), (hi-lo).abs()))
				deck_low = minf(deck_low, lo.y)
	deck_candidates.sort_custom(func(a: AABB, b: AABB):
		if not is_equal_approx(a.end.y,b.end.y):
			return a.end.y > b.end.y
		return a.size.x * a.size.z > b.size.x * b.size.z)

	if span_model:
		set_openings(JSON.parse_string(ship.flooding_report()).openings)

func set_openings(openings: Array) -> void:
	if deck_model:
		deck_model.sync_hatches(openings)
	for o in openings:
		if o.get("profile_hatch")!=null:
			var key:=DeckSurface.hatch_id(int(o.profile_hatch))
			if deck_model and deck_model.hatches.has(key):
				door_state[key]={"open":o.open,"index":int(o.index),"name":o.name}

		if span_model and o.get("span_index") != null and o.kind in ["door","window"]:
			var id := -int(o.span_index)-2
			if not span_model.leaves.has(id):
				continue
			var leaf: Dictionary = span_model.leaves[id]
			leaf.pivot.visible = not o.shattered
			if o.shattered:
				if leaf.has("body"):
					leaf.body.collision_layer = 0
				door_state.erase(id)
				continue
			leaf.pivot.basis = Basis(leaf.axis, PI*0.5 if o.open else 0.0)
			door_state[id] = {"open": o.open, "index": int(o.index), "name": leaf.name}
		if o.get("component_id") != null and o.kind in ["door","hatch"]:
			door_state[int(o.component_id)] = {"open": o.open, "index": int(o.index), "name": o.name}

func request_start(chosen_deck := false) -> void:
	if active or start_ticks > 0:
		return
	if not available:
		notice.emit("Для прогулки нужна палуба из деталей верстака.")
		return
	if not _built:
		_build()
	elif wall_skin:
		wall_skin.sync_walk(true)
	_set_capsule(false)
	pose.reset()
	view.position.y=EYE
	crouching=false
	jump_pending=false
	_choose_deck_for_entry=chosen_deck
	start_ticks = 2

func stop() -> void:
	start_ticks = 0
	jump_pending=false
	if not active:
		return
	active = false
	overlay.hide()
	orbit.make_current()
	Input.mouse_mode = previous_mouse
	active_changed.emit(false)

func _exit_tree() -> void:
	if active:
		Input.mouse_mode = previous_mouse

const SPAWN_POINTS := [Vector2(0.5,0.5),Vector2(0.25,0.5),Vector2(0.75,0.5),
	Vector2(0.5,0.25),Vector2(0.5,0.75),Vector2(0.25,0.25),Vector2(0.75,0.75),
	Vector2(0.1,0.5),Vector2(0.9,0.5),Vector2(0.25,0.75),Vector2(0.75,0.25)]


# Не начинаем посадку в районе рубки: на том же уровне прежде
# проверяем открытую оконечность. Для выбранной палубы приоритет не меняем.
const OPEN_BOARD_POINTS := [Vector2(0.86,0.5),Vector2(0.14,0.5),Vector2(0.75,0.5),
	Vector2(0.25,0.5),Vector2(0.86,0.34),Vector2(0.86,0.66),Vector2(0.14,0.34),
	Vector2(0.14,0.66),Vector2(0.5,0.5),Vector2(0.5,0.25),Vector2(0.5,0.75),
	Vector2(0.25,0.25),Vector2(0.25,0.75),Vector2(0.75,0.25),Vector2(0.75,0.75)]
const BOARD_ROUTE := 1.25


func _board_top() -> float:
	var top := _skin.get_aabb().end.y if _skin else 0.0
	for mesh: Mesh in profiled_meshes:
		if mesh:
			top=maxf(top,mesh.get_aabb().end.y)
	for p in _parts:
		var low: Vector3i=Grid.xyz(p.at)
		var high: Vector3i=low+Grid.xyz(p.size)
		top=maxf(top,Grid.pos(Vector3(high)).y)
	if span_model:
		for contact in span_model.contacts:
			for point: Vector3 in contact.points:
				top=maxf(top,point.y)
	if deck_model:
		for point: Vector3 in deck_model.rail_faces:
			top=maxf(top,point.y)
	return top+HEIGHT+1.0


func _spawn() -> bool:
	var space := get_world_3d().direct_space_state
	var query := PhysicsShapeQueryParameters3D.new()
	query.collision_mask = WALK_LAYER
	query.shape = capsule
	var ray := PhysicsRayQueryParameters3D.new()
	ray.collision_mask=WALK_LAYER
	var selected := _choose_deck_for_entry and preferred_deck>=0 and preferred_deck<profiled_decks.size()
	# Верхние площадки верстака и профилированные палубы участвуют в одном
	# поиске. Явно выбранная в редакторе палуба остаётся отдельной командой.
	var surfaces: Array[Dictionary]=[]
	for i in profiled_decks.size():
		if (selected and i!=preferred_deck) or profiled_meshes[i]==null:
			continue
		surfaces.append({"deck":i,"height":profiled_meshes[i].get_aabb().end.y})
	if not selected:
		for i in mini(128,deck_candidates.size()):
			surfaces.append({"box":deck_candidates[i],"height":deck_candidates[i].end.y})
		surfaces.sort_custom(func(a: Dictionary,b: Dictionary):return a.height>b.height)
	var overhead := _board_top() if not selected else 0.0
	var sight := _boarding_sight_range() if not selected else 0.0
	for surface in surfaces:
		for uv: Vector2 in (SPAWN_POINTS if selected else OPEN_BOARD_POINTS):
			var foot: Vector3
			if surface.has("deck"):
				foot=_profile_foot(surface.deck,uv)
			else:
				var box: AABB=surface.box
				var inset:=RADIUS+0.03
				foot=Vector3(lerpf(box.position.x+inset,box.end.x-inset,uv.x),box.end.y,
					lerpf(box.position.z+inset,box.end.z-inset,uv.y))
			if not foot.is_finite():
				continue
			# Ищем реальную поверхность. Открытый люк, ступень или декор
			# над палубой не должны отправить игрока внутрь обшивки.
			# Для выбранной нижней палубы зондируем только её уровень.
			ray.from=to_global(Vector3(foot.x,foot.y+0.24 if selected else overhead,foot.z))
			ray.to=to_global(foot-Vector3.UP*0.24)
			var hit:=space.intersect_ray(ray)
			if hit.is_empty():
				continue
			var surface_point:=to_local(hit.position)
			var up:=global_basis.orthonormalized().y
			if absf(surface_point.y-foot.y)>0.20 or hit.normal.dot(up)<0.55:
				continue
			if _try_foot(space,query,surface_point+Vector3.UP*0.055,not selected,overhead,sight):
				return true
	return false


func _profile_foot(index: int, uv: Vector2) -> Vector3:
	var d: Dictionary=profiled_decks[index]
	var x:=lerpf(d.x[0]+RADIUS+0.03,d.x[1]-RADIUS-0.03,uv.x)
	var span:=Vector2(-0.5*d.width,0.5*d.width)
	if deck_model:
		span=deck_model.span_at(index,x,d.width)
	var free_width:=span.y-span.x-2.0*(RADIUS+0.03)
	if free_width<=0.0:
		return Vector3(INF,INF,INF)
	var z: float=-(0.5*(span.x+span.y)+free_width*(0.5-uv.y))
	for hole in d.get("shafts",[]):
		if x>hole.x[0]-RADIUS and x<hole.x[1]+RADIUS and -z>hole.y[0]-RADIUS and -z<hole.y[1]+RADIUS:
			return Vector3(INF,INF,INF)
	var key:=DeckSurface.hatch_id(index)
	if deck_model and deck_model.hatches.has(key) and deck_model.hatches[key].open:
		var h: Dictionary=d.hatch
		if x>h.x[0]-RADIUS and x<h.x[1]+RADIUS and -z>h.y[0]-RADIUS and -z<h.y[1]+RADIUS:
			return Vector3(INF,INF,INF)
	var height_at_foot:=DeckSurface.height(d,x,-z)
	if d.get("follow_hull",false):
		var t:=clampf(2.0*(-z-span.x)/(span.y-span.x)-1.0,-1.0,1.0)
		height_at_foot=DeckSurface.edge_height(d,x)+d.camber*(1.0-t*t)
	return Vector3(x,height_at_foot,z)


# Пройти первые шаги важнее, чем только поместить капсулу в одну точку:
# тесный карман между стенками/оборудованием может иметь свободный потолок.
func _boarding_heading(space: PhysicsDirectSpaceState3D, query: PhysicsShapeQueryParameters3D,
		foot: Vector3, basis: Basis, overhead: float) -> Vector3:
	var probe := PhysicsRayQueryParameters3D.new()
	probe.collision_mask=WALK_LAYER
	for direction: Vector3 in [Vector3.RIGHT,Vector3.LEFT,Vector3.FORWARD,Vector3.BACK]:
		var supported := true
		for alpha: float in [0.42,0.82,1.0]:
			var sample:=foot+direction*(BOARD_ROUTE*alpha)
			probe.from=to_global(Vector3(sample.x,overhead,sample.z))
			probe.to=to_global(sample-Vector3.UP*0.30)
			var ground:=space.intersect_ray(probe)
			if ground.is_empty() or ground.normal.dot(basis.y)<0.55:
				supported=false
				break
			var local_ground:=to_local(ground.position)
			if absf(local_ground.y-foot.y)>0.26:
				supported=false
				break
		if not supported:
			continue
		# Небольшой запас над настилом для выпуклой палубы: проверяем
		# не только центр прохода, но всю стоящую капсулу игрока.
		query.transform=Transform3D(basis,to_global(foot+Vector3.UP*(HEIGHT/2.0+0.12)))
		if not space.intersect_shape(query,1).is_empty():
			continue
		query.motion=basis*direction*BOARD_ROUTE
		var sweep:=space.cast_motion(query)
		query.motion=Vector3.ZERO
		if not sweep.is_empty() and sweep[0]>=0.99:
			return direction
	return Vector3.ZERO


func _boarding_sight_range() -> float:
	var extent:=_skin.get_aabb().size.length() if _skin else 0.0
	for mesh: Mesh in profiled_meshes:
		if mesh:
			extent=maxf(extent,mesh.get_aabb().size.length())
	for deck: AABB in deck_candidates:
		extent=maxf(extent,deck.size.length())
	return maxf(32.0,extent+2.0)


func _is_outside(space: PhysicsDirectSpaceState3D, foot: Vector3, sight: float) -> bool:
	# Высокие стенки замкнутой рубки должны отсечь даже достаточно
	# просторный карман без крыши. Низкие леера не перекрывают вид.
	var ray:=PhysicsRayQueryParameters3D.new()
	ray.collision_mask=WALK_LAYER
	var head:=foot+Vector3.UP*(EYE-0.05)
	ray.from=to_global(head)
	for i in 8:
		var azimuth:=float(i)*TAU/8.0
		ray.to=to_global(head+Vector3(cos(azimuth),0.0,sin(azimuth))*sight)
		if space.intersect_ray(ray).is_empty():
			return true
	return false


func _try_foot(space: PhysicsDirectSpaceState3D, query: PhysicsShapeQueryParameters3D,
		foot: Vector3, exposed: bool, overhead: float, sight: float) -> bool:
	var basis := global_basis.orthonormalized()
	query.transform=Transform3D(basis,to_global(foot+Vector3.UP*HEIGHT/2.0))
	if not space.intersect_shape(query,1).is_empty():
		return false
	var heading:=Vector3.RIGHT
	if exposed:
		heading=_boarding_heading(space,query,foot,basis,overhead)
		if heading.is_zero_approx() or not _is_outside(space,foot,sight):
			return false
	actor.up_direction=basis.y
	actor.position = foot
	actor.rotation.y = atan2(-heading.x,-heading.z)
	actor.velocity = Vector3.ZERO
	view.rotation.x = 0.0
	fall_speed = 0.0
	message_time = 0.0
	previous_mouse = Input.mouse_mode
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	view.make_current()
	overlay.show()
	active = true
	active_changed.emit(true)
	return true


func look(relative: Vector2) -> void:
	actor.rotate_y(-relative.x * 0.0025)
	view.rotation.x = clampf(view.rotation.x - relative.y * 0.0025,-1.48,1.48)

func jump() -> void:
	if active:
		jump_pending=true


func _set_capsule(low: bool) -> void:
	reduced=low
	capsule.height=SNEAK_HEIGHT if low else HEIGHT
	body_shape.position.y=capsule.height*0.5


func _space_to_stand() -> bool:
	var query := PhysicsShapeQueryParameters3D.new()
	query.collision_mask=WALK_LAYER
	query.shape=standing_shape
	# Пол уже держит ноги: малый отступ не принимает его за низкий потолок.
	query.transform=Transform3D(actor.global_basis.orthonormalized(),actor.to_global(Vector3.UP*(HEIGHT*0.5+0.026)))
	query.exclude=[actor.get_rid()]
	return get_world_3d().direct_space_state.intersect_shape(query,1).is_empty()


func _physics_process(delta: float) -> void:
	if wall_skin and (active or start_ticks>0):
		wall_skin.sync_walk(start_ticks>0,actor.position)
	if start_ticks > 0:
		start_ticks -= 1
		if start_ticks == 0 and not _spawn():
			notice.emit("Не нашлось безопасного выхода на палубу: нужен свободный настил и проход.")
		return
	if not active:
		return
	var movement := Input.get_vector("walk_left","walk_right","walk_forward","walk_back")
	var basis := actor.global_basis.orthonormalized()
	actor.up_direction=basis.y
	var floor_before := actor.is_on_floor()
	var wants_low := Input.is_action_pressed("walk_sneak")
	crouching=wants_low or (reduced and not _space_to_stand())
	if reduced!=crouching:
		_set_capsule(crouching)
	if jump_pending and floor_before:
		fall_speed=Motion.JUMP_SPEED
	else:
		fall_speed=-0.5 if floor_before else maxf(-22.0,fall_speed-Motion.GRAVITY*delta)
	jump_pending=false
	var plane := basis.x*movement.x+basis.z*movement.y
	var running := not crouching and Input.is_action_pressed("walk_run")
	var speed := SPEED*Motion.speed_scale(crouching,running)
	actor.velocity=plane*speed+basis.y*fall_speed
	var from := actor.global_position
	actor.move_and_slide()
	if actor.is_on_ceiling() and fall_speed>0.0:
		fall_speed=0.0
	var airtime := not actor.is_on_floor()
	if not airtime and not floor_before and fall_speed<-1.0:
		pose.touchdown()
	var moved := clampf((actor.global_position-from).slide(basis.y).length()/maxf(delta*speed,0.0001),0.0,1.0)
	var bob := pose.step(delta,moved,crouching,airtime,running)
	view.position.y=EYE-Motion.SNEAK_DEPTH*pose.crouch_blend+bob
	arm.set_pose(pose.gait,pose.pace,pose.crouch_blend,0.5 if airtime else 0.0,pose.landing)
	if actor.position.y < deck_low-2.0:
		stop()
		notice.emit("Вы за бортом. F — снова выйти на палубу.")
		return
	var id := aimed_opening()
	message_time -= delta
	if message_time > 0.:
		hint.text = last_message
	elif door_state.has(id):
		var door: Dictionary = door_state[id]
		hint.text = "E · %s: %s" % ["закрыть" if door.open else "открыть",door.name]
	else:
		hint.text = ""

func aimed_opening() -> int:
	var origin := view.global_position
	var ray := PhysicsRayQueryParameters3D.create(origin, origin-view.global_basis.z*REACH,WALK_LAYER)
	var hit := get_world_3d().direct_space_state.intersect_ray(ray)
	return int(hit.collider.get_meta("opening",-1)) if not hit.is_empty() else -1

func interact() -> void:
	var id := aimed_opening()
	if not door_state.has(id):
		return
	var door: Dictionary = door_state[id]
	if deck_model and deck_model.saloon_doors.has(id):
		var room: Node3D=deck_model.saloon_doors[id]
		if door.open and not room.can_close(actor.global_position):
			last_message="Отойдите от проёма, чтобы закрыть дверь салона."
			message_time=2.3
			return
		door.open=not door.open
		room.move_door(door.open)
		return

	if door.index < 0:
		# На глухой декоративной границе гидравлического прохода может не быть.
		door.open = not door.open
		if id < -1:
			var leaf: Dictionary=span_model.leaves[id]
			leaf.pivot.basis=Basis(leaf.axis,PI*0.5 if door.open else 0.0)
		else:
			drawing._set_open(id,door.open)
	elif not ship.can_process():
		last_message = "Нажмите P, чтобы продолжить моделирование."
		message_time = 2.0
	elif ship.order_opening(door.index,not door.open,0.0):
		last_message = "Открываю: " + door.name if not door.open else "Закрываю: " + door.name
		message_time = 0.5
