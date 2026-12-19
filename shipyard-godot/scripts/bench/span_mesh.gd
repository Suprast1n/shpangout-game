extends Node3D
## Rust supplies the same clear spans for drawing and first-person contacts.
var surfaces := {}
var leaves := {}
var contacts := []
var layout: Array = []
var cladding := true
var shader := Shader.new()

func _init() -> void:
	shader.code="""
shader_type spatial;
render_mode cull_disabled;
uniform bool glass=false;
#include "res://shaders/riveted_plating.gdshaderinc"
varying vec3 local_point;
varying vec3 local_normal;
uniform vec3 cut = vec3(1e8);
uniform vec3 tint : source_color;
uniform bool inspect = false;
uniform bool metal = true;
varying vec3 ship;
void vertex() {
	local_point = vec3(UV,0.0);
	local_normal = vec3(0.,0.,1.);
	vec3 p = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	ship = vec3(p.x,-p.z,p.y);
}
void fragment() {
	if (any(greaterThan(ship,cut))) discard;
	ALBEDO = tint;
	METALLIC = metal ? 0.35 : 0.0;
	ROUGHNESS = 0.55;
	if (riveted_steel) {
		ALBEDO = steel_cladding(tint,local_point,local_normal,VERTEX,0.0,NORMAL,ROUGHNESS);
	}
	ALPHA = inspect ? 0.22 : (glass ? 0.31 : 1.0);
}
"""

func plating(show_steel: bool) -> void:
	cladding=show_steel
	if surfaces.has("steelfalse"):
		surfaces["steelfalse"].set_shader_parameter("riveted_steel",cladding)

func section(cut: Vector3i, inspect: bool) -> void:
	for mat in surfaces.values():
		mat.set_shader_parameter("cut",Vector3(cut)*0.01)
		mat.set_shader_parameter("inspect",inspect)

func rebuild(data: Dictionary, bridge, json: String) -> void:
	for node in get_children():
		remove_child(node)
		node.queue_free()
	leaves.clear()
	contacts.clear()
	layout=[]
	var spans: Array=data.get("spans",[])
	if spans.is_empty():
		return
	layout=JSON.parse_string(bridge.span_layout(json))
	for i in layout.size():
		var entry: Dictionary=layout[i]
		var span: Dictionary=spans[i]
		var key := str(span.material)+str(span.beam)
		if not surfaces.has(key):
			var mat := ShaderMaterial.new()
			mat.shader=shader
			var palette: Array={"steel":["535d67","35485b"],"wood":["ae8055","68482f"],"aluminum":["cbd5da","839ba6"]}[span.material]
			mat.set_shader_parameter("tint",Color(palette[int(span.beam)]))
			mat.set_shader_parameter("metal",span.material!="wood")
			mat.set_shader_parameter("riveted_steel",cladding and key=="steelfalse")
			surfaces[key]=mat
		for panel in entry.panels:
			_panel(panel,surfaces[key],i)

func _panel(panel: Dictionary, base: ShaderMaterial, index: int) -> void:
	var kind := int(panel.kind)
	var vertices := PackedVector3Array()
	for p in panel.corners:
		vertices.append(Vector3(p[0],p[2],-p[1]))
	var mat := base
	if kind!=0:
		if not surfaces.has(kind):
			var special := ShaderMaterial.new()
			special.shader=shader
			special.set_shader_parameter("tint",Color({1:"58acd4",2:"805339",4:"c29268"}[kind]))
			special.set_shader_parameter("glass",kind==1)
			special.set_shader_parameter("metal",false)
			surfaces[kind]=special
		mat=surfaces[kind]
	var parent: Node3D=self
	var id := -1
	if kind in [1,2]:
		id=-index-2
		var pivot := Node3D.new()
		pivot.position=vertices[0]
		add_child(pivot)
		leaves[id]={"pivot":pivot,"axis":(vertices[3]-vertices[0]).normalized(),"name":"Окно" if kind==1 else "Дверь"}
		parent=pivot
		for i in 4:
			vertices[i]-=pivot.position
		_rim(parent,vertices,kind)
	var points := PackedVector3Array()
	for sign_side in [-1,1]:
		for i in 4:
			var a := 0 if i<2 else 3
			var edge := vertices[1 if i<2 else 2]-vertices[a]
			var normal := edge.cross(Vector3.UP).normalized()
			points.append(vertices[i]+normal*(sign_side*panel.thickness*0.5))
	contacts.append({"id":id,"points":points})
	var surface := SurfaceTool.new()
	surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	for quad in [[0,1,2,3],[4,7,6,5],[0,4,5,1],[1,5,6,2],[2,6,7,3],[3,7,4,0]]:
		for k in [0,1,2,0,2,3]:
			var v := points[quad[k]]
			surface.set_uv(Vector2(Vector2(v.x,v.z).dot(Vector2(points[1].x-points[0].x,points[1].z-points[0].z).normalized()),v.y))
			surface.add_vertex(v)
	surface.generate_normals()
	var node := MeshInstance3D.new()
	node.mesh=surface.commit()
	node.material_override=mat
	parent.add_child(node)

func _rim(parent: Node3D, corners: PackedVector3Array, kind: int) -> void:
	var metal := StandardMaterial3D.new()
	metal.albedo_color=Color("35475a")
	for i in 4:
		var a := corners[i]
		var b := corners[i-1]
		var node := MeshInstance3D.new()
		var box := BoxMesh.new()
		var width := 0.045 if kind==1 else 0.055
		box.size=Vector3(width,width,a.distance_to(b)+0.01)
		node.mesh=box
		node.material_override=metal
		node.position=(a+b)*0.5
		node.basis=Basis.looking_at(b-a,Vector3.UP if i%2 else Vector3.RIGHT)
		parent.add_child(node)
	if kind==2:
		var handle := MeshInstance3D.new()
		var knob := SphereMesh.new()
		knob.radius=0.055
		knob.height=0.11
		handle.mesh=knob
		handle.position=corners[1].lerp(corners[2],0.5).lerp(corners[3]*0.5,0.12)
		parent.add_child(handle)
