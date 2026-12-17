shader_type spatial;
render_mode cull_disabled;
#include "res://shaders/riveted_plating.gdshaderinc"
uniform bool custom_paint = false;
uniform float hull_paint_line = 1.0;
uniform vec4 hull_upper : source_color;
uniform vec4 hull_lower : source_color;
varying vec3 local_point;
varying vec3 local_normal;

void vertex() {
	local_point = vec3(VERTEX.x,-VERTEX.z,VERTEX.y);
	local_normal = vec3(NORMAL.x,-NORMAL.z,NORMAL.y);
}
void fragment() {
	vec3 base = FRONT_FACING ? vec3(0.13,0.26,0.36) : vec3(0.19,0.23,0.26);
	if (custom_paint && FRONT_FACING) {
		base = local_point.z < hull_paint_line ? hull_lower.rgb : hull_upper.rgb;
	}
	ALBEDO = steel_cladding(base,local_point,local_normal);
	ROUGHNESS = 0.62;
	METALLIC = 0.20;
}
