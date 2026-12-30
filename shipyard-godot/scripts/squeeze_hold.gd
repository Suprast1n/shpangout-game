extends "res://scripts/brace_hold.gd"
## Камера в масштабе судна. Нулевая риска привязана к корпусу на Z = 0,90 м.
var opened := true

func build(trial,door_open: bool) -> void:
	opened = door_open
	_build(trial.ship,JSON.parse_string(trial.blueprint()))

func _enclose(stage: Node3D) -> void:
	_deck(stage,2.,.20)
	var steel := Color("445e65")
	var trim := Color("2c4046")
	_box(stage,Vector3(1.,3.04,0.),Vector3(2.,.08,6.),steel)
	_box(stage,Vector3(2.04,1.5,0.),Vector3(.08,3.,6.),steel)
	for side in [-1,1]:
		_box(stage,Vector3(1.,1.5,side*3.04),Vector3(2.,3.,.08),steel)
		_box(stage,Vector3(1.,1.5,side*1.8),Vector3(.024,3.,2.4),steel)
		_box(stage,Vector3(1.,1.3,side*.63),Vector3(.115,2.2,.06),trim)
		for j in 5:
			_box(stage,Vector3(1.,1.5,side*(.72+.48*j)),Vector3(.09,3.,.04),trim)
	_box(stage,Vector3(1.,2.7,0.),Vector3(.024,.60,1.2),steel)
	_box(stage,Vector3(1.,2.43,0.),Vector3(.115,.06,1.32),trim)
	if not opened:
		_box(stage,Vector3(1.,1.3,0.),Vector3(.04,2.2,1.2),Color("385158"))
		for j in 3:
			_box(stage,Vector3(.97,.62+.55*j,0.),Vector3(.04,.06,1.),trim)
	# Рейка рядом с листом. Расстояние между рисками 1 см.
	_box(stage,Vector3(.105,.95,-.16),Vector3(.012,.30,.080),Color("202e32"))
	for j in range(-9,20):
		var ink := Color("ffb454") if j==0 else Color("f5eecc")
		_box(stage,Vector3(.112,.90+.01*j,-.179),Vector3(.002,.0016,.035 if j%5==0 else .015),ink)
		if j%5==0:
			var number := Label3D.new()
			number.text = str(70+j)
			number.font_size = 48
			number.alpha_cut = Label3D.ALPHA_CUT_DISCARD
			number.pixel_size = .00032
			number.modulate = ink
			number.position = Vector3(.112,.90+.01*j,-.14)
			number.rotation.y = PI*.5
			stage.add_child(number)
	_box(stage,Vector3(.056,.817,-.16),Vector3(.092,.014,.032),trim)
	_box(stage,Vector3(.056,1.08,-.16),Vector3(.092,.014,.032),trim)
	_light(stage,Vector3(.64,1.85,.28),Color("ffe0bc"),.81,true)
	_light(stage,Vector3(.46,1.98,-1.6),Color("addcff"),.91,false)
	_light(stage,Vector3(1.45,1.96,.28),Color("9fd5ff"),.86,false)

func angle(low: bool) -> void:
	camera.fov = 47. if low else 65.
	camera.position = Vector3(.44,.972,-.035) if low else Vector3(.51,1.33,1.34)
	camera.look_at(Vector3(.08,.917,-.19) if low else Vector3(.56,1.04,-.24))
