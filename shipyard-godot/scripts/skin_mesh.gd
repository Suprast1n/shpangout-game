extends RefCounted
## Метрические координаты в плоскости переборки. Разбиение только при спуске.
const STEEL := Color("58757b")
const FRAME := Color("2c4348")
const EDGE := Color("94a8a1")
const BRASS := Color("c69450")
var st := SurfaceTool.new()
var count := 0
var spacing := 0.085
var max_edge_squared := 0.025

func _init() -> void:
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

func tri(a: Vector3,b: Vector3,c: Vector3,ink: Color) -> void:
	var n: Vector3 = (c-a).cross(b-a).normalized()
	if n.is_zero_approx():
		return
	st.set_normal(n)
	st.set_color(ink)
	st.add_vertex(a)
	st.add_vertex(b)
	st.add_vertex(c)
	count += 1

func grid(base: Vector3,u: Vector3,v: Vector3,ink: Color) -> void:
	var nx := clampi(ceili(u.length()/spacing),1,256)
	var ny := clampi(ceili(v.length()/spacing),1,256)
	var dx := u/nx
	var dy := v/ny
	for i in nx:
		for j in ny:
			var a := base+dx*i+dy*j
			tri(a,a+dy,a+dx+dy,ink)
			tri(a,a+dx+dy,a+dx,ink)

func box(a: Vector3,b: Vector3,ink: Color) -> void:
	var d := b-a
	var x := Vector3.RIGHT*d.x
	var y := Vector3.UP*d.y
	var z := Vector3.BACK*d.z
	grid(a+z,x,y,ink)
	grid(a,y,x,ink)
	grid(a+x,y,z,ink)
	grid(a,z,y,ink)
	grid(a+y,z,x,ink)
	grid(a,x,z,ink)

# Кромки у скулы остаются точно на треугольниках верфи.
func split(a: Vector3,b: Vector3,c: Vector3,depth:=0) -> void:
	var ab := a.distance_squared_to(b)
	var bc := b.distance_squared_to(c)
	var ca := c.distance_squared_to(a)
	if maxf(ab,maxf(bc,ca))<max_edge_squared or depth>=14:
		tri(a,b,c,STEEL)
		return
	if bc>=ab and bc>=ca:
		split(b,(b+c)*0.5,a,depth+1)
		split((b+c)*0.5,c,a,depth+1)
	elif ca>=ab:
		split(c,(a+c)*0.5,b,depth+1)
		split((a+c)*0.5,a,b,depth+1)
	else:
		split(a,(a+b)*0.5,c,depth+1)
		split((a+b)*0.5,b,c,depth+1)

func flat_wall(w: Dictionary,holes: Array) -> void:
	var us: Array = w.width.duplicate()
	var zs: Array = w.height.duplicate()
	for hole in holes:
		us.append(clampf(hole[0],w.width[0],w.width[1]))
		us.append(clampf(hole[1],w.width[0],w.width[1]))
		zs.append(clampf(hole[2],w.height[0],w.height[1]))
		zs.append(clampf(hole[3],w.height[0],w.height[1]))
	us.sort()
	zs.sort()
	for i in us.size()-1:
		for j in zs.size()-1:
			var a := Vector3(us[i],zs[j],0.)
			var b := Vector3(us[i+1],zs[j+1],0.)
			if b.x-a.x<0.00001 or b.y-a.y<0.00001:
				continue
			var mid := (a+b)*0.5
			if holes.any(func(h):return mid.x>h[0] and mid.x<h[1] and mid.y>h[2] and mid.y<h[3]):
				continue
			grid(a,Vector3.RIGHT*(b.x-a.x),Vector3.UP*(b.y-a.y),STEEL)

func jamb(f: Array) -> void:
	var a: float=f[0]
	var b: float=f[1]
	var bottom: float=f[2]
	var top: float=f[3]
	for side in [a-0.045,b]:
		box(Vector3(side,bottom,-0.032),Vector3(side+0.045,top,0.032),FRAME)
		for y in range(ceili((top-bottom)/0.22)):
			var h := bottom+0.055+float(y)*0.22
			if h<top:
				box(Vector3(side+0.014,h,-0.038),Vector3(side+0.031,h+0.017,0.038),EDGE)
	box(Vector3(a-0.045,top,-0.032),Vector3(b+0.045,top+0.045,0.032),FRAME)
	box(Vector3(a-0.045,bottom-0.026,-0.021),Vector3(b+0.045,bottom,0.021),BRASS)

func door(f: Array) -> void:
	var a: float=f[0]
	var b: float=f[1]
	var low: float=f[2]
	var high: float=f[3]
	box(Vector3(a,low,-0.014),Vector3(b,high,0.014),Color("ae7741"))
	for v in [0.07,0.33,0.66,0.93]:
		var y := lerpf(low,high,v)
		box(Vector3(a,y,-0.027),Vector3(b,y+0.03,0.027),BRASS)
		box(Vector3(a-0.015,y-0.022,-0.034),Vector3(a+0.021,y+0.044,0.034),FRAME)
	var y := lerpf(low,high,0.52)
	var w: float = minf(0.055,(b-a)*0.2)
	box(Vector3(b-w*1.6,y-0.02,-0.049),Vector3(b-w,y+0.02,0.049),FRAME)
	for z in [-0.047,0.047]:
		box(Vector3(b-w*3.2,y-0.012,z-0.012),Vector3(b-w,y+0.012,z+0.012),BRASS)

func bake() -> ArrayMesh:
	if count==0:
		return null
	st.index()
	return st.commit()
