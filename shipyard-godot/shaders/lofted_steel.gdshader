shader_type spatial;
render_mode cull_disabled;
#include "res://shaders/riveted_plating.gdshaderinc"
varying vec3 local_point;
varying vec3 local_normal;

void vertex() {
	local_point = vec3(VERTEX.x,-VERTEX.z,VERTEX.y);
	local_normal = vec3(NORMAL.x,-NORMAL.z,NORMAL.y);
}
void fragment() {
	vec3 base = FRONT_FACING ? vec3(0.13,0.26,0.36) : vec3(0.19,0.23,0.26);
	ALBEDO = steel_cladding(base,local_point,local_normal);
	ROUGHNESS = 0.62;
	METALLIC = 0.20;
}
