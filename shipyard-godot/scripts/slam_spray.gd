extends MultiMeshInstance3D
## Read-only VFX. One burst per recorded re-entry group, using simulation time.
const PER_SIDE := 32
const MAX_EVENTS := 3
const PACKET := 8
const FOAM_LIFE := 2.4
const AIR_TIME := 1.15
var sea: ShaderMaterial
var spread := PackedVector3Array()
var shape := PackedVector3Array()
var fog := PackedColorArray()
var anchors := PackedVector4Array()
var axes := PackedVector4Array()
var visible_drops := 0
var active_foam := 0

func setup(ocean: ShaderMaterial) -> void:
	sea=ocean
	name="SlamSpray"
	cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var card:=QuadMesh.new()
	card.size=Vector2.ONE
	var look:=ShaderMaterial.new()
	look.shader=preload("res://shaders/slam_spray.gdshader")
	card.material=look
	multimesh=MultiMesh.new()
	multimesh.transform_format=MultiMesh.TRANSFORM_3D
	multimesh.use_colors=true
	multimesh.mesh=card
	multimesh.instance_count=MAX_EVENTS*2*PER_SIDE
	multimesh.visible_instance_count=0
	var rng:=RandomNumberGenerator.new()
	rng.seed=451873
	for i in 2*PER_SIDE:
		var mist:=i%PER_SIDE<7
		spread.append(Vector3(rng.randf_range(-1.65,1.3),rng.randf_range(1.85,5.8),rng.randf_range(1.25,4.35)))
		shape.append(Vector3(rng.randf_range(-0.67,0.64),rng.randf_range(0.027,0.18),rng.randf_range(0.75,1.18)))
		fog.append(Color("#d4e5e9") if mist else Color("#f0f8f6"))
	anchors.resize(MAX_EVENTS*2)
	axes.resize(MAX_EVENTS*2)

func sync(events: PackedFloat64Array, time: float, hidden: bool) -> void:
	if (hidden or events.is_empty()) and visible_drops==0 and active_foam==0:
		return
	var drops:=0
	var foam_ports:=0
	if not hidden:
		for i in range(0,mini(events.size(),MAX_EVENTS*PACKET),PACKET):
			var age:=time-events[i]
			if age<0.0 or age>=FOAM_LIFE:
				continue
			var center:=Vector3(events[i+1],events[i+2],events[i+3])
			var forward:=Vector3(events[i+4],0.0,events[i+5]).normalized()
			if forward.length_squared()<0.5:
				continue
			var right:=Vector3(-forward.z,0.0,forward.x)
			var strength:=clampf(0.26+events[i+7]*0.13,0.32,1.0)
			var scale:=clampf(0.72+sqrt(events[i+6])*0.54,0.85,2.7)
			var offset:=maxf(0.19,events[i+6]*0.77)
			for side in 2:
				var out:=right*float(2*side-1)
				var source:=center+out*offset
				anchors[foam_ports]=Vector4(source.x,source.z,age,strength)
				axes[foam_ports]=Vector4(out.x,out.z,scale,0.0)
				foam_ports+=1
				if age>=AIR_TIME:
					continue
				for p in PER_SIDE:
					var v:=spread[side*PER_SIDE+p]
					var variation:=shape[side*PER_SIDE+p]
					var mist:=p<7
					var t:=age - float(p%7)*0.012
					if t<0.0:
						continue
					var lift:=v.y*t*(0.62+strength*0.52)*scale-4.9*t*t
					if lift < -0.02 and not mist:
						continue
					var at:=source+forward*(variation.x*scale+v.x*t*scale)+out*(v.z*t*scale)
					at.y+=maxf(0.02,lift)+0.06
					var size:=variation.y*scale*(2.5+3.0*t if mist else 1.0)
					var alpha:=(1.0-smoothstep(0.32,variation.z,age))*strength
					alpha*=0.30 if mist else 0.98
					var pose:=Basis.from_scale(Vector3(size,size*(1.0 if mist else 2.5),1.0))
					multimesh.set_instance_transform(drops,Transform3D(pose,at))
					var tint:=fog[side*PER_SIDE+p]
					tint.a=alpha
					multimesh.set_instance_color(drops,tint)
					drops+=1
	multimesh.visible_instance_count=drops
	visible_drops=drops
	if foam_ports>0:
		sea.set_shader_parameter("slam_foam_anchors",anchors)
		sea.set_shader_parameter("slam_foam_axes",axes)
	if active_foam!=foam_ports:
		sea.set_shader_parameter("slam_foam_count",foam_ports)
	active_foam=foam_ports
