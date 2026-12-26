extends RefCounted
## Верхняя полка, стенка и нижняя полка следуют за одной ломаной из Rust.
## Чертёж не хранит отдельные куски профиля или треугольники книц.
var st:=SurfaceTool.new()
var paint:Array=[]
var limit:Vector3
var filled:=false

func _face(poly:Array,face:int,darker:=false):
	# Срез в корабельных осях. Оставляем частично пересечённые грани.
	for k in 3:
		if poly.is_empty(): return
		var trimmed:=[]
		var prev:Vector3=poly.back()
		for q:Vector3 in poly:
			if (prev[k]<=limit[k])!=(q[k]<=limit[k]):
				trimmed.append(prev.lerp(q,(limit[k]-prev[k])/(q[k]-prev[k])))
			if q[k]<=limit[k]: trimmed.append(q)
			prev=q
		poly=trimmed
	var color:Color=paint[face]
	if darker: color=color.darkened(0.13)
	st.set_color(color)
	for i in range(1,poly.size()-1):
		filled=true
		for j in [0,i+1,i]:
			var p:Vector3=poly[j]
			st.add_vertex(Vector3(p.x,p.z,-p.y))

func _prism(x:float,width:float,outline:Array,first:bool,last:bool,knee:=false):
	var left:=[]
	var right:=[]
	for pt in outline:
		left.append(Vector3(x-width*0.5,pt[0],pt[1]))
		right.append(Vector3(x+width*0.5,pt[0],pt[1]))
	_face(left,0,knee)
	var back:=right.duplicate()
	back.reverse()
	_face(back,1,knee)
	for i in outline.size():
		if not knee and ((i==1 and not last) or (i==3 and not first)): continue
		var j: int=(i+1)%outline.size()
		_face([left[j],left[i],right[i],right[j]],[5,3,4,2][i],knee)

# Полки и стенка стрингера стыкуются в одних поперечных сечениях.
func _sweep(a:Array,b:Array,z:float,strip:Array,first:bool,last:bool):
	var r:float=strip[0]*0.5
	var ends:=[]
	for pt in [a,b]:
		ends.append([Vector3(pt[0],pt[1]-r,z-strip[1]),Vector3(pt[0],pt[1]+r,z-strip[1]),
			Vector3(pt[0],pt[1]+r,z-strip[2]),Vector3(pt[0],pt[1]-r,z-strip[2])])
	for i in 4:
		var j:=(i+1)%4
		_face([ends[0][j],ends[0][i],ends[1][i],ends[1][j]],[5,3,4,2][i])
	if first: _face(ends[0],0)
	if last:
		ends[1].reverse()
		_face(ends[1],1)

func build(b:Dictionary,path:Dictionary,cut:Vector3i) -> ArrayMesh:
	limit=Vector3(cut)*0.01
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	for i in 6:
		var color:=Color(b.colors[i])
		color.a=1. if b.glow[i] else 0.
		paint.append(color)
	var x:float=path.center[0]
	var along:bool=path.get("horizontal",false)
	var width:float=b.size[1 if along else 0]*0.01
	var h:float=b.size[2]*0.01
	var t:float=path.thickness
	var strips:=[[width,0.,t],[t,t,h-t],[width,h-t,h]]
	if b.material=="wood": strips=[[width,0.,h]]
	for i in range(1,path.top.size()):
		var a:Array=path.top[i-1]
		var z:Array=path.top[i]
		for strip in strips:
			if along:
				_sweep(a,z,path.center[2]+h*0.5,strip,i==1,i==path.top.size()-1)
				continue
			_prism(x,strip[0],[[a[0],a[1]-strip[1]],[z[0],z[1]-strip[1]],
				[z[0],z[1]-strip[2]],[a[0],a[1]-strip[2]]],i==1,i==path.top.size()-1)
	for tri in path.knees:
		_prism(x,t,tri,true,true,true)
	if not filled: return null
	st.generate_normals()
	return st.commit()

static func pick(mesh:Mesh,origin:Vector3,dir:Vector3) -> Dictionary:
	if not mesh or mesh.get_aabb().intersects_ray(origin,dir)==null: return {}
	var points:=mesh.get_faces()
	var result:={}
	var best:=INF
	for i in range(0,points.size(),3):
		var hit=Geometry3D.ray_intersects_triangle(origin,dir,points[i],points[i+1],points[i+2])
		if hit==null or origin.distance_squared_to(hit)>=best: continue
		var n:Vector3=Plane(points[i],points[i+1],points[i+2]).normal
		if n.dot(dir)>0.: n=-n
		best=origin.distance_squared_to(hit)
		var normal:=Vector3(n.x,-n.z,n.y)
		var axis:=normal.abs().max_axis_index()
		result={"point":Vector3(hit.x,-hit.z,hit.y)*100.,"face":axis*2+int(normal[axis]>0.)}
	return result

## Подсветка следует за обеими полками и внешним контуром кницы.
static func outline(path:Dictionary,height:float) -> PackedVector3Array:
	var pts:=PackedVector3Array()
	if path.get("horizontal",false):
		for dz in [-height*0.5,height*0.5]:
			for i in range(1,path.top.size()):
				for pt in [path.top[i-1],path.top[i]]:
					pts.append(Vector3(pt[0],path.center[2]+dz,-pt[1]))
		for pt in [path.top[0],path.top.back()]:
			for dz in [-height*0.5,height*0.5]:
				pts.append(Vector3(pt[0],path.center[2]+dz,-pt[1]))
		return pts
	var x:float=path.center[0]
	for i in range(1,path.top.size()):
		for dz in [0.,-height]:
			for q in [path.top[i-1],path.top[i]]:
				pts.append(Vector3(x,q[1]+dz,-q[0]))
	for end in [path.top[0],path.top.back()]:
		for dz in [0.,-height]:
			pts.append(Vector3(x,end[1]+dz,-end[0]))
	for i in path.knees.size():
		var tri:Array=path.knees[i]
		var tip:Vector3=Vector3(x,tri[0][1],-tri[0][0])
		if i==0 or path.knees[i-1][0]!=tri[0]:
			pts.append(tip)
			pts.append(Vector3(x,tri[1][1],-tri[1][0]))
		if i+1==path.knees.size() or path.knees[i+1][0]!=tri[0]:
			pts.append(tip)
			pts.append(Vector3(x,tri[2][1],-tri[2][0]))
	return pts
