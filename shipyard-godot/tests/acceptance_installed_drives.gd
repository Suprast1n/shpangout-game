extends Node
const Grid := preload("res://scripts/bench/chunks.gd")
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("DRIVES: ",label,": ",value)
	ok=ok and value

func place(bench: Node, kind: String, at: Vector3i, left := false) -> void:
	var types: Dictionary=bench.get_script().get_script_constant_map().TYPES
	bench._select_type(types.keys().find(kind))
	if kind=="propeller":
		bench.drive_hand.set_pressed_no_signal(left)
	for i in 3:
		bench.origin[i].value=at[i]
	bench._position()

func exercise() -> void:
	var tree:=get_tree()
	tree.current_scene=null
	tree.change_scene_to_file("res://scenes/editor.tscn")
	await tree.scene_changed
	var editor=tree.current_scene
	if not editor.load_preset("Баржа"):
		tree.quit(1)
		return
	var bench=editor.bench
	place(bench,"propeller",Vector3i(-1120,-250,25))
	place(bench,"propeller",Vector3i(-1120,150,25),true)
	place(bench,"shaft",Vector3i(-1069,-212,63))
	place(bench,"shaft",Vector3i(-1069,188,63))
	var props: Array=bench.data.blocks.filter(func(b):return b.kind=="propeller")
	var shafts: Array=bench.data.blocks.filter(func(b):return b.kind=="shaft")
	check(props.size()==2 and shafts.size()==2,"place real screws and shafts via the editor controls")
	if props.size()!=2 or shafts.size()!=2:
		tree.quit(1)
		return
	var id: int=props[0].id
	var second_id: int=props[1].id
	check(bench.stage.model.drives.size()==4 and
		bench.stage.model.drives[id].part.mesh.get_surface_count()==2,
		"editor displays closed blades and shaft meshes")
	bench.choose(6)
	bench.ids=[id]
	bench._pick_properties(props[0])
	bench.drive_blades.value=5
	bench.drive_pitch.value=102
	bench.apply_properties()
	check(bench._find(id).drive.pitch_cm==102 and bench._find(id).drive.blades==5,
		"pitch and number of blades can be edited in place")
	var after_edit: String=editor.current_json()
	check(editor.undo() and bench._find(id).drive.blades==4 and editor.redo()
		and editor.current_json()==after_edit,"drive edits are normal undoable design operations")
	var shaft_id: int=shafts[0].id
	bench.ids=[shaft_id]
	bench._pick_properties(bench._find(shaft_id))
	bench.drive_length.value=165
	bench.apply_properties()
	check(bench._find(shaft_id).size[0]==165 and bench._find(shaft_id).drive.diameter_cm==24,
		"shaft length and diameter are properties of the actual part")
	var twin: String=editor.current_json()
	# Move the second shaft off axis; it stays installed, but this prop
	# must no longer receive power. There is no hidden test propeller.
	bench.ids=[shafts[1].id]
	bench._pick_properties(bench._find(shafts[1].id))
	bench.origin[1].value+=60
	bench.drive_tilt.value=12
	bench._position()
	var project: String=editor.current_json()
	check(editor.ship.design_shaft(project,id)==shaft_id and editor.ship.design_shaft(project,second_id)==-1,
		"moving a shaft off axis disconnects the corresponding screw")
	check(editor.load_json(project) and editor.current_json()==project
		and editor.bench._find(second_id).drive.left_hand
		and editor.bench._find(shafts[1].id).drive.tilt_deg==12,
		"project reopens all geometry, settings and rotation hand")
	editor.handoff_to_simulation()
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var drives: PackedFloat64Array=ship.installed_drive_report()
	check(drives.size()==10 and drives[1]==shaft_id and drives[6]==-1
		and trial.blocks.drives.size()==4,"trial uses design drives instead of the default screw")
	ship.set_controls(ship.trial_thrust_limit(),0.0)
	ship.advance_ticks(1000)
	drives=ship.installed_drive_report()
	check(drives[2]>10.0 and drives[3]>200.0 and drives[7]==0.0 and drives[8]==0.0,
		"only the installed aligned shaft transmits temporary test power")
	var state: Dictionary=JSON.parse_string(ship.state_report())
	check(float(state.quaternion_xyzw[2])>0.0,"off-center working screw yaws the hull toward the other side")
	var saved: String=ship.trial_save()
	var hash: String=ship.state_hash()
	check(ship.load_trial(saved) and ship.state_hash()==hash and ship.installed_drive_report()==drives
		and JSON.parse_string(ship.replay_verify()).ok,"shaft connection and RPM restore deterministically")
	var pair: Node=ClassDB.instantiate("ShipSim")
	add_child(pair)
	pair.process_mode=Node.PROCESS_MODE_DISABLED
	if pair.load_trial_design(twin):
		pair.set_controls(pair.trial_thrust_limit(),0.0)
		pair.advance_ticks(600)
		var total: PackedFloat64Array=pair.installed_drive_report()
		check(total.size()==10 and total[3]>0.0 and total[8]>0.0
			and total[2]*total[7]<0.0,"both connected screws push forward with opposite rotation")
	else:
		check(false,"twin-drive blueprint launches")
	print("ACCEPTANCE INSTALLED DRIVES: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
