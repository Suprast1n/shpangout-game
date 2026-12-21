extends Node
## Береговой спуск с реальным верстаком: от 16 м до 270 м, без смены судна.
const Slipway := preload("res://scripts/slipway.gd")
const SMALL := "user://slipway-small-test.json"
const PAPER := "user://slipway-paper-test.png"
var ok := true
var editor
var view


func _ready() -> void:
	exercise.call_deferred()


func tower_footings_are_seated(slip: Node3D) -> bool:
	var portal: Node3D=slip.portal
	var pads := portal.get_node_or_null("TowerPedestals") as MultiMeshInstance3D
	var plates := portal.get_node_or_null("TowerBasePlates") as MultiMeshInstance3D
	if not pads or not plates:
		return false
	var levels: PackedFloat32Array=portal.tower_foot_levels
	var count: int=portal.tower_count
	if levels.size()!=count or pads.multimesh.instance_count!=4*count or plates.multimesh.instance_count!=4*count:
		return false
	for i in 4*count:
		var pad: Transform3D=portal.pedestal_transforms[i]
		var plate: Transform3D=portal.base_plate_transforms[i]
		var row := floori(float(i)/(4.0*count/3.0))
		var strip := slip.foundations.get_child(row*2+1) as MeshInstance3D
		var strip_size: Vector3=strip.mesh.size
		var base_y := pad.origin.y-pad.basis.y.length()*0.5
		if not is_equal_approx(base_y,slip.foundation_y-0.03):
			return false
		if absf(pad.origin.z-strip.position.z)+pad.basis.z.length()*0.5>strip_size.z*0.5:
			return false
		if not is_equal_approx(plate.origin.y-plate.basis.y.length()*0.5,pad.origin.y+pad.basis.y.length()*0.5):
			return false
		if not is_equal_approx(plate.origin.y+plate.basis.y.length()*0.5,levels[floori(i/4.0)]):
			return false
		if not is_equal_approx(levels[floori(i/4.0)],levels[0]):
			return false
	return true


func spectators_stay_on_shore(slip: Node3D) -> bool:
	var crowd = slip.spectators
	if crowd.pens.size()<3 or crowd.feet.size()<24 or crowd.get_child_count()!=3:
		return false
	var kept_clear: Array[Rect2] = []
	for areas in [slip.stock.pads,slip.stock.service_lanes,slip.yard_detail.landing_drives,
			slip.riverbank.gate_lanes,slip.riverbank.workshop_drives]:
		kept_clear.append_array(areas)
	for pen in crowd.pens:
		if not slip.walk.blockers.has(pen) or kept_clear.any(func(area: Rect2): return area.intersects(pen)):
			return false
	for person in crowd.feet:
		var point := Vector2(person.x,person.z)
		if not crowd.pens.any(func(pen: Rect2): return pen.has_point(point)):
			return false
		if not is_equal_approx(person.y,slip.walk.ground(point)+0.015):
			return false
	return true


func walk_crane_route(walk: Node3D, points: PackedVector3Array, reverse := false) -> bool:
	var start := points.size()-1 if reverse else 0
	var end := -1 if reverse else points.size()
	for i in range(start,end,-1 if reverse else 1):
		var goal := points[i]
		var touched := walk_to(walk,Vector2(goal.x,goal.z))
		if not touched or absf(walk.feet.y-goal.y)>0.21:
			print("CRANE ROUTE: ",i," wanted ",goal," reached ",walk.feet)
			return false
	return true


func contour_liner_is_steel(trial: Node) -> bool:
	var material: StandardMaterial3D=trial.hull.material_override as StandardMaterial3D
	var prototype: StandardMaterial3D=trial.legacy_hull_skin as StandardMaterial3D
	return material!=null and prototype!=null and material!=prototype \
		and material.albedo_color.is_equal_approx(Color("#41464b")) \
		and prototype.albedo_color.r>0.5


func foundations_have_cast_concrete(slip: Node3D) -> bool:
	if slip.foundations.get_child_count()!=6:
		return false
	var cap: ShaderMaterial = slip.foundations.get_child(1).material_override as ShaderMaterial
	var wall: ShaderMaterial = slip.foundations.get_child(0).material_override as ShaderMaterial
	if not cap or not wall or cap==wall or cap.shader!=Slipway.YardConcrete or wall.shader!=Slipway.YardConcrete:
		return false
	for row in 3:
		if slip.foundations.get_child(row*2).material_override!=wall:
			return false
		if slip.foundations.get_child(row*2+1).material_override!=cap:
			return false
	return cap.get_shader_parameter("aggregate")>1.0 and wall.get_shader_parameter("aggregate")>1.0


func check(value: bool, label: String) -> void:
	print("SLIPWAY: ",label,": ",value)
	ok=ok and value


func settle() -> void:
	for i in 4:
		await get_tree().process_frame


func ticks(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func click(local: Vector2) -> void:
	for down in [true,false]:
		var event := InputEventMouseButton.new()
		event.button_index=MOUSE_BUTTON_LEFT
		event.position=view.global_position+local
		event.pressed=down
		get_viewport().push_input(event,true)


func orbit_drag(delta: Vector2) -> void:
	var start := get_viewport().get_visible_rect().size*Vector2(0.52,0.42)
	for down in [true,false]:
		var button := InputEventMouseButton.new()
		button.button_index=MOUSE_BUTTON_RIGHT
		button.position=start if down else start+delta
		button.pressed=down
		get_viewport().push_input(button,true)
		if down:
			var motion := InputEventMouseMotion.new()
			motion.button_mask=MOUSE_BUTTON_MASK_RIGHT
			motion.position=start+delta
			motion.relative=delta
			get_viewport().push_input(motion,true)


func key(trial: Node, code: Key) -> void:
	var event := InputEventKey.new()
	event.keycode=code
	event.physical_keycode=code
	event.pressed=true
	trial._unhandled_input(event)


func prepare_small() -> bool:
	if not editor.load_preset("Пустой стапель"):
		return false
	editor.start_blueprint.pressed.emit()
	view=editor._view
	await settle()
	var image := Image.create_empty(640,320,false,Image.FORMAT_RGB8)
	image.fill(Color.BEIGE)
	if image.save_png(PAPER)!=OK or not editor.underlay.import_file(PAPER):
		return false
	editor.underlay.locked.button_pressed=true
	editor.trace_toggle.button_pressed=true
	editor.set_snap(0.1)
	editor.trace_x.value=-8.0
	editor.trace_pitch.value=16.0
	await settle()
	for p in [Vector2(0,0),Vector2(1.1,0.2),Vector2(1.9,0.65),Vector2(2.35,1.3),Vector2(2.5,2.1),Vector2(2.4,3.0)]:
		click(view._to_screen(p))
	editor.trace_commit.pressed.emit()
	if editor.hull.frames.size()!=2:
		return false
	for i in 3:
		if not editor.add_frame():
			return false
	editor.plate_button.pressed.emit()
	if not editor.hull.get("lofted_shell",false):
		return false
	editor._set_mode(1)
	await settle()
	if not editor.profile_underlay.import_file(PAPER):
		return false
	editor.profile_underlay.locked.button_pressed=true
	return editor.save_to(SMALL)


func open_slipway():
	editor.find_child("ProjectMenu",true,false).get_popup().id_pressed.emit(4)
	if get_tree().current_scene==editor:
		printerr("SLIPWAY: ",editor._status.text)
		return null
	await get_tree().scene_changed
	return get_tree().current_scene


func clear_stock(stock: Node) -> bool:
	for prop in stock.prop_footprints:
		if not stock.pads.any(func(pad: Rect2): return pad.encloses(prop)):
			return false
		if stock.service_lanes.any(func(lane: Rect2): return lane.intersects(prop)):
			return false
	return true


func yard_details_clear(slip: Node3D, workshops: int) -> bool:
	var details: Node3D=slip.yard_detail
	var shore: Node3D=slip.riverbank
	if details.signs.size()!=2 or details.landing_drives.size()!=2:
		return false
	if shore.gate_stock.size()!=workshops*2 or shore.workshop_drives.size()!=workshops:
		return false
	for i in 2:
		var label: Label3D=details.signs[i]
		var sign_at: Vector3=details.sign_centers[i]
		if label.text!="СТАПЕЛЬ № %d" % (i+2) or sign_at.distance_to(slip.portal.stair_feet[i])>4.1:
			return false
		for corridor: Rect2 in slip.stock.service_lanes:
			if corridor.has_point(Vector2(sign_at.x,sign_at.z)) or corridor.intersects(details.landing_drives[i]):
				return false
	for pile: Rect2 in shore.gate_stock:
		for approach: Rect2 in shore.gate_lanes:
			if pile.intersects(approach):
				return false
		for corridor: Rect2 in slip.stock.service_lanes:
			if pile.intersects(corridor):
				return false
	return true


func vegetation_clear(slip: Node3D) -> bool:
	var bank_nodes: Array[Node3D]=slip.earth_banks
	var quay_nodes: Array[Node3D]=slip.riverbank.quay_plants
	if bank_nodes.size()!=2 or quay_nodes.size()!=2:
		return false
	var empty: Array[Rect2]=[]
	for region: Array[Rect2] in [slip.stock.service_lanes,slip.stock.pads,slip.yard_detail.landing_drives,
			slip.riverbank.workshop_drives,slip.riverbank.gate_stock]:
		empty.append_array(region)
	for group: Node3D in bank_nodes+quay_nodes:
		if group.patch_bounds.size()<2 or group.tuft_count<24 or group.get_child_count()!=1:
			return false
		for patch: Rect2 in group.patch_bounds:
			if empty.any(func(lane: Rect2): return patch.intersects(lane)):
				return false
	return true


func walk_to(walk: Node3D,target: Vector2) -> bool:
	var start: Vector3=walk.feet
	walk.advance(target-Vector2(start.x,start.z))
	return Vector2(walk.feet.x,walk.feet.z).distance_to(target)<0.10


func exercise() -> void:
	var tree := get_tree()
	tree.root.size=Vector2i(1600,900)
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	editor=tree.current_scene
	var prepared := await prepare_small()
	if not prepared:
		printerr("SLIPWAY: could not build the 16 m acceptance model: ",editor._status.text)
		tree.quit(1)
		return
	var small: String=editor.current_json()
	var small_reserve := Vector2.ZERO
	var path: String=editor.project_path
	var profile: Dictionary=editor.profile_underlay.snapshot()
	var body: Dictionary=editor.underlay.snapshot()
	var trial = await open_slipway()
	if not trial or not trial.slipway:
		printerr("SLIPWAY: no launch scene")
		tree.quit(1)
		return
	await ticks(8)
	var slip = trial.slipway
	check(TrialSession.blueprint==small and slip.phase==Slipway.Phase.READY,"16 m: same built hull on slipway, waiting for release")
	# Проверяем направление взгляда в базисе камеры до перетаскивания,
	# а не знак yaw: у разных камер разная параметризация сферы.
	var orbit = trial.get_node("Camera")
	var original_angles := Vector2(orbit.yaw,orbit.pitch)
	var basis_before: Basis = orbit.global_basis
	orbit_drag(Vector2(50,0))
	await settle()
	var right: float = (-orbit.global_basis.z).dot(basis_before.x)
	check(orbit.current and right>0.1 and is_equal_approx(orbit.pitch,original_angles.y),
		"drag right turns the outside view right")
	orbit.yaw=original_angles.x
	await settle()
	basis_before=orbit.global_basis
	orbit_drag(Vector2(0,40))
	await settle()
	var up: float = (-orbit.global_basis.z).dot(basis_before.y)
	check(up < -0.1 and is_equal_approx(orbit.yaw,original_angles.x),
		"drag down still turns the outside view down")
	orbit.pitch=original_angles.y
	await settle()

	check(trial.ship.tick()==0 and not trial.get_node("HUD").visible,"physical time frozen on the dry ramp")
	check(trial.hull.material_override is ShaderMaterial,"plated hull keeps its original steel shader")
	check(slip.bounds.size.x>15.9 and slip.bounds.size.x<16.1 and slip.standing_ways.get_child_count()>12,
		"actual shore and two wide wooden ways at the same scale")
	check(slip.heavy_crane==null,"small slip keeps its lower gantry without a giant crane")
	check(slip.portal.paired_spans==2 and slip.portal.stairs_count==2 and slip.portal.tower_count>=15 and
		slip.portal.member_count>200 and slip.portal.get_child_count()<=6,"two laced bays and stairs rendered in a few batches")
	check(spectators_stay_on_shore(slip),"16 m: bank spectators stand on land, outside both ways and access paths")
	var small_crowd: int=slip.spectators.feet.size()
	var resting_arm: Transform3D=slip.spectators.wave_transforms(0,slip.spectators.launch_progress)[0]
	slip.spectators.pose(0.55)
	check(not resting_arm.is_equal_approx(slip.spectators.wave_transforms(0,slip.spectators.launch_progress)[0]),
		"some spectators wave during the slide")
	slip.spectators.pose(0.0)
	check(foundations_have_cast_concrete(slip),"16 m: material covers all foundation faces and caps")
	small_reserve=slip.yard_reserve
	check(small_reserve.x>slip.bounds.size.x and small_reserve.y>slip.bounds.size.z,"small hull gets room to prepare around it")
	check(yard_details_clear(slip,4),"4 workshop gates and 2 stair signs on clear approaches")
	check(vegetation_clear(slip),"small yard: grass clusters stay off stock pads, cart approaches and slips")
	check(slip.stock.plate_stacks>=4 and slip.stock.beam_bundles==2 and slip.stock.trolley_count==2
		and clear_stock(slip.stock),"material stock sits on two pads outside both slips")
	check(slip.riverbank.arms.size()==2 and slip.riverbank.channel_gap>slip.bounds.size.z,
		"both banks extend the yard without blocking the launch channel")
	var river: Camera3D=trial.river_camera
	var world_before: Transform3D=trial.hull.global_transform
	slip.river_view.button_pressed=true
	check(river.current and not orbit.current and river.position.y<3.0 and
		world_before==trial.hull.global_transform and trial.ship.tick()==0,"low river shot does not move the hull or start the clock")
	var walk_button: Button=slip.controls.find_child("WalkYard",true,false)
	walk_button.pressed.emit()
	var land_walk: Node3D=slip.walk
	check(land_walk.active and land_walk.view.current and not slip.controls.visible and not trial.onboard.active,
		"yard button enters a separate first-person camera from the river view")
	var walked_from: Vector3=land_walk.feet
	Input.action_press("walk_forward")
	await ticks(55)
	Input.action_release("walk_forward")
	check(land_walk.feet.distance_to(walked_from)>0.9 and trial.ship.tick()==0 and world_before==trial.hull.global_transform,
		"actual WASD input walks uphill or downhill without changing hull or simulation time")
	key(trial,KEY_SPACE)
	await ticks(37)
	check(land_walk.air_height>0.60 and land_walk.view.global_position.y>land_walk.feet.y+2.10,
		"Space produces a visible jump without moving the ship")
	key(trial,KEY_SPACE)
	await ticks(95)
	check(is_zero_approx(land_walk.air_height) and is_zero_approx(land_walk.air_velocity),
		"cannot double-jump and lands on the same terrain")
	var normal_walk: Vector3=land_walk.feet
	Input.action_press("walk_sneak")
	Input.action_press("walk_forward")
	await ticks(54)
	Input.action_release("walk_forward")
	var crouch_walk: Vector3=land_walk.feet
	check(land_walk.sneak and crouch_walk.distance_to(normal_walk)<0.80 and crouch_walk.distance_to(normal_walk)>0.42
		and land_walk.view.global_position.y-land_walk.feet.y<1.46,
		"Ctrl slows walking and lowers the eye")
	Input.action_release("walk_sneak")
	await ticks(44)
	check(not land_walk.sneak and land_walk.view.global_position.y-land_walk.feet.y>1.55,
		"releasing Ctrl smoothly restores standing height")
	land_walk.feet=walked_from
	Input.action_press("walk_run")
	Input.action_press("walk_forward")
	await ticks(55)
	Input.action_release("walk_forward")
	Input.action_release("walk_run")
	check(land_walk.feet.distance_to(walked_from)>1.43*normal_walk.distance_to(walked_from) and not land_walk.sneak,
		"Shift runs visibly faster on the yard without crouching")
	var compact: Dictionary=slip.portal.stair_routes[0]
	var small_place: Vector3=land_walk.feet
	var small_stair := walk_to(land_walk,Vector2(compact.foot.x+2.0,small_place.z))
	small_stair=walk_to(land_walk,Vector2(compact.foot.x+2.0,compact.foot.z)) and small_stair
	small_stair=walk_to(land_walk,Vector2(compact.head.x,compact.head.z)) and small_stair
	check(small_stair and absf(land_walk.feet.y-compact.deck_y)<0.12,
		"small yard also has a reachable gantry landing")
	small_stair=walk_to(land_walk,Vector2(compact.foot.x+2.0,compact.foot.z))
	small_stair=walk_to(land_walk,Vector2(compact.foot.x+2.0,small_place.z)) and small_stair
	check(small_stair,"the small gantry stair is also walkable in reverse")
	var before_mouse: Vector3=land_walk.view.rotation
	var motion := InputEventMouseMotion.new()
	motion.screen_relative=Vector2(45,-25)
	trial._unhandled_input(motion)
	check(before_mouse.distance_to(land_walk.view.rotation)>0.08,"mouse changes first-person look")
	key(trial,KEY_ESCAPE)
	check(not land_walk.active and river.current and slip.controls.visible,
		"Escape leaves yard walk and restores river camera, not editor")
	slip.river_view.button_pressed=false
	check(orbit.current,"switch back to the orbit camera before release")
	var floors_sloped: bool=slip._grade(slip.coast_x+18.0)>slip._grade(slip.coast_x)+1.0
	check(slip.foundations.get_child_count()==6 and tower_footings_are_seated(slip) and floors_sloped,
		"tower foundations hold one horizontal datum above the sloped berth")
	var portal_at: Transform3D=slip.portal.global_transform
	var fixed: Transform3D=slip.standing_ways.get_child(0).global_transform
	var sled_from: Vector3=slip.cradle.global_position
	check(slip.keel_blocks.visible and slip.cradle.get_parent()==trial.hull,"temporary blocks, standing ways and sliding cradle are separate")
	var from: Transform3D = trial.hull.global_transform
	var rest: Transform3D = slip.rest_world
	check(from.origin.x-rest.origin.x>slip.bounds.size.x and from.origin.y>rest.origin.y,"hull starts up the slope inland")
	var dry: AABB = from*slip.bounds
	check(dry.position.y>0.0,"whole hull is out of the water before release")
	check(not slip.effects.slide_audio.playing and not slip.effects.foam.visible,
		"dry preview is quiet with no water effects")
	slip.start.pressed.emit()
	await tree.process_frame
	slip._process(slip.duration*0.12)
	check(slip.phase==Slipway.Phase.SLIDING and trial.hull.global_position.x<from.origin.x and trial.ship.tick()==0,"slides stern first without advancing physics")
	check(slip.effects.slide_audio.stream!=null and slip.effects.slide_audio.playing
		and slip.effects.contact_count==0 and not slip.effects.foam.visible,"wood sound during the dry part; no premature splash")
	check(not slip.keel_blocks.visible and fixed==slip.standing_ways.get_child(0).global_transform and
		slip.cradle.global_position.x<sled_from.x and slip.portal.global_transform==portal_at,
		"ways and dockside gantry stay ashore; only cradle goes down with the hull")
	key(trial,KEY_F11)
	await tree.scene_changed
	editor=tree.current_scene
	check(editor.current_json()==small and editor.project_path==path and editor.underlay.snapshot()==body and editor.profile_underlay.snapshot()==profile,
		"cancel mid-slide and recover both drawings, file path and exact design")
	trial=await open_slipway()
	if not trial or not trial.slipway:
		tree.quit(1)
		return
	slip=trial.slipway
	slip.start.pressed.emit()
	for i in 150:
		slip._process((slip.duration-0.01)/150.0)
	var fx: Node3D=slip.effects
	var contact: Vector3=fx.contact_point
	check(fx.contact_count==1 and fx.foam.visible and fx.spray.visible and fx.splash_audio.stream!=null
		and contact.x<=slip.coast_x+0.001 and is_zero_approx(contact.y),"small hull: one splash at the first contact with the water")
	var almost: Transform3D=trial.hull.global_transform
	check(almost.origin.distance_to(slip.rest_world.origin)<0.02 and almost.basis.is_equal_approx(slip.rest_world.basis),"cinematic approaches equilibrium pose before handoff")
	slip._process(0.02)
	check(slip.spectators.visible and slip.spectators.launch_progress==1.0 and resting_arm.is_equal_approx(slip.spectators.wave_transforms(0,slip.spectators.launch_progress)[0]),
		"crowd remains on the shore and waves settle after launch")
	check(slip.phase==Slipway.Phase.AFLOAT and trial.hull.transform==slip.rest_local and trial.get_node("HUD").visible,
		"exact handoff transform; regular trial controls restored")
	check(not fx.slide_audio.playing and fx.foam.visible and contact==fx.contact_point and fx.contact_count==1,
		"normal handoff leaves fixed foam and stops the wood sound")
	fx._process(fx.lifetime+0.1)
	check(not fx.foam.visible and not fx.spray.visible,"water effects fade out")
	await ticks(15)
	check(trial.ship.tick()>0 and JSON.parse_string(trial.ship.replay_verify()).ok and trial.hull.transform==slip.rest_local,
		"unchanged floating physics starts after release")
	key(trial,KEY_F11)
	await tree.scene_changed
	editor=tree.current_scene
	check(editor.current_json()==small and editor.project_path==path,"return afloat keeps the same project")
	check(editor.load_preset("Лайнер · 270 м"),"load independent 270 m model")
	var liner: String=editor.current_json()
	trial=await open_slipway()
	if not trial or not trial.slipway:
		tree.quit(1)
		return
	slip=trial.slipway
	check(contour_liner_is_steel(trial),"270 m contour liner uses dark bare steel on the ramp")
	check(slip.portal.crosswalk_count==6 and slip.portal.trolley_count==2
		and slip.portal.hoist_lowest_y>=slip.portal.y_top-8.0,
		"upper crosswalks and two high crane trolleys stay clear of the launch")
	check(slip.bounds.size.x>=269.0 and slip.travel_m>270.0 and TrialSession.blueprint==liner and
		trial.ocean.mesh.size.x>2.0*slip.travel_m,"liner: proportioned yard, travel and sea match the hull")
	check(slip.portal.tower_count==33 and slip.portal.bay_span>35.0 and slip.portal.paired_spans==2,
		"liner: three rows of eleven towers frame the two bays")
	check(slip.yard_reserve.x>=slip.bounds.size.x+8.0 and slip.yard_reserve.y>small_reserve.y
		and slip.yard_reserve.x>small_reserve.x and clear_stock(slip.stock),"liner automatically gets roomier yard without blocking either span")
	check(yard_details_clear(slip,8),"8 full-yard workshop drives and sheet piles leave both launch lanes clear")
	check(vegetation_clear(slip),"liner yard: grass clusters stay off stock pads, cart approaches and slips")
	check(slip.stock.plate_stacks>=18 and slip.stock.beam_bundles>=6 and slip.stock.trolley_count>=4
		and slip.stock.pads[0].size.x>=65.0,"liner yard has a full-length steel yard, not a few scattered props")
	check(slip.stock.timber_stacks>=4 and slip.stock.plate_types.size()==3 and slip.stock.profile_types.size()==3,
		"flat, thick and tapered sheets, I/channel/angle stock and stacked timber")
	slip.river_view.button_pressed=true
	var aim0: Vector3=trial.river_camera.global_basis.z
	var camera_at: Vector3=trial.river_camera.global_position
	check(slip.Stock.reserve(269.8,28.0)==slip.Stock.reserve(270.1,28.1),"nearby hull sizes occupy the same reserved size band")
	var dry_liner: AABB=trial.hull.global_transform*slip.bounds
	check(slip.portal.y_top>dry_liner.end.y and slip.portal.lower_girder_depth>=5.0,
		"deep overhead girder clears the full hull")
	check(spectators_stay_on_shore(slip) and slip.spectators.feet.size()>small_crowd,
		"270 m: larger groups without blocking either slip or the workshop road")
	check(foundations_have_cast_concrete(slip),"270 m: concrete does not revert to a flat material")
	check(tower_footings_are_seated(slip),"liner: 132 separate pedestals meet the steel and level concrete strips")
	check(not slip.has_node("RemovableScaffolding"),"shipbuilding scaffold is already cleared before launch preview")
	check(dry_liner.position.y>0.0 and trial.ship.tick()==0,"liner waits out of the water")
	key(trial,KEY_G)
	land_walk=slip.walk
	var route: Dictionary=slip.portal.stair_routes[0]
	var bottom: Vector3=route.foot
	var top: Vector3=route.head
	var far_z: float=land_walk.feet.z
	var access := walk_to(land_walk,Vector2(bottom.x+2.2,far_z))
	access=walk_to(land_walk,Vector2(bottom.x+2.2,bottom.z)) and access
	access=walk_to(land_walk,Vector2(top.x,top.z)) and access
	check(access and absf(land_walk.feet.y-route.deck_y)<0.16 and land_walk.feet.y>bottom.y+10.0,
		"climb the actual gantry stair to the upper landing")
	var rail: Rect2=route.catwalk
	var center_z := rail.get_center().y
	access=walk_to(land_walk,Vector2(top.x,center_z)) and access
	access=walk_to(land_walk,Vector2(top.x+2.3,center_z)) and access
	land_walk.advance(Vector2(0,8.0))
	check(access and rail.has_point(Vector2(land_walk.feet.x,land_walk.feet.z))
		and absf(land_walk.feet.y-route.deck_y)<0.08,
		"cross the landing, walk the upper gantry and do not pass its railing")
	var crane = slip.heavy_crane
	if crane==null:
		check(false,"large liner has the heavy crane")
	else:
		var glazing: Array[MeshInstance3D]=crane.front_windows
		check(glazing.size()==3 and glazing.all(func(pane): return pane.material_override.albedo_color.a<0.24)
			and crane.seaward.x < -0.99 and crane.hook_y>dry_liner.end.y,
			"sea-facing cabin has actual glazed openings and the raised hook clears the ship")
		walk_to(land_walk,Vector2(top.x+2.3,center_z))
		key(trial,KEY_E)
		check(slip.phase==Slipway.Phase.READY,"walk interaction away from the cabin does not launch")
		var reached := walk_crane_route(land_walk,crane.access_points)
		check(reached and land_walk.at_crane_station() and land_walk.view.current,
			"walk from the old gallery, climb, cross the guarded bridge and enter the cabin")
		if reached:
			land_walk.advance(Vector2(-4.0,0))
			check(crane.cabin_floor.has_point(Vector2(land_walk.feet.x,land_walk.feet.z))
				and land_walk.feet.x>crane.cabin_floor.position.x+0.20,
				"the seaward cabin window cannot be walked through")
		check(walk_crane_route(land_walk,crane.access_points,true),
			"return from the cabin to the original gallery without teleporting")
	access=walk_to(land_walk,Vector2(top.x,center_z))
	access=walk_to(land_walk,Vector2(top.x,top.z)) and access
	access=walk_to(land_walk,Vector2(bottom.x+2.2,bottom.z)) and access
	access=walk_to(land_walk,Vector2(bottom.x+2.2,far_z)) and access
	check(access and land_walk.feet.y<bottom.y+0.40 and trial.ship.tick()==0,
		"descend to the yard without changing the launch")
	var workshop: Vector3=slip.riverbank.gate_centers[0]
	var join: float= slip.coast_x+(workshop.y-0.30)/slip.SLOPE
	var land_to_quay := walk_to(land_walk,Vector2(join,land_walk.feet.z))
	land_to_quay=walk_to(land_walk,Vector2(join,workshop.z+12.6)) and land_to_quay
	land_to_quay=walk_to(land_walk,Vector2(workshop.x-4.2,workshop.z+12.6)) and land_to_quay
	land_to_quay=walk_to(land_walk,Vector2(workshop.x-4.2,workshop.z)) and land_to_quay
	check(land_to_quay and trial.ship.tick()==0,"walk continuously from the slipway to the workshop gate")
	land_walk.advance(Vector2(15.0,0))
	check(land_walk.feet.x<workshop.x-0.24 and land_walk.feet.x>workshop.x-1.0,
		"workshop wall stops the walker while the gate area is reachable")
	land_walk.advance(Vector2(-35.0,0))
	check(is_finite(land_walk.ground(Vector2(land_walk.feet.x,land_walk.feet.z))) and
		not is_finite(land_walk.ground(Vector2(land_walk.feet.x-0.8,land_walk.feet.z))),
		"walker stops on land at the quay edge")
	var saved_feet: Vector3=land_walk.feet
	key(trial,KEY_G)
	check(not land_walk.active and trial.river_camera.current,"G restores previous camera before launch")

	slip.start.pressed.emit()
	var hit_at := -1.0
	var max_wake := 0.0
	var dry_wake := 0.0
	for i in 180:
		var dt: float=(slip.duration-0.005)/180.0
		slip._process(dt)
		trial.wake.follow(trial.hull.global_transform,dt,true,slip.coast_x)
		if hit_at<0.0 and slip.effects.contact_count>0:
			hit_at=slip.elapsed
		dry_wake=maxf(dry_wake,trial.wake.strength if hit_at<0.0 else 0.0)
		max_wake=maxf(max_wake,trial.wake.strength)
	check(is_zero_approx(dry_wake) and max_wake>0.25 and trial.wake.heading.x<0.0,
		"wake starts in the water, grows during launch and follows stern-first travel")
	check(hit_at>0.0 and hit_at<slip.duration-0.2 and slip.effects.contact_count==1
		and slip.effects.contact_probe.x<slip.bounds.get_center().x,
		"liner: stern meets the water while still sliding and triggers only one splash")
	check(trial.hull.global_position.distance_to(slip.rest_world.origin)<0.02,"liner also reaches exact floating pose smoothly")
	trial._aim_river_camera()
	check(trial.river_camera.global_position==camera_at and trial.river_camera.global_basis.z.distance_to(aim0)>0.1,
		"low camera follows the launch by turning, not by riding with the ship")
	slip.skip.pressed.emit()
	check(not slip.effects.foam.visible and not slip.effects.spray.visible and not slip.effects.splash_audio.playing
		and not slip.effects.slide_audio.playing and is_zero_approx(trial.wake.strength),
		"skip clears launch sound and water effects immediately")
	check(trial.river_camera.current and trial.river_trial_view.visible,"low shot continues after handoff")
	check(contour_liner_is_steel(trial),"270 m liner keeps dark steel when it reaches water")
	trial.river_trial_view.button_pressed=false
	check(trial.get_node("Camera").current,"afloat button restores orbit")
	await ticks(8)
	check(trial.ship.tick()>0 and trial.hull.transform==slip.rest_local and not slip.cradle.visible,"skipping cinematically hands off to the same physics")
	trial.yard_trial_walk.pressed.emit()
	check(land_walk.active and land_walk.feet==saved_feet and land_walk.view.current and not trial.get_node("HUD").visible,
		"after launch the walking button resumes the same shore position")
	key(trial,KEY_ESCAPE)
	check(trial.get_node("HUD").visible and trial.get_node("Camera").current and not land_walk.active,
		"leaving shore walk restores the afloat HUD and orbit camera")
	key(trial,KEY_G)
	key(trial,KEY_F11)
	await tree.scene_changed
	editor=tree.current_scene
	editor.handoff_to_simulation()
	if tree.current_scene==editor:
		tree.quit(1)
		return
	await tree.scene_changed
	trial=tree.current_scene
	await ticks(8)
	check(not trial.slipway and not trial.river_camera and trial.ship.tick()>0 and TrialSession.blueprint==liner,
		"quick launch opens the sea without a river camera or slipway")
	check(contour_liner_is_steel(trial),"quick launch uses the same dark steel")
	key(trial,KEY_F11)
	await tree.scene_changed
	editor=tree.current_scene
	trial=await open_slipway()
	if not trial or not trial.slipway or not trial.slipway.heavy_crane:
		check(false,"reopen large slip for crane launch")
	else:
		slip=trial.slipway
		var second_crane = slip.heavy_crane
		key(trial,KEY_G)
		# В этой отдельной проверке управления начинаем в уже проверенной кабине.
		slip.walk.feet=second_crane.cabin_center
		await ticks(6)
		var walk_cam: Camera3D=slip.walk.view
		check(slip.walk.at_crane_station() and slip.walk._crane_hint.visible,"cabin shows its local launch command")
		key(trial,KEY_E)
		await ticks(6)
		check(slip.phase==Slipway.Phase.SLIDING and slip.walk.active and walk_cam.current
			and not slip.walk._crane_hint.visible and trial.ship.tick()==0,
			"E starts the actual launch without leaving the first-person cabin view")

	for file in [SMALL,PAPER]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(file))
	print("ACCEPTANCE SLIPWAY: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
