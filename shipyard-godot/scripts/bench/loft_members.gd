extends Node3D
## Профили на тех же контрольных точках, что и листы. Два пакета отрисовки.
static func point(f: Dictionary, j: int) -> Vector3:
	var p: Dictionary = f.section[j]
	return Vector3(f.station,p.y,-p.x)

func _segment(a: Vector3,b: Vector3,side: float) -> Transform3D:
	var span := b-a
	if span.length_squared()<1e-12:
		return Transform3D.IDENTITY.scaled(Vector3.ZERO)
	var y := span.normalized()
	var x := y.cross(Vector3.UP if absf(y.dot(Vector3.UP))<0.9 else Vector3.RIGHT).normalized()
	return Transform3D(Basis(x*side,span,x.cross(y)*side),(a+b)*0.5)

func _batch(items: Array[Transform3D], color: Color) -> void:
	if items.is_empty():
		return
	var m := MultiMesh.new()
	m.transform_format=MultiMesh.TRANSFORM_3D
	m.mesh=BoxMesh.new()
	m.instance_count=items.size()
	for i in items.size():
		m.set_instance_transform(i,items[i])
	var n := MultiMeshInstance3D.new()
	n.multimesh=m
	var mat := StandardMaterial3D.new()
	mat.albedo_color=color
	mat.metallic=0.35
	mat.roughness=0.65
	n.material_override=mat
	add_child(n)

@onready var walls := MeshInstance3D.new()
var beams:Dictionary={}
var stations: Array = []
var lines: Array = []

static func world(v: Array) -> Vector3:
	return Vector3(v[0],v[2],-v[1])

func rebuild(hull: Dictionary, bridge = null, json := "") -> void:
	if walls.get_parent():
		remove_child(walls)
	walls.mesh=null
	beams={}
	stations=[]
	lines=[]
	for child in get_children():
		remove_child(child)
		child.queue_free()
	add_child(walls)
	if not hull.has("lofted_shell"):
		return
	var keel: Array[Transform3D] = []
	var ribs: Array[Transform3D] = []
	var stringers: Array[Transform3D] = []
	if bridge and (hull.has("bindings") or hull.has("rib_runs") or hull.get("fit_walls",false)):
		var data: Dictionary=JSON.parse_string(bridge.yard_geometry(json))
		beams=data.get("beams",{})
		stations=data.get("stations",[])
		lines=data.get("ribs",[])
		for line in lines:
			ribs.append(_segment(world(line[0]),world(line[1]),0.04))
		if not data.get("walls",[]).is_empty():
			var st:=SurfaceTool.new()
			st.begin(Mesh.PRIMITIVE_TRIANGLES)
			for tri in data.walls:
				for v in tri:
					st.add_vertex(world(v))
			st.generate_normals()
			walls.mesh=st.commit()
			var mat:=StandardMaterial3D.new()
			mat.albedo_color=Color("858e8b")
			mat.cull_mode=BaseMaterial3D.CULL_DISABLED
			mat.roughness=0.68
			walls.material_override=mat
	var frames: Array = hull.frames
	for i in frames.size():
		var f: Dictionary = frames[i]
		if hull.get("profiled_keel",false):
			if i>0:
				keel.append(_segment(point(frames[i-1],0),point(f,0),0.10))
			if i==0 or i==frames.size()-1:
				var stride := 1 << int(hull.get("lofted_refinements",0))
				if f.section.size()>6*stride and f.section[0].y!=f.section[5*stride].y:
					keel.append(_segment(point(f,0),point(f,5*stride).lerp(point(f,6*stride),0.5),0.10))
		var stem: bool=i==frames.size()-1 and f.section.all(func(p):return p.x==0.)
		for j in (f.section.size() if lines.is_empty() and not stem else 0):
			ribs.append(_segment(point(f,j),point(f,(j+1)%f.section.size()),0.04))
		if i>0 and hull.get("lofted_stringers",false):
			for row in [2,4,7,9]:
				var j: int = row << int(hull.get("lofted_refinements",0))
				if j<f.section.size():
					stringers.append(_segment(point(frames[i-1],j),point(f,j),0.035))
	_batch(keel,Color("ed993e"))
	_batch(ribs,Color("3b728d"))
	_batch(stringers,Color("8da5a2"))
