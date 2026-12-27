extends MultiMeshInstance3D
## Мировые центры из Rust. В Godot добавляются только ширина, завихрения и оптика.
const STRIDE:=8
var last_tick:=-1
var smoke_count:=0
var steam_count:=0

func _init():
	name="StackPlume"
	cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var card:=QuadMesh.new()
	card.size=Vector2.ONE
	var look:=ShaderMaterial.new()
	look.shader=preload("res://shaders/stack_plume.gdshader")
	var noise:=FastNoiseLite.new()
	noise.seed=1864
	noise.frequency=0.029
	noise.fractal_octaves=5
	var cloud:=noise.get_seamless_image(256,256)
	cloud.generate_mipmaps()
	look.set_shader_parameter("eddies",ImageTexture.create_from_image(cloud))
	card.material=look
	multimesh=MultiMesh.new()
	multimesh.transform_format=MultiMesh.TRANSFORM_3D
	multimesh.use_custom_data=true
	multimesh.mesh=card
	multimesh.instance_count=512
	multimesh.visible_instance_count=0

func sync(ship:Node):
	var tick:int=ship.tick()
	if tick==last_tick: return
	last_tick=tick
	var data:PackedFloat64Array=ship.stack_plume()
	var count:=data.size()/STRIDE
	if count>multimesh.instance_count:
		multimesh.instance_count=nearest_po2(count)
	smoke_count=0
	steam_count=0
	for i in count:
		var j:=i*STRIDE
		var t:=data[j+1]
		var age:=data[j+2]
		var center:=Vector3(data[j+3],data[j+4],data[j+5])
		var d:=data[j+6]
		var rate:=data[j+7]
		var steam:=rate<0.
		var life:=age/(1.8 if steam else 8.)
		var flux:=clampf(absf(rate)/(0.41 if steam else 0.055),0.,1.)
		var seed_:=t*3.1+data[j]*19.07
		var scatter:=sin(seed_*185.3)*0.132+sin(seed_*17.8)*0.085
		var roll:=seed_+age*0.91
		var width:float
		var density:float
		if steam:
			steam_count+=1
			width=0.32*d+1.84*age
			density=0.94*sqrt(flux)*(1.-life)*(1.-life)
		else:
			smoke_count+=1
			width=d*1.32+age*1.29
			density=0.61*pow(flux,0.65)*pow(1.-life,1.3)/(1.+age*0.46)
		# Соседние порции сохраняют общий завиток, не дрожат при смене частоты кадров.
		center+=Vector3(sin(roll),cos(roll*1.7),sin(roll*0.82))*width*0.135*smoothstep(0.,0.9,age)
		width*=1.+0.16*sin(seed_*2.13)+scatter*0.47
		var basis:=Basis.IDENTITY.scaled(Vector3.ONE*width)
		multimesh.set_instance_transform(i,Transform3D(basis,center))
		multimesh.set_instance_custom_data(i,Color(life,fposmod(seed_*0.13+scatter,1.),density,float(steam)))
	multimesh.visible_instance_count=count
