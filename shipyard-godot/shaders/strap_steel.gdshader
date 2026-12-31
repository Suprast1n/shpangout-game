shader_type spatial;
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
	ship_point = vec3(p.x,-p.z,p.y);
}
float speck(vec2 cell){
	vec3 v = fract(cell.xyx * vec3(0.103,0.101,0.093));
	v += dot(v,v.yzx + 31.3);
	return fract((v.x+v.z)*v.y);
}
void fragment(){
	if(any(greaterThan(ship_point,cut+vec3(0.0001)))) discard;
	if(!FRONT_FACING) NORMAL=-NORMAL;
	vec2 st=vec2(local.x+.35*local.z,local.y+.21*local.z);
	float grit=(speck(floor(st*vec2(95.,360.)))-.5)*(1.-smoothstep(.002,.016,length(fwidth(st))));
	float rim=1.-smoothstep(0.05,0.43,abs(local.y));
	vec3 base = head ? cap_color * (1.-.63*rim) : strap_color;
	float grain = speck(floor(st*vec2(13.,83.)))-.5;
	if(!head) base *= .94+.06*sin(2.4*st.x+12.*st.y)+.04*sin(31.*st.y+st.x)+.052*grain;
	ALBEDO=mix(base,rust_color,age*.52)*(1.+.21*grit);
	ROUGHNESS=(head ? .37 : .52)+age*.22+grit*.13;
	METALLIC=.46;
}
