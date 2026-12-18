extends Node3D
const Shape := preload("res://scripts/bench/plate_outline.gd")
const Members := preload("res://scripts/bench/loft_members.gd")
var leaves := {}

func _point(frames: Array, n: int, j: int, stride: int, uv: Vector2) -> Vector3:
	var t := uv.y*stride
	var k := clampi(floori(t),0,stride-1)
	var a: Dictionary = frames[n]
	var b: Dictionary = frames[n+1]
	var lo := j*stride+k
	var hi: int = (lo+1)%a.section.size()
	var v := t-k
	var start := Members.point(a,lo)
	var end := Members.point(b,hi)
	if v>uv.x:
		return start*(1-v)+Members.point(a,hi)*(v-uv.x)+end*uv.x
	return start*(1-uv.x)+Members.point(b,lo)*(uv.x-v)+end*v

func _mesh(vertices: PackedVector3Array, color: Color) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	var mat := StandardMaterial3D.new()
	mat.albedo_color=color
	mat.cull_mode=BaseMaterial3D.CULL_DISABLED
	mat.metallic=0.35
	mat.roughness=0.29
	if color.a<1:
		mat.transparency=BaseMaterial3D.TRANSPARENCY_ALPHA
	var surface := SurfaceTool.new()
	surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	for v in vertices:
		surface.add_vertex(v)
	surface.generate_normals()
	node.mesh=surface.commit()
	node.material_override=mat
	add_child(node)
	return node

func rebuild(hull: Dictionary) -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	leaves.clear()
	var stride := 1 << int(hull.get("lofted_refinements",0))
	for key in hull.get("outlines",{}):
		var n := floori(float(key)/11.0)
		var j := int(key)%11
		var cuts: Array = hull.outlines[key].get("cuts",[])
		for i in cuts.size():
			var c: Dictionary = cuts[i]
			if c.fitting==0:
				continue
			var r: Array = c.rect
			var uv := Vector2(r[0],r[1])
			var center := _point(hull.frames,n,j,stride,uv)
			var rim := PackedVector3Array()
			var cover := PackedVector3Array()
			var ring := Shape.ring(c)
			for k in ring.size():
				var a := _point(hull.frames,n,j,stride,ring[k-1])
				var b := _point(hull.frames,n,j,stride,ring[k])
				var u := a.lerp(center,0.09)
				var v := b.lerp(center,0.09)
				rim.append_array([a,u,v,a,v,b])
				cover.append_array([center,v,u])
			if c.fitting==1:
				for k in range(-4,5):
					var bar := PackedVector3Array()
					for offset in [-0.034,0.034]:
						var y: float=uv.y+(k*0.2+offset)*r[3]
						var xs := PackedFloat32Array()
						for edge in ring.size():
							var a := ring[edge-1]
							var b := ring[edge]
							if (a.y<=y)!=(b.y<=y):
								xs.append(lerpf(a.x,b.x,(y-a.y)/(b.y-a.y)))
						if xs.size()!=2:
							break
						xs.sort()
						if offset>0:
							xs.reverse()
						for x in xs:
							bar.append(_point(hull.frames,n,j,stride,Vector2(x,y)))
					if bar.size()!=4:
						continue
					rim.append_array([bar[0],bar[2],bar[1],bar[0],bar[3],bar[2]])
			else:
				var name_key := ("Окно " if c.fitting==2 else "Люк ")+str(key)+"."+str(i)
				leaves[name_key]=_mesh(cover,Color("53acdbb0") if c.fitting==2 else Color("626d72"))
			_mesh(rim,Color("c4ad83"))

func sync(openings: Array) -> void:
	for o in openings:
		if leaves.has(o.name):
			var node: MeshInstance3D=leaves[o.name]
			node.visible=not o.open
			if o.get("cracked",false):
				node.material_override.albedo_color=Color("acc6cce0")
