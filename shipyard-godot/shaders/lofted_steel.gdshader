shader_type spatial;
render_mode cull_disabled;
#include "res://shaders/riveted_plating.gdshaderinc"
uniform bool custom_paint = false;
uniform float hull_paint_line = 1.0;
uniform vec4 hull_upper : source_color;
uniform vec4 hull_lower : source_color;
varying vec3 local_point;
varying vec3 local_normal;
varying float world_height;
uniform vec4 dent = vec4(0.0);

void vertex() {
	local_point = vec3(VERTEX.x,-VERTEX.z,VERTEX.y);
	local_normal = vec3(NORMAL.x,-NORMAL.z,NORMAL.y);
	world_height=(MODEL_MATRIX*vec4(VERTEX,1.0)).y;
	if(dent.w>0.0){
		float d=length(local_point-dent.xyz)/dent.w;
		VERTEX-=NORMAL*(0.14*dent.w*exp(-4.0*d*d));
	}
}
void fragment() {
	vec3 base = FRONT_FACING ? vec3(0.05286,0.06125,0.07036) : vec3(0.19,0.23,0.26);
	if (custom_paint && FRONT_FACING) {
		base = local_point.z < hull_paint_line ? hull_lower.rgb : hull_upper.rgb;
	}
	if(UV.x>0.5) base=vec3(0.35,0.39,0.43);
	ALBEDO = steel_cladding(base,local_point,local_normal,VERTEX,UV.x,NORMAL,ROUGHNESS);
	METALLIC = 0.36;
	float wet=1.0-smoothstep(-0.02,0.28,world_height);
	ROUGHNESS=mix(ROUGHNESS,0.18,wet);
	ALBEDO*=1.0-0.24*wet;
	if(dent.w>0.0){
		vec3 delta=local_point-dent.xyz;
		float d=length(delta)/dent.w;
		vec3 slope=(VIEW_MATRIX*MODEL_MATRIX*vec4(delta/dent.w,0.0)).xyz;
		NORMAL=normalize(NORMAL-slope*1.3*exp(-4.0*d*d));
		ALBEDO*=1.0-0.6*exp(-6.0*d*d);
	}
}
