extends RefCounted

## Процедурный винт для редактора и испытания. Ось X, центр ступицы в нуле.
const RADIAL_STEPS := 8
const CHORD_STEPS := 4

static func axis(axes: Array, yaw_deg: float, tilt_deg: float) -> Vector3:
	var h:=deg_to_rad(yaw_deg)
	var t:=deg_to_rad(tilt_deg)
	var weight:=Vector3(cos(t)*cos(h),cos(t)*sin(h),sin(t))
	var dir:=Vector3.ZERO
	for i in 3:
		var code:=int(axes[i])
		dir[absi(code)-1]=float(signi(code))*weight[i]
	return dir

static func footprint(axes: Array,yaw_deg: float,tilt_deg: float,length_cm: float,diameter_cm: float) -> Vector3i:
	var axis_now:=axis(axes,yaw_deg,tilt_deg)
	var size:=Vector3i.ONE
	for i in 3:
		var v:=axis_now[i]
		size[i]=maxi(1,ceili(length_cm*absf(v)+diameter_cm*sqrt(maxf(0.0,1.0-v*v))-0.0001))
	return size

static func shaft(length: float, diameter: float) -> ArrayMesh:
	var lathe := CylinderMesh.new()
	lathe.top_radius = maxf(0.005, diameter*0.5)
	lathe.bottom_radius = lathe.top_radius
	lathe.height = maxf(0.01,length)
	lathe.radial_segments = 24
	lathe.rings = 0
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	tool.append_from(lathe,0,Transform3D(Basis(Vector3.BACK,-PI*0.5),Vector3.ZERO))
	return tool.commit()

static func propeller(diameter: float, pitch: float, blades: int, left_hand: bool) -> ArrayMesh:
	var d := maxf(0.04,diameter)
	var hand := -1.0 if left_hand else 1.0
	var count := clampi(blades,2,8)
	var hub := CylinderMesh.new()
	hub.top_radius=d*0.085
	hub.bottom_radius=d*0.117
	hub.height=d*0.22
	hub.radial_segments=24
	hub.rings=0
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	tool.append_from(hub,0,Transform3D(Basis(Vector3.BACK,-PI*0.5),Vector3.ZERO))
	var mesh := tool.commit()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	for blade in count:
		var clock := TAU*float(blade)/float(count)
		var front := PackedVector3Array()
		var back := PackedVector3Array()
		for i in range(RADIAL_STEPS+1):
			var t := float(i)/RADIAL_STEPS
			var r := d*lerpf(0.095,0.5,t)
			var chord := d*(0.012+0.26*pow(maxf(0.0,sin(PI*(0.23+0.77*t))),0.75))
			for j in range(CHORD_STEPS+1):
				var u := float(j)/CHORD_STEPS
				var c := (u-0.5)*chord
				var profile := 4.0*u*(1.0-u)
				var theta := clock+hand*(0.39*t*t+c/r)
				var x := c*absf(pitch)/(TAU*r)+(0.038*t*t+0.021*profile*(1.0-t))*d
				var thick := (0.0014+0.017*profile*(1.0-0.68*t))*d
				var base := Vector3(x,cos(theta)*r,sin(theta)*r)
				front.append(base+Vector3.RIGHT*thick)
				back.append(base-Vector3.RIGHT*thick)
		var stride := CHORD_STEPS+1
		for i in RADIAL_STEPS:
			for j in CHORD_STEPS:
				var a := i*stride+j
				var b := a+1
				var c := b+stride
				var e := a+stride
				_quad(tool,front[a],front[b],front[c],front[e],Vector3.RIGHT)
				_quad(tool,back[a],back[b],back[c],back[e],Vector3.LEFT)
			for j in [0,CHORD_STEPS]:
				var a: int=i*stride+j
				var b := a+stride
				var edge := front[a+(1 if j==0 else -1)]-front[a]
				_quad(tool,front[a],front[b],back[b],back[a],-edge)
		for i in [0,RADIAL_STEPS]:
			for j in CHORD_STEPS:
				var a: int=i*stride+j
				var b := a+1
				var edge := front[a+(stride if i==0 else -stride)]-front[a]
				_quad(tool,front[a],front[b],back[b],back[a],-edge)
	return tool.commit(mesh)

static func _quad(tool: SurfaceTool,a: Vector3,b: Vector3,c: Vector3,d: Vector3,outward: Vector3) -> void:
	_tri(tool,a,b,c,outward)
	_tri(tool,a,c,d,outward)

static func _tri(tool: SurfaceTool,a: Vector3,b: Vector3,c: Vector3,outward: Vector3) -> void:
	var cross := (c-a).cross(b-a)
	if cross.length_squared()<=1e-22:
		return
	var normal := cross.normalized()
	var flip := normal.dot(outward)<0.0
	if flip:
		normal=-normal
	for vertex in [a,c if flip else b,b if flip else c]:
		tool.set_normal(normal)
		tool.add_vertex(vertex)
