extends RefCounted
## Носовой гребень только для рендера. Шейдер привязан к действительной
## ватерлинии, а не к верхушке форштевня или положению винтов.
const SAMPLE_TIME := 0.11
var material: ShaderMaterial
var wake
var strength := 0.0
var height_m := 0.0
var _scale_speed := 0.0
var contact := Vector2.ZERO
var _anchor := Vector3.ZERO
var _stem_width := 0.0
var _beam := 0.0
var _length := 0.0
var _clock := -1.0
var _next_sample := -1.0

func setup(mat: ShaderMaterial, hull_trace) -> void:
	material=mat
	wake=hull_trace
	clear()

func clear() -> void:
	strength=0.0
	height_m=0.0
	_scale_speed=0.0
	_clock=-1.0
	_next_sample=-1.0
	_beam=0.0
	_length=0.0
	material.set_shader_parameter("bow_dims",Vector4.ZERO)

func sync(pose: Transform3D, speed: float, seconds: float, enabled: bool, coast: float) -> void:
	if not enabled:
		if _clock>=0.0:
			clear()
		return
	if seconds<_clock:
		clear()
	if seconds==_clock:
		return # пауза сохраняет гребень вместе с другими волнами
	var dt:=clampf(seconds-_clock,0.0,0.40) if _clock>=0.0 else 0.0
	_clock=seconds
	var heading:=Vector2(pose.basis.x.x,pose.basis.x.z)
	if heading.length_squared()<0.02 or (speed<=0.16 and strength<0.001):
		if strength!=0.0:
			clear()
		return
	heading=heading.normalized()
	if seconds>=_next_sample:
		_next_sample=seconds+SAMPLE_TIME
		_sample(pose,heading,coast)
	if _beam<0.08 or _length<0.24:
		strength=0.0
		height_m=0.0
		material.set_shader_parameter("bow_dims",Vector4.ZERO)
		return
	var nose:=pose*_anchor
	contact=Vector2(nose.x,nose.z)
	var u:=clampf(speed,0.0,24.0)
	var froude:=u/sqrt(9.81*_length)
	var target:=smoothstep(0.16,1.38,u)*smoothstep(0.019,0.16,froude)
	strength=lerpf(strength,target,1.0-exp(-dt*(6.0 if target>strength else 2.4)))
	height_m=lerpf(height_m,minf(0.28*u*u/9.81,0.12*_beam+0.12),1.0-exp(-4.0*dt))
	if strength<0.001:
		material.set_shader_parameter("bow_dims",Vector4.ZERO)
		return
	_scale_speed=lerpf(_scale_speed,u,1.0-exp(-dt*(5.0 if u>_scale_speed else 2.0)))
	var wavelength:=clampf(TAU*_scale_speed*_scale_speed/9.81,0.75,55.0)
	# Ширину и дальность также сглаживает огибающая; пятно не
	# обрывается при команде «стоп», пока судно ещё идёт по инерции.
	var width:=clampf(0.11*_beam+0.045*wavelength,0.30,3.8)
	var reach:=clampf(0.31*_length+0.50*wavelength,3.8,85.0)
	material.set_shader_parameter("bow_origin",contact)
	material.set_shader_parameter("bow_heading",heading)
	material.set_shader_parameter("bow_dims",Vector4(width,reach,height_m,strength))
	material.set_shader_parameter("bow_hull",Vector2(_beam,_stem_width))

func _sample(pose: Transform3D, heading: Vector2, coast: float) -> void:
	var box: Rect2=wake.waterline(pose,heading,coast)
	_beam=box.size.y
	_length=box.size.x
	if _length<=0.0 or _beam<=0.0:
		return
	var right:=heading.orthogonal()
	# Самое носовое пересечение с морем. Среднее по ширине этой
	# станции, а не по всей ширине миделя (важно при крене).
	for j in range(wake.rings.size()-1,-1,-1):
		var source: PackedVector3Array=wake.rings[j]
		var lo:=INF
		var hi:=-INF
		var x:=-INF
		var before:=pose*source[-1]
		for local in source:
			var after:=pose*local
			if (before.y>0.0)!=(after.y>0.0):
				var meet:=before.lerp(after,before.y/(before.y-after.y))
				if meet.x<=coast:
					var v:=Vector2(meet.x,meet.z)
					var across:=right.dot(v)
					lo=minf(lo,across)
					hi=maxf(hi,across)
					x=maxf(x,heading.dot(v))
			before=after
		if is_finite(x):
			var p:=heading*x+right*(lo+hi)*0.5
			_anchor=pose.affine_inverse()*Vector3(p.x,0.0,p.y)
			_stem_width=0.5*(hi-lo)
			return
