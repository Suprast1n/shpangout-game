extends Node3D
## Rust supplies the same clear spans for drawing and first-person contacts.
var surfaces := {}
var layout: Array = []
var cladding := true
var shader := Shader.new()

func _init() -> void:
	shader.code="""
shader_type spatial;
#include "res://shaders/riveted_plating.gdshaderinc"
varying vec3 local_point;
varying vec3 local_normal;
uniform vec3 cut = vec3(1e8);
uniform vec3 tint : source_color;
uniform bool inspect = false;
uniform bool metal = true;
varying vec3 ship;
void vertex() {
	local_point = VERTEX;
	local_normal = NORMAL;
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
	ALPHA = inspect ? 0.22 : 1.0;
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
		var node := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size=Vector3(entry.size[0],entry.size[2],entry.size[1])
		node.mesh=box
		node.material_override=surfaces[key]
		node.position=Vector3(entry.center[0],entry.center[2],-entry.center[1])
		node.rotation.y=entry.angle
		add_child(node)
