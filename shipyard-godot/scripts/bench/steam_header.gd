extends "res://scripts/bench/machine_mesh.gd"
## Поперечный коллектор у цилиндра высокого давления. Шкала 0–16 бар.
var needle:=Node3D.new()
var wheel:=Node3D.new()
var stem:=Vector3.ZERO
var unit:=1.

func build(dim:Vector3):
	unit=minf(dim.x/4.2,minf(dim.y/1.8,dim.z/3.2))
	var u:=unit
	var half:=Vector3.BACK*0.32*dim.y
	var out:=Vector3.RIGHT*dim.x*0.14
	_tube(self,-half,half,0.104*u,IRON,32)
	_tube(self,Vector3.ZERO,out,0.076*u,COPPER,24)
	for side in [-1.,1.]:
		for t in [0.26,0.89,1.]:
			var p:Vector3=half*side*t
			_tube(self,p-0.017*u*Vector3.BACK,p+0.017*u*Vector3.BACK,0.13*u,BRASS,24)
	# Главный клапан располагается за тройником, перед цилиндром.
	stem=out*0.34
	_tube(self,stem-Vector3.RIGHT*0.093*u,stem+Vector3.RIGHT*0.093*u,0.11*u,BRASS,24)
	_tube(self,stem,stem+Vector3.UP*0.16*u,0.058*u,IRON)
	_tube(self,stem,stem+Vector3.UP*0.26*u,0.018*u,STEEL)
	add_child(wheel)
	var rim:=TorusMesh.new()
	rim.inner_radius=0.132*u
	rim.outer_radius=0.16*u
	_add(wheel,rim,Vector3.ZERO,Basis.IDENTITY,Color("d83c23"))
	for i in 3:
		var spoke:=Vector3.RIGHT.rotated(Vector3.UP,i*PI/3.)*0.143*u
		_tube(wheel,-spoke,spoke,0.008*u,RED,8)
	_tube(wheel,Vector3.DOWN*0.02*u,Vector3.UP*0.02*u,0.027*u,BRASS,8)
	# Манометр подключён со стороны котлов и остаётся под давлением при остановке.
	var tap:=half*0.55
	var face:=tap+Vector3(-0.066,0.294,0.)*u
	_tube(self,tap,tap+Vector3.UP*0.23*u,0.022*u,BRASS)
	_tube(self,face+Vector3.RIGHT*0.113*u,face,0.143*u,BRASS,48)
	_tube(self,face,face+Vector3.LEFT*0.004*u,0.129*u,Color("fff1ce"),48)
	for i in 33:
		var dir:=Vector3.UP.rotated(Vector3.RIGHT,deg_to_rad(-120.+7.5*i))
		var base:=face+Vector3.LEFT*0.006*u
		_tube(self,base+dir*0.122*u,base+dir*(0.101 if i%4==0 else 0.112)*u,0.002*u,RED if i>=26 else DARK,6)
		if i%8==0:
			_mark(str(i/2),base+dir*0.081*u+Vector3.LEFT*0.004*u,32)
	_mark("бар",face+Vector3(-0.009,-0.047,0.)*u,26)
	add_child(needle)
	needle.position=face+Vector3.LEFT*0.014*u
	_tube(needle,Vector3.DOWN*0.026*u,Vector3.UP*0.102*u,0.004*u,Color("b0271b"),8)
	_tube(needle,Vector3.ZERO,Vector3.LEFT*0.01*u,0.013*u,DARK)
	_finish()
	readout(0.,true)

func readout(bar:float,opened:bool):
	needle.rotation.x=deg_to_rad(-120.+15.*clampf(bar,0.,16.))
	wheel.position=stem+Vector3.UP*(0.26 if opened else 0.175)*unit


func _mark(text:String,at:Vector3,font_size:int):
	var label:=Label3D.new()
	label.text=text
	label.pixel_size=unit*0.00085
	label.font_size=font_size
	label.outline_size=0
	label.modulate=DARK
	label.rotation.y=-PI/2.
	label.position=at
	add_child(label)
