extends RefCounted

const PATH := "user://player_appearance.cfg"
const KITS := [
	{"id":"shipwright","name":"Рабочий верфи","detail":"Синяя рабочая куртка, кепка и кожаные краги.",
		"coat":"#395972","pants":"#343a42","cap":"#263846","trim":"#b9a286","hands":"#8a6a4d","face":"#c89f80"},
	{"id":"riveter","name":"Клепальщик","detail":"Кожаный фартук, тёплая рубаха и плотные рукавицы.",
		"coat":"#96634b","pants":"#4e4438","cap":"#5d4034","trim":"#634230","hands":"#795844","face":"#b68667"},
	{"id":"mechanic","name":"Механик","detail":"Серо-зелёный комбинезон, нагрудный карман и тёмная кепка.",
		"coat":"#657966","pants":"#536857","cap":"#30443d","trim":"#a5a08a","hands":"#797765","face":"#d5a789"},
	{"id":"foreman","name":"Мастер верфи","detail":"Тёмная суконная куртка, фуражка и латунные пуговицы.",
		"coat":"#384351","pants":"#34343d","cap":"#28333d","trim":"#c9ac71","hands":"#55483d","face":"#c39470"},
	{"id":"gentleman","name":"Джентльмен","detail":"Котелок, угольное пальто, жилет и светлые манжеты.",
		"coat":"#383537","pants":"#403c3d","cap":"#292729","trim":"#e7ded0","hands":"#9d7057","face":"#b8856a"},
	{"id":"deck_sailor","name":"Палубный матрос","detail":"Форменная бескозырка, синий воротник и белая окантовка.",
		"coat":"#325375","pants":"#273a56","cap":"#ded9cd","trim":"#deded8","hands":"#c99b7d","face":"#c99b7d","stripes":1},
	{"id":"deck_officer","name":"Палубный офицер","detail":"Тёмный двубортный китель, фуражка и две золотые нашивки на рукаве.",
		"coat":"#242f44","pants":"#242c3d","cap":"#1d2636","trim":"#cda765","hands":"#bd8b69","face":"#bd8b69","stripes":2},
	{"id":"stoker","name":"Кочегар","detail":"Рубаха с закатанными рукавами, подтяжки и испачканные сажей руки.",
		"coat":"#835e52","pants":"#4d4942","cap":"#62594f","trim":"#a17e6b","hands":"#89644f","face":"#a4795b"}
]


static func current() -> int:
	var cfg := ConfigFile.new()
	if cfg.load(PATH)==OK:
		var id: String=str(cfg.get_value("player","appearance",KITS[0].id))
		for i in KITS.size():
			if KITS[i].id==id:
				return i
	return 0


static func save(index: int) -> bool:
	if index<0 or index>=KITS.size():
		return false
	var cfg := ConfigFile.new()
	cfg.set_value("player","appearance",KITS[index].id)
	return cfg.save(PATH)==OK


static func make_model(index: int) -> Node3D:
	var kit: Dictionary=KITS[clampi(index,0,KITS.size()-1)]
	var root := Node3D.new()
	root.name=kit.id
	var coat := _mat(kit.coat)
	var pants := _mat(kit.pants)
	var cap := _mat(kit.cap)
	var trim := _mat(kit.trim)
	var hand := _mat(kit.hands)
	var face := _mat(kit.face)
	var boot := _mat("#303034")
	var joint := _mat("#534438")
	var base_cuff := coat if kit.id=="deck_officer" else trim
	for side: float in [-1.0,1.0]:
		var x := side*0.131
		_shape(root,Vector3(x,0.102,0.065),Vector3(0.188,0.161,0.325),boot,true)
		_shape(root,Vector3(x,0.142,0.052),Vector3(0.18,0.125,0.286),joint,true)
		_shape(root,Vector3(x,0.485,-0.01),Vector3(0.183,0.719,0.211),pants,true,side*0.027)
		_shape(root,Vector3(side*0.296,1.148,0.010),Vector3(0.165,0.488,0.178),coat,true,side*0.125)
		_shape(root,Vector3(side*0.321,0.925,0.022),Vector3(0.143,0.079,0.156),base_cuff,true,side*0.125)
		_shape(root,Vector3(side*0.325,0.844,0.033),Vector3(0.139,0.143,0.134),hand,true,side*0.125)
		_shape(root,Vector3(side*0.128,1.59,0.004),Vector3(0.053,0.085,0.066),face,true)
	_shape(root,Vector3(0,0.850,-0.003),Vector3(0.410,0.205,0.268),pants,true)
	_shape(root,Vector3(0,1.115,0),Vector3(0.480,0.520,0.294),coat,true,0.0,0.85)
	_shape(root,Vector3(0,0.910,0.149),Vector3(0.391,0.054,0.025),joint)
	_shape(root,Vector3(0,0.910,0.171),Vector3(0.064,0.044,0.025),trim)
	_shape(root,Vector3(0,1.390,0),Vector3(0.150,0.112,0.156),face,true)
	_shape(root,Vector3(0,1.555,0.008),Vector3(0.250,0.295,0.258),face,true,0.0,1.08)
	_shape(root,Vector3(0,1.562,0.137),Vector3(0.055,0.071,0.045),face,true)
	for side: float in [-1.0,1.0]:
		_shape(root,Vector3(side*0.054,1.606,0.124),Vector3(0.031,0.014,0.022),boot,true)
	_shape(root,Vector3(0,1.512,0.137),Vector3(0.064,0.009,0.012),joint,true)
	match str(kit.id):
		"gentleman":
			_shape(root,Vector3(0,1.672,0),Vector3(0.377,0.031,0.397),cap,true)
			_shape(root,Vector3(0,1.753,0),Vector3(0.296,0.176,0.310),cap,true,0.0,0.83)
			_shape(root,Vector3(0,1.700,0),Vector3(0.301,0.032,0.319),boot,true)
		"deck_sailor":
			_shape(root,Vector3(0,1.720,0),Vector3(0.333,0.09,0.352),cap,true,0.0,0.92)
			_shape(root,Vector3(0,1.669,0),Vector3(0.303,0.044,0.313),boot,true)
			_shape(root,Vector3(0,1.665,0.160),Vector3(0.085,0.022,0.017),trim)
		"deck_officer":
			_shape(root,Vector3(0,1.731,-0.015),Vector3(0.334,0.143,0.337),cap,true,0.0,1.13)
			_shape(root,Vector3(0,1.669,0.138),Vector3(0.289,0.033,0.236),boot,true)
			_shape(root,Vector3(0,1.713,0.156),Vector3(0.065,0.037,0.018),trim,true)
		_:
			_shape(root,Vector3(0,1.703,-0.019),Vector3(0.300,0.132 if index!=3 else 0.175,0.301),cap,true)
			_shape(root,Vector3(0,1.663,0.120),Vector3(0.257,0.027,0.228),boot,true)
	if kit.id=="gentleman":
		_shape(root,Vector3(0,0.806,0.013),Vector3(0.463,0.202,0.295),coat,true)
		_shape(root,Vector3(0,1.175,0.149),Vector3(0.206,0.346,0.030),_mat("#62504a"))
		_shape(root,Vector3(0,1.310,0.169),Vector3(0.105,0.132,0.027),trim,true)
		_shape(root,Vector3(0,1.317,0.191),Vector3(0.091,0.033,0.019),boot)
		for side in [-1,1]:
			_shape(root,Vector3(side*0.136,1.214,0.161),Vector3(0.086,0.213,0.036),coat,true,side*0.25)
	elif kit.id=="deck_sailor":
		_shape(root,Vector3(0,1.265,-0.165),Vector3(0.343,0.223,0.039),pants)
		_shape(root,Vector3(0,1.165,-0.187),Vector3(0.294,0.016,0.013),trim)
		for side in [-1,1]:
			_shape(root,Vector3(side*0.094,1.278,0.156),Vector3(0.072,0.185,0.037),pants,false,side*0.65)
			_shape(root,Vector3(side*0.093,1.279,0.179),Vector3(0.016,0.148,0.013),trim,false,side*0.65)
		_shape(root,Vector3(0,1.179,0.168),Vector3(0.071,0.109,0.026),boot)
	elif kit.id=="deck_officer":
		for side in [-1,1]:
			for row in 4:
				_shape(root,Vector3(side*0.074,1.315-row*0.109,0.162),Vector3(0.027,0.027,0.016),trim,true)
			_shape(root,Vector3(side*0.30,0.981,0.034),Vector3(0.144,0.023,0.152),trim,true,side*0.125)
			_shape(root,Vector3(side*0.304,0.946,0.035),Vector3(0.143,0.021,0.152),trim,true,side*0.125)
	elif kit.id=="stoker":
		for side in [-1,1]:
			_shape(root,Vector3(side*0.132,1.126,0.146),Vector3(0.048,0.435,0.025),trim,false,side*0.08)
			_shape(root,Vector3(side*0.135,0.972,0.167),Vector3(0.056,0.043,0.014),joint)
		_shape(root,Vector3(0,1.207,0.151),Vector3(0.036,0.219,0.018),joint)
	elif index==1:
		_shape(root,Vector3(0,1.054,0.151),Vector3(0.236,0.437,0.025),trim)
		for side: float in [-1.0,1.0]:
			_shape(root,Vector3(side*0.093,1.296,0.126),Vector3(0.040,0.160,0.040),trim,false,side*0.27)
	elif index==2:
		_shape(root,Vector3(-0.102,1.203,0.153),Vector3(0.135,0.109,0.029),pants)
		_shape(root,Vector3(-0.102,1.251,0.17),Vector3(0.141,0.022,0.018),trim)
	else:
		for i in 4:
			_shape(root,Vector3(0,1.305-i*0.097,0.165),Vector3(0.025,0.025,0.020),trim,true)
		if index==3:
			_shape(root,Vector3(0,1.70,0.142),Vector3(0.041,0.044,0.012),trim,true)
	return root


static func _mat(color: String) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color=Color(color)
	material.roughness=0.88
	return material


static func _shape(root: Node3D, at: Vector3, size: Vector3, material: Material,
		rounded := false, roll := 0.0, taper := 1.0) -> void:
	var model := MeshInstance3D.new()
	if rounded:
		var form := CylinderMesh.new()
		form.radial_segments=10
		form.top_radius=0.5*taper
		form.bottom_radius=0.5
		form.height=1.0
		model.mesh=form
	else:
		model.mesh=BoxMesh.new()
	model.position=at
	model.scale=size
	model.rotation.z=roll
	model.material_override=material
	root.add_child(model)
