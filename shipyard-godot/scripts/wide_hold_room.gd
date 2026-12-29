extends Node3D
## Поперечный разрез. X направлен к камере, правый борт справа на экране.
const STEEL := Color("344653")
const IRON := Color("1d2b37")
const TRIM := Color("ad7944")
const CHALK := Color("f1e6c6")
const BACK := Color("58666b")
const Trial := preload("res://scripts/wide_hold_trial.gd")
var ports := Node3D.new()
var upper := Node3D.new()
var shutters := Node3D.new()
var side_panel := Node3D.new()
var frame := Node3D.new()
var cover := Node3D.new()
var divisions := Node3D.new()
var lid := Node3D.new()

func plate(pos: Vector3, size: Vector3, tint: Color, base: Node3D = self, glow := 0.) -> void:
	var piece := MeshInstance3D.new()
	var shape := BoxMesh.new()
	shape.size = size
	piece.mesh = shape
	piece.position = pos
	var mat := StandardMaterial3D.new()
	mat.albedo_color = tint
	mat.metallic = 0.26
	mat.roughness = 0.49
	if glow > 0.:
		mat.emission_enabled = true
		mat.emission = tint
		mat.emission_energy_multiplier = glow
	piece.material_override = mat
	base.add_child(piece)

func pipe(pos: Vector3, radius: float, length: float, tint: Color, side := false) -> void:
	var piece := MeshInstance3D.new()
	var tube := CylinderMesh.new()
	tube.top_radius = radius
	tube.bottom_radius = radius
	tube.height = length
	tube.radial_segments = 16
	piece.mesh = tube
	piece.position = pos
	if side:
		piece.rotation.x = PI / 2.
	var mat := StandardMaterial3D.new()
	mat.albedo_color = tint
	mat.metallic = 0.58
	mat.roughness = 0.38
	piece.material_override = mat
	add_child(piece)

func stencil(txt: String, at: Vector3, scale_m: float) -> void:
	var signboard := Label3D.new()
	signboard.text = txt
	signboard.rotation.y = PI / 2.
	signboard.position = at
	signboard.font_size = 56
	signboard.pixel_size = scale_m/56.
	signboard.modulate = CHALK
	signboard.outline_size = 0
	add_child(signboard)

func lamp(z: float, tint: Color) -> void:
	plate(Vector3(-0.88,2.77,z), Vector3(0.35,0.12,0.78),IRON)
	plate(Vector3(-0.88,2.68,z), Vector3(0.29,0.07,0.67),tint,self,3.8)
	for s in [-1,1]:
		plate(Vector3(-0.88,2.635,z+s*0.215), Vector3(0.31,0.022,0.026),TRIM)
	var light := OmniLight3D.new()
	light.position = Vector3(-0.88,2.47,z)
	light.light_color = tint
	light.omni_range = 4.1
	light.light_energy = 2.
	add_child(light)

func _ready() -> void:
	add_child(divisions)
	add_child(lid)
	add_child(ports)
	ports.add_child(upper)
	ports.add_child(shutters)
	add_child(side_panel)
	add_child(frame)
	frame.add_child(cover)
	_side_window()
	plate(Vector3(0,-0.06,0), Vector3(4.14,0.12,6.18), STEEL)
	plate(Vector3(-2.04,1.5,0), Vector3(0.08,3,6.1), BACK)
	plate(Vector3(-1.9,1.08,0), Vector3(0.15,0.07,6.0), IRON)
	plate(Vector3(-1.9,1.12,0), Vector3(0.16,0.012,6.0), TRIM)
	plate(Vector3(-1.965,0.4,0), Vector3(0.07,0.014,6.0), CHALK)
	plate(Vector3(-1.96,2.94,0), Vector3(0.2,0.12,6.), STEEL)
	for j in range(-3,4):
		var z := j*0.8
		plate(Vector3(-1.95,1.5,z), Vector3(0.11,3.,0.055), STEEL)
		plate(Vector3(-1.89,1.5,z), Vector3(0.025,3.,0.115), IRON)
		for y in range(1,11):
			plate(Vector3(-1.871,y*0.27,z),Vector3(0.014,0.026,0.026),BACK)
		plate(Vector3(0,0.001,z), Vector3(4.,0.002,0.008), IRON)
	for s in [-1,1]:
		plate(Vector3(0.,1.5,s*3.045),Vector3(4.1,3.,0.09),STEEL,side_panel if s>0 else self)
		_wall_ports(s*1.)
		plate(Vector3(0.,1.5,s*1.),Vector3(4.,3.,0.036),STEEL,divisions)
		plate(Vector3(2.,1.5,s*1.),Vector3(0.04,3.,0.048),TRIM,divisions)
		plate(Vector3(2.06,1.5,s*3.04),Vector3(0.06,3.1,0.14),IRON)
		# Рейка через 10 см. Золотая отметка соответствует исходным 40 см.
		plate(Vector3(2.099,0.87,s*3.04),Vector3(0.01,1.74,0.135),Color("0d1923"))
		for j in range(1,18):
			var length := 0.12 if j%5==0 or j==4 else 0.061
			plate(Vector3(2.109,j*0.1,s*(2.98+length/2)),Vector3(0.012,0.017,length),Color("ffb64f") if j==4 else CHALK,self,0.45)
		pipe(Vector3(-1.78,1.4,s*2.7),0.065,2.8,TRIM)
		for h in [0.2,0.98,1.96,2.62]:
			pipe(Vector3(-1.78,h,s*2.7),0.091,0.069,IRON)
		lamp(s*2.06,Color("ffd19a"))
		stencil("ЛБ" if s>0 else "ПБ",Vector3(-1.94,1.63,s*2.0),0.28)
	pipe(Vector3(-1.79,2.41,0),0.07,5.46,TRIM,true)
	for j in range(-3,4):
		pipe(Vector3(-1.79,2.41,j*0.8),0.094,0.067,IRON,true)
	lamp(0.,Color("badeff"))
	plate(Vector3(0,0.422,0),Vector3(4.,0.044,6.),STEEL,lid)
	for z in [-2.,0.,2.]:
		plate(Vector3(0,0.46,z),Vector3(4.,0.032,0.08),TRIM,lid)

func _wall_ports(z: float) -> void:
	var top := Trial.SILL+Trial.HOLE_H
	var mid := Trial.SILL+Trial.HOLE_H*0.5
	var last := -Trial.LENGTH/2.
	plate(Vector3(0,Trial.SILL/2.,z),Vector3(Trial.LENGTH,Trial.SILL,0.036),STEEL,ports)
	for x in Trial.HOLE_X:
		var low: float = x-Trial.HOLE_W/2.
		plate(Vector3((last+low)/2.,mid,z),Vector3(low-last,Trial.HOLE_H,0.036),STEEL,ports)
		last = x+Trial.HOLE_W/2.
		plate(Vector3(x,mid,z),Vector3(Trial.HOLE_W,Trial.HOLE_H,0.055),Color("b45631"),shutters)
		for s in [-1,1]:
			plate(Vector3(x+s*(Trial.HOLE_W+0.02)/2.,mid,z),Vector3(0.02,Trial.HOLE_H,0.068),TRIM,ports)
			plate(Vector3(x,mid+s*(Trial.HOLE_H+0.02)/2.,z),Vector3(Trial.HOLE_W+0.04,0.02,0.068),TRIM,ports)
	var hi := Trial.LENGTH/2.
	plate(Vector3((hi+last)/2.,mid,z),Vector3(hi-last,Trial.HOLE_H,0.036),STEEL,ports)
	# Узкая кромка листа не закрывает тонкий перелив при напоре в несколько миллиметров.
	plate(Vector3(0,(Trial.RIM+top)/2.,z),Vector3(Trial.LENGTH,Trial.RIM-top,0.012),STEEL,ports)
	plate(Vector3(0,Trial.RIM-0.006,z),Vector3(Trial.LENGTH,0.012,0.016),TRIM,ports)
	plate(Vector3(2.,Trial.RIM/2.,z),Vector3(0.04,Trial.RIM,0.048),TRIM,ports)
	var h := 3.-Trial.RIM
	plate(Vector3(0,3.-h/2.,z),Vector3(Trial.LENGTH,h,0.036),STEEL,upper)
	plate(Vector3(2.,3.-h/2.,z),Vector3(0.04,h,0.048),TRIM,upper)

func _side_window() -> void:
	# Подволок на 3 м ограничивает воду и при полном перевороте баржи.
	plate(Vector3(0,3.05,0),Vector3(4.14,0.10,6.18),STEEL,frame)
	plate(Vector3(2.08,3.05,0),Vector3(0.03,0.045,6.18),TRIM,frame)
	var z := 3.045
	var y := Trial.WINDOW_Z
	var w := Trial.WINDOW_W
	var h := Trial.WINDOW_H
	var bottom := y-h/2.
	var top := y+h/2.
	plate(Vector3(0,bottom/2.,z),Vector3(4.1,bottom,0.09),STEEL,frame)
	plate(Vector3(0,(3.+top)/2.,z),Vector3(4.1,3.-top,0.09),STEEL,frame)
	for side in [-1,1]:
		plate(Vector3(side*(4.1+w)/4.,y,z),Vector3((4.1-w)/2.,h,0.09),STEEL,frame)
		plate(Vector3(side*(w+0.04)/2.,y,3.),Vector3(0.04,h,0.08),TRIM,frame)
		plate(Vector3(0,y+side*(h+0.04)/2.,3.),Vector3(w+0.08,0.04,0.08),TRIM,frame)
	plate(Vector3(0,y,z),Vector3(w,h,0.06),IRON,cover)
	plate(Vector3(0,y,3.),Vector3(w*0.55,0.04,0.08),TRIM,cover)

func configure(layout: int) -> void:
	divisions.visible = layout==Trial.Layout.DIVIDED
	lid.visible = layout==Trial.Layout.FULL
	ports.visible = Trial.has_ports(layout)
	upper.visible = layout!=Trial.Layout.LOW
	side_panel.visible = layout!=Trial.Layout.ACCIDENT
	frame.visible = not side_panel.visible
