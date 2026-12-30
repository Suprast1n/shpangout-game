extends "res://scripts/brace_hold.gd"
## Один и тот же лист с двух сторон. Ось Y корпуса направлена вдоль −Z Godot.

func build(trial,_thin: bool) -> void:
	_build(trial.ship,JSON.parse_string(trial.drawing()))

func _enclose(stage: Node3D) -> void:
	_deck(stage,6.,.2,-3.)
	var steel := Color("45565b")
	var edge := Color("303e47")
	_box(stage,Vector3(0.,3.04,0.),Vector3(6.,.08,6.),steel)
	for side in [-1,1]:
		_box(stage,Vector3(3.04*side,1.5,0.),Vector3(.08,3.,6.),steel)
		_box(stage,Vector3(0.,1.5,3.04*side),Vector3(6.,3.,.08),steel)
		for j in 9:
			_box(stage,Vector3((j-4)*.60,2.93,1.5*side),Vector3(.09,.14,3.),edge)
		_light(stage,Vector3(.71,2.4,1.3*side),Color("ffe0b6"),2.4,true)
		_light(stage,Vector3(-1.68,1.8,1.6*side),Color("a7dbff"),1.42,false)
	_light(stage,Vector3(-.72,.87,-.47),Color("ffdaa1"),.32,false)

func angle(receiver: bool) -> void:
	camera.fov = 57.
	if receiver:
		camera.position = Vector3(1.34,.73,-1.62)
		camera.look_at(Vector3(-.14,.36,0.))
	else:
		camera.position = Vector3(-1.85,2.29,2.28)
		camera.look_at(Vector3(.24,1.55,.18))
