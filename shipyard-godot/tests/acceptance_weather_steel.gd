extends Node
## A real editor hull and a flat panel for pixel checks of plate seams/rivets.
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("WEATHER STEEL: ",label,": ",value)
	ok=ok and value

func frame() -> Image:
	await get_tree().process_frame
	await RenderingServer.frame_post_draw
	return get_viewport().get_texture().get_image()

func sample(im: Image, camera: Camera3D, at: Vector3) -> Color:
	var p:=Vector2i(camera.unproject_position(at).round())
	p.x=clampi(p.x,0,im.get_width()-1)
	p.y=clampi(p.y,0,im.get_height()-1)
	return im.get_pixelv(p)

func difference(a: Color, b: Color) -> float:
	return Vector3(a.r-b.r,a.g-b.g,a.b-b.b).length()

func plate(look: Material) -> MeshInstance3D:
	var mesh:=ArrayMesh.new()
	var attrs:= []
	attrs.resize(Mesh.ARRAY_MAX)
	attrs[Mesh.ARRAY_VERTEX]=PackedVector3Array([
		Vector3(-6,0.68,0),Vector3(6,0.68,0),Vector3(6,3.8,0),Vector3(-6,3.8,0)])
	attrs[Mesh.ARRAY_NORMAL]=PackedVector3Array([Vector3.BACK,Vector3.BACK,Vector3.BACK,Vector3.BACK])
	attrs[Mesh.ARRAY_TEX_UV]=PackedVector2Array([Vector2.ZERO,Vector2.ZERO,Vector2.ZERO,Vector2.ZERO])
	attrs[Mesh.ARRAY_INDEX]=PackedInt32Array([0,2,1,0,3,2])
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES,attrs)
	var slab:=MeshInstance3D.new()
	slab.mesh=mesh
	slab.material_override=look
	return slab

func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Учебный лайнер с чертежом"):
		tree.quit(1)
		return
	editor.handoff_to_simulation()
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var key: DirectionalLight3D=trial.get_node("Sun")
	var sky: Environment=trial.get_node("WorldEnvironment").environment
	var steel: ShaderMaterial=trial.skin_steel
	if steel==null:
		check(false,"the editor liner has no steel shell")
		tree.quit(1)
		return
	var initial_energy:=key.light_energy
	var initial_fill:=sky.ambient_light_energy
	var initial_shadow:=key.shadow_opacity
	var before: String=ship.state_hash()
	var camera: Camera3D=trial.get_node("Camera")
	camera.set_process(false)
	var aabb: AABB=trial.hull.get_aabb()
	var mid: Vector3=trial.hull.to_global(aabb.get_center())
	var look:=Vector3(mid.x+3.0,2.1,mid.z+aabb.size.z*0.49)
	trial.get_node("HUD").hide()
	camera.global_position=look+Vector3(11.0,2.0,8.0)
	camera.look_at(look)
	var real_renderer:=DisplayServer.get_name()!="headless"
	var clear_frame: Image
	if real_renderer:
		clear_frame=await frame()
	check(ship.set_directed_spectrum("jonswap",24.0,125000.0,613,180.0),"switch the live trial to a storm")
	var weather_state: String=ship.state_hash()
	trial._sync_ocean()
	check(trial.trial_lighting.amount>0.85 and key.light_energy<initial_energy
		and key.shadow_opacity<initial_shadow and trial.trial_lighting.environment.ambient_light_energy>initial_fill,
		"overcast lowers hard light and raises diffuse fill")
	check(float(steel.get_shader_parameter("weather_wetness"))>0.85 and ship.state_hash()==weather_state,
		"steel gets a wet film while the weather grade leaves the simulation unchanged")
	if real_renderer:
		var overcast_frame:=await frame()
		check(difference(sample(clear_frame,camera,look),sample(overcast_frame,camera,look))>0.012,
			"the actual liner receives different lighting in the rendered view")
		var specimen:=plate(steel)
		trial.add_child(specimen)
		trial.hull.hide()
		trial.ocean.hide()
		camera.global_position=Vector3(0,1.66,3.8)
		camera.look_at(Vector3(0,1.66,0))
		var near:=await frame()
		var dome:=difference(sample(near,camera,Vector3(0.975,1.702,0)),
			sample(near,camera,Vector3(1.05,1.702,0)))
		camera.global_position=Vector3(0,1.2,21.0)
		camera.look_at(Vector3(0,1.2,0))
		var far_view:=await frame()
		var seam:=difference(sample(far_view,camera,Vector3(0,1.0,0)),
			sample(far_view,camera,Vector3(0.14,1.0,0)))
		print("WEATHER STEEL: render contrast near rivet %.4f, middle-distance seam %.4f" % [dome,seam])
		check(dome>0.018 and seam>0.014,"individual rivet near camera and plate boundary farther away remain visible")
		specimen.queue_free()
	ship.clear_wave_field()
	ship.set_calm()
	trial._sync_ocean()
	check(is_equal_approx(key.light_energy,initial_energy) and trial.get_node("WorldEnvironment").environment==sky
		and is_zero_approx(float(steel.get_shader_parameter("weather_wetness"))) and ship.state_hash()==before,
		"calm restores daylight and does not change the hull")
	print("ACCEPTANCE WEATHER STEEL: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
