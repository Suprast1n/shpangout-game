shader_type spatial;
#include "res://shaders/side_breaches.gdshaderinc"
uniform mat4 ship_from_world = mat4(1.);
varying vec3 local_plate;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;
uniform vec3 cut = vec3(100000.0);
uniform bool head = false;
uniform vec3 strap_color : source_color = vec3(.184,.207,.222);
uniform vec3 cap_color : source_color = vec3(.34,.36,.37);
uniform vec3 rust_color : source_color = vec3(.42,.255,.16);
uniform float age = 0.0;
varying vec3 ship_point;
varying vec3 local;
void vertex(){
	local = VERTEX;
	vec3 p = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	local_plate = (ship_from_world * vec4(p,1.)).xyz;
	ship_point = vec3(p.x,-p.z,p.y);
}
float speck(vec2 cell){
	vec3 v = fract(cell.xyx * vec3(0.103,0.101,0.093));
	v += dot(v,v.yzx + 31.3);
	return fract((v.x+v.z)*v.y);
}
float brushed(vec2 p){
	vec2 i=floor(p),f=fract(p);
	f=f*f*(3.-2.*f);
	return mix(mix(speck(i),speck(i+vec2(1.,0.)),f.x),
		mix(speck(i+vec2(0.,1.)),speck(i+vec2(1.)),f.x),f.y)-.5;
}
void fragment(){
	if(any(greaterThan(ship_point,cut+vec3(0.0001)))) discard;
	if(!head && cut_side(local_plate)) discard;
	if(!FRONT_FACING) NORMAL=-NORMAL;
	vec2 st=vec2(local.x+.35*local.z,local.y+.21*local.z);
	float grit=brushed(st*vec2(330.,920.))*(1.-smoothstep(.002,.016,length(fwidth(st))));
	float rim=1.-smoothstep(0.05,0.43,abs(local.y));
	vec3 base = head ? cap_color * (1.-.63*rim) : strap_color;
	float grain = brushed(st*vec2(8.,190.)) + .4*brushed(st*vec2(70.,610.));
	if(!head) base *= .94+.06*sin(2.4*st.x+12.*st.y)+.04*sin(31.*st.y+st.x)+.052*grain;
	ALBEDO=mix(base,rust_color,age*.52)*(1.+.21*grit);
	ROUGHNESS=(head ? .37 : .52)+age*.22+grit*.13;
	METALLIC=.46;
	if(!head){
		float edge=plate_edge_damage(local_plate);
		if(UV.x>.5){
			vec2 seat=UV-vec2(2.,0.);
			float r=length(seat)+.07*brushed(seat*16.);
			if(r>.98) discard;
			float face=1.-smoothstep(.41,.52,r);
			float scale=smoothstep(.57,.74,r)*(1.-smoothstep(.78,.97,r));
			ALBEDO=mix(vec3(.006,.008,.009),vec3(.22,.205,.17),face)
				*(.83+.65*brushed(seat*25.))+vec3(.12,.046,.017)*scale;
			ROUGHNESS=.72-.36*face;
			METALLIC=.7;
		}
		if(edge<0.) ALBEDO=vec3(.39,.17,.065);
		else ALBEDO=mix(ALBEDO,vec3(.35,.3,.23),edge*.74);
	}
}
