extends Node3D
const IRON := Color("244348")
const EDGE := Color("49716f")
const STEEL := Color("a6b6bd")
const BRASS := Color("e2ad59")
const DARK := Color("18252b")
const COPPER := Color("bc643c")
const RED := Color("8c3527")
var _parts:Dictionary={}
var _materials:Dictionary={}

# Объединяем детали одного цвета, которые движутся как одно целое.
func _add(group:Node3D,mesh:PrimitiveMesh,at:Vector3,rotation_:Basis,color:Color):
	if not _parts.has(group): _parts[group]={}
	if not _parts[group].has(color):
		var tool:=SurfaceTool.new()
		tool.begin(Mesh.PRIMITIVE_TRIANGLES)
		_parts[group][color]=tool
	_parts[group][color].append_from(mesh,0,Transform3D(rotation_,at))

func _finish():
	for group in _parts:
		var node:=MeshInstance3D.new()
		var result:=ArrayMesh.new()
		for color in _parts[group]:
			if not _materials.has(color):
				var m:=StandardMaterial3D.new()
				m.albedo_color=color
				m.metallic=0.48 if color in [BRASS,STEEL,COPPER] else 0.18
				m.roughness=0.39 if m.metallic>0.3 else 0.54
				_materials[color]=m
			_parts[group][color].set_material(_materials[color])
			_parts[group][color].commit(result)
		node.mesh=result
		group.add_child(node)
	_parts.clear()

func _bar(group:Node3D,p:Vector3,dim:Vector3,color:Color):
	var box:=BoxMesh.new()
	box.size=dim
	_add(group,box,p,Basis.IDENTITY,color)

func _tube(group:Node3D,a:Vector3,b:Vector3,r:float,color:Color,segments:=16):
	var c:=CylinderMesh.new()
	c.height=a.distance_to(b)
	c.top_radius=r
	c.bottom_radius=r
	c.radial_segments=segments
	c.rings=0
	_add(group,c,(a+b)*0.5,Basis(Quaternion(Vector3.UP,(b-a).normalized())),color)

func _ring(group:Node3D,p:Vector3,r:float,thickness:float,color:Color):
	var ring:=TorusMesh.new()
	ring.inner_radius=r-thickness
	ring.outer_radius=r+thickness
	ring.rings=48
	ring.ring_segments=10
	_add(group,ring,p,Basis(Vector3.BACK,PI/2.),color)
