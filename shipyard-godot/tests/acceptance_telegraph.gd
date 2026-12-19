extends Node
var ok := true

func _ready() -> void:
	exercise.call_deferred()

func check(value: bool, label: String) -> void:
	print("TELEGRAPH: ",label,": ",value)
	ok=ok and value

func place(bench: Node, kind: String, at: Vector3i, left := false) -> void:
	var types: Dictionary=bench.get_script().get_script_constant_map().TYPES
	bench._select_type(types.keys().find(kind))
	if kind=="propeller":
		bench.drive_hand.set_pressed_no_signal(left)
	for i in 3:
		bench.origin[i].value=at[i]
	bench._position()

func heading(ship: Node3D) -> float:
	var bow:=ship.basis.x
	return rad_to_deg(atan2(-bow.z,bow.x))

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
	if props.size()!=2:
		tree.quit(1)
		return
	var id: int=props[1].id
	bench.choose(6)
	bench.ids=[id]
	bench._pick_properties(props[1])
	bench.drive_control.select(2)
	bench.apply_properties()
	check(bench._find(id).drive.get("channel","auto")=="center",
		"an installed prop can be assigned to a specific lever in the editor")
	check(editor.undo() and bench._find(id).drive.get("channel","auto")=="auto",
		"undo restores automatic assignment by position")
	editor.handoff_to_simulation()
	await tree.scene_changed
	var trial=tree.current_scene
	var ship=trial.ship
	if ship.can_process():
		trial._toggle_pause()
	var panel=trial.telegraph
	var at_start: String=ship.trial_save()
	var r: PackedFloat64Array=ship.telegraph_report()
	check(panel.visible and r.size()==13 and r[0]==0.0 and r[4]==1.0 and r[5]==0.0 and r[6]==1.0,
		"left/right connected shafts detected, center absent and common mode default")
	ship.set_controls(0.0,0.0)
	panel.split.button_pressed=true
	panel.to_starboard.pressed.emit()
	ship.advance_ticks(1600)
	r=ship.telegraph_report()
	var right:=heading(ship)
	var displacement: Vector3=ship.position
	check(r[0]==1.0 and r[1]==0.5 and r[2]==0.0 and r[3]==-1.0 and r[7]>0.0 and r[9]<0.0,
		"right preset physically applies ahead on port and astern on starboard")
	check(right>0.15 and ship.rudder_report()[0]==0.0,
		"separate thrust turns the ship to starboard with the rudder amidships")
	print("TELEGRAPH: right heading change ",right," deg; longitudinal displacement ",displacement.x," m")
	var saved: String=ship.trial_save()
	var current_hash: String=ship.state_hash()
	check(ship.load_trial(saved) and ship.state_hash()==current_hash and ship.telegraph_report()==r
		and JSON.parse_string(ship.replay_verify()).ok,"both orders and shaft RPS survive replay and reload")
	panel._refresh()
	check(panel.split.button_pressed and panel.ports[0].selected==5 and panel.ports[2].selected==0,
		"telegraph levers show restored orders")
	panel.find_child("StopAllShafts",true,false).pressed.emit()
	ship.advance_ticks(430)
	var stopped: PackedFloat64Array=ship.telegraph_report()
	check(stopped[1]==0.0 and stopped[3]==0.0 and absf(stopped[10])+absf(stopped[12])<0.01,
		"stop all clears orders and lets both shafts wind down")
	check(ship.load_trial(at_start),"rewind to same hull and pose")
	panel._refresh()
	panel.split.button_pressed=true
	panel.to_port.pressed.emit()
	ship.advance_ticks(1600)
	var left:=heading(ship)
	check(left<-0.15 and absf(left+right)<0.02,
		"opposite telegraph orders turn the same hull the other way")
	panel.split.button_pressed=false
	ship.set_controls(ship.trial_thrust_limit(),0.0)
	ship.advance_ticks(850)
	var common: PackedFloat64Array=ship.telegraph_report()
	check(common[0]==0.0 and common[10]>0.0 and common[12]>0.0,
		"disabling separate mode restores common W/S thrust")
	print("ACCEPTANCE TELEGRAPH: ","PASS" if ok else "FAIL")
	tree.quit(0 if ok else 1)
