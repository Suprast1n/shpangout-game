extends Node
## Следуем за настоящими коллизиями: верхний настил выше профилированного,
## а декор над одним из мест не даёт высадиться под ним.
const Walk := preload("res://scripts/onboard_walk.gd")


func _ready() -> void:
	exercise.call_deferred()


func _ticks(count: int) -> void:
	for i in count:
		await get_tree().physics_frame


func exercise() -> void:
	var vessel:=Node3D.new()
	add_child(vessel)
	vessel.position=Vector3(24.0,12.0,17.0)
	vessel.rotation_degrees=Vector3(0.0,33.0,7.0)
	var camera:=Camera3D.new()
	add_child(camera)
	camera.make_current()
	var walk:=Walk.new()
	vessel.add_child(walk)
	var lower:=BoxMesh.new()
	lower.size=Vector3(26.0,0.12,12.0)
	walk.setup(vessel,camera,Node3D.new(),[
		{"id":1,"kind":"block","at":[-1200,-560,249],"size":[2400,1120,11]},
		{"id":2,"kind":"decor","at":[-165,-245,530],"size":[330,490,20]},
	],null,[{"x":[-13.0,13.0],"width":12.0,"edge_z":[0.06,0.06,0.06],"camber":0.0}],[lower])
	walk.request_start()
	await _ticks(28)
	var landed:=walk.active and walk.view.current and walk.actor.is_on_floor()
	var upper_y:=walk.actor.position.y
	var upper_x:=walk.actor.position.x
	Input.action_press("walk_forward")
	await _ticks(18)
	Input.action_release("walk_forward")
	var can_walk:=walk.actor.position.distance_to(Vector3(upper_x,upper_y,0.0))>0.3
	var above:=landed and absf(upper_y-2.60)<0.12 and absf(upper_x)>1.65 and can_walk
	print("BOARDING upper outside obstacle: ",above," · pos ",upper_x," / ",upper_y)
	walk.stop()
	walk.preferred_deck=0
	walk.request_start()
	await _ticks(28)
	var explicit:=walk.active and walk.actor.is_on_floor() and absf(walk.actor.position.y-0.06)<0.10
	print("BOARDING selected low deck remains intentional: ",explicit)
	walk.stop()
	walk.drawing.free()
	get_tree().quit(0 if above and explicit else 1)
