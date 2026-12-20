extends Node
## Optics check needs a real renderer; headless can only check the scene setup.
const Sea := preload("res://scripts/sea_optics.gd")
const LEGACY := preload("res://shaders/ocean.gdshader")
var lab = preload("res://scenes/wake_lab.tscn").instantiate()
var ok := true
var directory := OS.get_environment("OCEAN_OPTICS_FRAMES")

func _ready() -> void:
	run.call_deferred()

func check(good: bool, label: String) -> void:
	print("OPTICS ",label,": ",good)
	if not good:
		ok = false
		push_error(label)

func frame(label: String) -> Image:
	for i in 2:
		await RenderingServer.frame_post_draw
	var image_ := get_viewport().get_texture().get_image()
	if not directory.is_empty():
		check(image_.save_png(directory.path_join(label+".png"))==OK,"PNG "+label)
	return image_

func delta(a: Color, b: Color) -> float:
	return Vector3(a.r-b.r,a.g-b.g,a.b-b.b).length()

func center(a: Image) -> Color:
	var total := Color(0,0,0,0)
	var mid := a.get_size()/2
	for x in range(-9,10):
		for y in range(-9,10):
			total += a.get_pixel(mid.x+x,mid.y+y)
	return total / 361.0

func run() -> void:
	add_child(lab)
	lab.set_process(false)
	var ship = lab.ship
	lab.foam.set_pressed_no_signal(false)
	lab.mode.select(2)
	lab.speed.select(4)
	lab.depth.select(1)
	lab.restart()
	for node in lab.get_children():
		if node is CanvasLayer:
			node.hide()
	ship.advance_ticks(1200)
	lab.sync_view(0.0)
	check(lab.mat.shader == Sea.SURFACE and lab.seabed.visible and lab.seabed.position.y == -8.0,
		"renderer setup and eight-metre seabed")
	var floor_: MeshInstance3D = ship.find_child("Deck1",true,false)
	var floor_material := floor_.material_override as ShaderMaterial if floor_ else null
	check(floor_material != null and floor_material.get_shader_parameter("loft_frames") == 22,
		"hold floor uses the ship's shell to clip the exposed edge")
	var physical: String = ship.state_hash()
	var grid: PackedFloat32Array = ship.detail_heights()
	if DisplayServer.get_name() == "headless":
		get_tree().quit(0 if ok else 1)
		return

	var focus: Vector3 = ship.position + ship.transform.basis.x*40.0
	lab.camera.position = focus + 30.0*ship.transform.basis.z + 27.0*ship.transform.basis.x
	lab.camera.position.y = 2.8
	lab.camera.look_at(Vector3(focus.x,4.0,focus.z))
	var water: MeshInstance3D = lab.get_node("Ocean")
	var old: ShaderMaterial = lab.mat.duplicate()
	old.shader = LEGACY
	water.material_override = old
	await frame("01-before")
	water.material_override = lab.mat
	await frame("02-after")
	check(ship.state_hash() == physical and ship.detail_heights() == grid,"optics do not touch the state or wave samples")

	# Measure the amount of an opaque floor marker that comes through. Same
	# projection, unchanging optics, no changing sunset or ship pose.
	lab.camera.position = Vector3(15,9,83)
	lab.camera.look_at(Vector3(15,-2,83.5))
	var marker := Sea.flat_lab_bed(lab,Vector2(12,12))
	marker.position = Vector3(15.,-2.,83.5)
	var sand := StandardMaterial3D.new()
	sand.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	sand.albedo_color = Color("#ceb488")
	marker.material_override = sand
	lab.seabed.hide()
	marker.hide()
	var unmarked := center(await frame("03-no-bottom"))
	marker.show()
	var shallow := center(await frame("04-depth-2m"))
	marker.position.y = -31.0
	var deep := center(await frame("05-depth-31m"))
	print("OPTICS sample colors ",unmarked," ",shallow," ",deep)
	check(delta(shallow,unmarked)>0.11,"bottom visible through shallow water")
	check(delta(deep,unmarked)<0.40*delta(shallow,unmarked),"distance through water hides the same bottom")

	marker.hide()
	lab.camera.position = Vector3(-80,2.1,83)
	lab.camera.look_at(Vector3(118,0,83))
	var sky: ProceduralSkyMaterial = lab.get_node("WorldEnvironment").environment.sky.sky_material
	var low_a := center(await frame("06-day-grazing"))
	var old_sky_horizon := sky.sky_horizon_color
	sky.sky_horizon_color = Color("#8f8185")
	Sea.sync_sky(lab.mat,lab.get_node("WorldEnvironment").environment,0.70)
	var low_b := center(await frame("07-dusk-grazing"))
	check(delta(low_a,low_b)>0.06,"low viewing angle responds to the sky")
	sky.sky_horizon_color = old_sky_horizon
	print("OPTICS PASS=",ok)
	get_tree().quit(0 if ok else 1)
