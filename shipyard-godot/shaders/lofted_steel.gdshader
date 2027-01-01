shader_type spatial;
render_mode cull_disabled;
#include "res://shaders/side_breaches.gdshaderinc"
#include "res://shaders/riveted_plating.gdshaderinc"
uniform bool custom_paint = false;
// Presentation only: atmosphere does not modify the hull or its waterline.
uniform float weather_wetness : hint_range(0.0, 1.0) = 0.0;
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
	if (cut_side(vec3(local_point.x,local_point.z,-local_point.y))) { discard; }
	float edge = plate_edge_damage(vec3(local_point.x,local_point.z,-local_point.y));
	vec3 base = FRONT_FACING ? vec3(0.05286,0.06125,0.07036) : vec3(0.19,0.23,0.26);
	if (custom_paint && FRONT_FACING) {
		base = local_point.z < hull_paint_line ? hull_lower.rgb : hull_upper.rgb;
	}
	if(UV.x>0.5) base=vec3(0.35,0.39,0.43);
	ALBEDO = shell_plate(base,local_point,local_normal,VERTEX,UV.x,UV2,NORMAL,ROUGHNESS);
	if(edge<0.) ALBEDO=vec3(.39,.17,.065);
	else ALBEDO=mix(ALBEDO,vec3(.42,.39,.33),edge*.74);
	METALLIC = 0.36;
	float water_wet=1.0-smoothstep(-0.04,0.40,world_height);
	vec2 sheet_uv=vec2(local_point.x+local_point.y*0.25,local_point.z);
	float broad_run=steel_noise(sheet_uv*vec2(4.4,0.42));
	float tight_run=steel_noise(sheet_uv*vec2(19.0,0.90));
	float resolution=length(fwidth(sheet_uv));
	tight_run*=1.0-smoothstep(0.016,0.075,resolution);
	float lower=1.0-smoothstep(0.4,2.95,world_height);
	float film=weather_wetness*(0.47+0.28*lower+0.17*broad_run+0.08*tight_run);
	float wet=max(water_wet,film);
	ROUGHNESS=mix(ROUGHNESS,0.30+0.05*broad_run,wet);
	ALBEDO*=1.0-wet*(0.14-0.08*tight_run);
	SPECULAR=mix(0.46,0.57,wet);
	if(dent.w>0.0){
		vec3 delta=local_point-dent.xyz;
		float d=length(delta)/dent.w;
		vec3 slope=(VIEW_MATRIX*MODEL_MATRIX*vec4(delta/dent.w,0.0)).xyz;
		NORMAL=normalize(NORMAL-slope*1.3*exp(-4.0*d*d));
		ALBEDO*=1.0-0.6*exp(-6.0*d*d);
	}
}
