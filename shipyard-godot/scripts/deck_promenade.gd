extends Node3D
## Стойки, леера, стекло и навес строятся по тем же парам кромок, что и настил.
const GLASS := preload("res://shaders/promenade_glass.gdshader")
const BAY := 2.35
const HEIGHT := 2.68
const RAIL := 1.05
const BAND := 2.28
var contacts := PackedVector3Array()
var glazed_bays := 0
var open_bays := 0
var _timber: Array[Transform3D] = []
var _steel: Array[Transform3D] = []
var _window: Array[PackedVector3Array] = []
var _metal: Array[PackedVector3Array] = []
var _lamp_points := [PackedVector3Array(),PackedVector3Array()]
var _lamps: Node3D


func build(deck: Dictionary, outline: PackedVector3Array) -> void:
	if outline.size()<4:
		return
	var option: Array=deck.get("promenade",[0,0])
	var start: float=outline[0].x
	var end: float=outline[outline.size()-2].x
	var x0:=lerpf(deck.x[0],deck.x[1],float(option[0])*0.01)
	var x1:=lerpf(deck.x[0],deck.x[1],float(option[1])*0.01)
	var bays: int=clampi(ceili((end-start)/BAY),1,180)
	var breaks: Array[float]=[]
	for i in bays+1:
		breaks.append(lerpf(start,end,float(i)/float(bays)))
	for x: float in [x0,x1]:
		if x>start+0.001 and x<end-0.001 and breaks.all(func(t):return absf(t-x)>0.001):
			breaks.append(x)
	breaks.sort()
	var hatch: Dictionary=deck.get("hatch",{})
	var posts: Dictionary={}
	for j in range(1,breaks.size()):
		var a:=breaks[j-1]
		var b:=breaks[j]
		var middle:=(a+b)*0.5
		var panes:=x1-x0>0.001 and middle>=x0 and middle<=x1
		var detail: Array[float]=[a]
		for k in range(2,outline.size()-2,2):
			var x: float=outline[k].x
			if x>a+0.0004 and x<b-0.0004:
				detail.append(x)
		detail.append(b)
		var pair_a:=_pair(outline,a)
		var pair_b:=_pair(outline,b)
		for side in 2:
			var pa:=_inset(pair_a,side)
			var pb:=_inset(pair_b,side)
			var span: float=minf((pair_a[0]-pair_a[1]).length(),(pair_b[0]-pair_b[1]).length())
			var width:=minf(BAND,maxf(0.16,(span-0.45)*0.48))
			var use_roof:=span>1.15 and not _over_hatch(pa,pb,width,side,hatch)
			var glazing:=panes and use_roof
			if glazing:
				glazed_bays+=1
			else:
				open_bays+=1
			var post: float=HEIGHT if use_roof else RAIL
			for entry in [[Vector2i(j-1,side),pa],[Vector2i(j,side),pb]]:
				var old: Array=posts.get(entry[0],[])
				if old.is_empty() or post>float(old[1]):
					posts[entry[0]]=[entry[1],post]
			if use_roof:
				var p: Vector3=_inset(_pair(outline,middle),side)
				_lamp_points[side].append(_inner(p,side,width*0.52)+Vector3.UP*(HEIGHT-0.18))
				_steel.append(_bar(pa+Vector3.UP*(HEIGHT-0.06),_inner(pa,side,width)+Vector3.UP*(HEIGHT-0.06),0.075))
			for k in range(1,detail.size()):
				var a1:=_inset(_pair(outline,detail[k-1]),side)
				var b1:=_inset(_pair(outline,detail[k]),side)
				_segment(a1,b1,side,width,use_roof,glazing)
	for value: Array in posts.values():
		var foot: Vector3=value[0]
		_steel.append(_bar(foot-Vector3.UP*0.016,foot+Vector3.UP*float(value[1]),0.10))
	_mesh_quads("PromenadePanels",_metal,_paint(),true)
	var window:=ShaderMaterial.new()
	window.shader=GLASS
	_mesh_quads("PromenadeGlazing",_window,window,false)
	var paint:=_paint()
	var varnish:=StandardMaterial3D.new()
	varnish.albedo_color=Color("#704a31")
	varnish.roughness=0.46
	_batch("WhiteUprights",_steel,paint)
	_batch("TeakHandrails",_timber,varnish)


func _over_hatch(a: Vector3,b: Vector3,width: float,side: int,h: Dictionary) -> bool:
	if h.is_empty() or b.x<=float(h.x[0]) or a.x>=float(h.x[1]):
		return false
	var lo: float=minf(minf(-a.z,-b.z),minf(-_inner(a,side,width).z,-_inner(b,side,width).z))
	var hi: float=maxf(maxf(-a.z,-b.z),maxf(-_inner(a,side,width).z,-_inner(b,side,width).z))
	return lo<float(h.y[1])+0.13 and hi>float(h.y[0])-0.13


func _pair(outline: PackedVector3Array,x: float) -> PackedVector3Array:
	var lo:=0
	var hi: int=(outline.size()>>1)-1
	while hi-lo>1:
		var mid: int=(lo+hi)>>1
		if outline[2*mid].x<=x:
			lo=mid
		else:
			hi=mid
	var a:=outline[2*lo]
	var b:=outline[2*hi]
	var u:=clampf(inverse_lerp(a.x,b.x,x),0.,1.)
	return PackedVector3Array([a.lerp(b,u),outline[2*lo+1].lerp(outline[2*hi+1],u)])


func _inset(pair: PackedVector3Array,side: int) -> Vector3:
	var d:=pair[side].distance_to(pair[1-side])
	return pair[side].lerp(pair[1-side],minf(0.18,0.13/maxf(0.001,d)))


func _inner(point: Vector3,side: int,width: float) -> Vector3:
	# deck_outline: первый борт имеет больший Z в Godot, второй — меньший.
	return point+Vector3.FORWARD*(width if side==0 else -width)


func _quad(a: Vector3,b: Vector3,c: Vector3,d: Vector3) -> PackedVector3Array:
	return PackedVector3Array([a,b,c,d])


func _push_faces(quad: PackedVector3Array) -> void:
	for i in [0,1,2,0,2,3]:
		contacts.append(quad[i])


func _vertical(a: Vector3,b: Vector3,lo: float,hi: float) -> PackedVector3Array:
	return _quad(a+Vector3.UP*lo,b+Vector3.UP*lo,b+Vector3.UP*hi,a+Vector3.UP*hi)


func _segment(a: Vector3,b: Vector3,side: int,width: float,roof: bool,glazed: bool) -> void:
	# Леер есть на открытом участке и служит деревянным подоконником на закрытом.
	_timber.append(_bar(a+Vector3.UP*RAIL,b+Vector3.UP*RAIL,0.085))
	if glazed:
		_metal.append(_vertical(a,b,0.,RAIL-0.018))
		_window.append(_vertical(a,b,RAIL+0.035,HEIGHT-0.14))
		_metal.append(_vertical(a,b,HEIGHT-0.14,HEIGHT+0.024))
		_steel.append(_bar(a+Vector3.UP*1.72,b+Vector3.UP*1.72,0.045))
		_push_faces(_vertical(a,b,0.,HEIGHT))
	else:
		for level in [0.37,0.71]:
			_steel.append(_bar(a+Vector3.UP*level,b+Vector3.UP*level,0.042))
		_push_faces(_vertical(a,b,0.,RAIL))
	if roof:
		var top:=Vector3.UP*HEIGHT
		var canopy:=_quad(a+top,b+top,_inner(b,side,width)+top,_inner(a,side,width)+top)
		_metal.append(canopy)
		_push_faces(canopy)


func _bar(a: Vector3,b: Vector3,diameter: float) -> Transform3D:
	var delta:=b-a
	var direction:=delta.normalized()
	var cross:=direction.cross(Vector3.UP if absf(direction.y)<0.95 else Vector3.FORWARD).normalized()
	return Transform3D(Basis(cross*diameter,direction*(delta.length()+0.027),
		cross.cross(direction)*diameter),(a+b)*0.5)


func _paint() -> StandardMaterial3D:
	var mat:=StandardMaterial3D.new()
	mat.albedo_color=Color("#d3ccb9")
	mat.roughness=0.66
	mat.metallic=0.12
	mat.cull_mode=BaseMaterial3D.CULL_DISABLED
	return mat


func _mesh_quads(label: String,quads: Array[PackedVector3Array],material: Material,shadow: bool) -> void:
	if quads.is_empty():
		return
	var tool:=SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	tool.set_material(material)
	tool.set_smooth_group(-1)
	var uv: Array[Vector2]=[Vector2(0,1),Vector2(1,1),Vector2(1,0),Vector2(0,0)]
	for quad in quads:
		for i in [0,1,2,0,2,3]:
			tool.set_uv(uv[i])
			tool.add_vertex(quad[i])
	tool.generate_normals()
	var node:=MeshInstance3D.new()
	node.name=label
	node.mesh=tool.commit()
	if not shadow:
		node.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(node)


func _batch(label: String,transforms: Array[Transform3D],material: Material) -> void:
	if transforms.is_empty():
		return
	var cube:=BoxMesh.new()
	cube.material=material
	var batch:=MultiMesh.new()
	batch.transform_format=MultiMesh.TRANSFORM_3D
	batch.mesh=cube
	batch.instance_count=transforms.size()
	for i in transforms.size():
		batch.set_instance_transform(i,transforms[i])
	var node:=MultiMeshInstance3D.new()
	node.name=label
	node.multimesh=batch
	add_child(node)


func set_dusk(on: bool) -> void:
	if _lamps:
		_lamps.visible=on
		return
	if not on:
		return
	_lamps=Node3D.new()
	_lamps.name="EveningLanterns"
	add_child(_lamps)
	var brass := StandardMaterial3D.new()
	brass.albedo_color=Color("#d0a262")
	brass.emission_enabled=true
	brass.emission=Color("#ffd098")
	brass.emission_energy_multiplier=1.1
	var lens := CylinderMesh.new()
	lens.top_radius=0.12
	lens.bottom_radius=0.15
	lens.height=0.075
	lens.radial_segments=12
	lens.material=brass
	for run: PackedVector3Array in _lamp_points:
		var count:=mini(6,ceili(float(run.size())/3.5))
		for i in count:
			var idx:=mini(run.size()-1,floori((i+0.5)*run.size()/count))
			var fixture := MeshInstance3D.new()
			fixture.mesh=lens
			fixture.position=run[idx]
			fixture.cast_shadow=GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			_lamps.add_child(fixture)
			var pool := SpotLight3D.new()
			pool.position=fixture.position-Vector3.UP*0.08
			pool.rotation_degrees.x=-90.0
			pool.light_color=Color("#ffe0ae")
			pool.light_energy=1.2
			pool.light_specular=0.35
			pool.spot_range=4.8
			pool.spot_angle=58.0
			_lamps.add_child(pool)
