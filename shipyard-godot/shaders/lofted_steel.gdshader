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
	vec3 base = FRONT_FACING ? vec3(0.05286,0.06125,0.07036) : vec3(0.19,0.23,0.26);
	if (custom_paint && FRONT_FACING) {
		base = local_point.z < hull_paint_line ? hull_lower.rgb : hull_upper.rgb;
	}
	if(UV.x>0.5) base=vec3(0.35,0.39,0.43);
	ALBEDO = steel_cladding(base,local_point,local_normal,VERTEX,NORMAL,ROUGHNESS);
	METALLIC = 0.36;
}
