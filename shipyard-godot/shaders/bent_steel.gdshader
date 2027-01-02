shader_type spatial;
render_mode cull_disabled, diffuse_burley, specular_schlick_ggx;

// Координаты в плоскости листа, м. В RG — поперечный прогиб и зазор шва.
uniform sampler2D skin : filter_linear, repeat_disable;
uniform vec4 limits;
uniform float sign_axis = 1.;
uniform bool plating = false;
uniform bool contour_gap = false;
uniform vec3 leaf = vec3(0.);
varying vec3 rest;

vec2 sample_skin(vec2 uv) {
	vec2 step_uv = 1./vec2(textureSize(skin,0));
	return texture(skin,(1.-step_uv)*clamp(uv,vec2(0.),vec2(1.))+0.5*step_uv).rg;
}

void vertex(){
	rest=VERTEX;
	vec2 size=limits.zw-limits.xy;
	vec2 step_uv=1./(vec2(textureSize(skin,0))-1.);
	vec2 s=(VERTEX.xy-limits.xy)/size;
	vec2 m=sample_skin(s);
	if(plating){
		VERTEX.y+=m.g*(contour_gap ? 1. : 1.-smoothstep(0.,0.15,VERTEX.y-limits.y));
	}
	if(leaf.z>0.){
		VERTEX.y+=leaf.z*(1.-clamp((VERTEX.y-leaf.x)/(leaf.y-leaf.x),0.,1.));
	}
	VERTEX.z+=sign_axis*m.r;
	float dx=sample_skin(s+vec2(step_uv.x,0.)).r-sample_skin(s-vec2(step_uv.x,0.)).r;
	float dy=sample_skin(s+vec2(0.,step_uv.y)).r-sample_skin(s-vec2(0.,step_uv.y)).r;
	NORMAL=normalize(NORMAL-sign_axis*NORMAL.z*vec3(vec2(dx,dy)/(2.*size*step_uv),0.));
}

float hash(vec2 p){
	vec3 q=fract(p.xyx*vec3(.1031,.103,.0973));
	q+=dot(q,q.yzx+33.33);
	return fract((q.x+q.y)*q.z);
}
float noise2(vec2 uv){
	vec2 i=floor(uv);
	vec2 f=fract(uv);
	f=f*f*(3.-2.*f);
	return mix(mix(hash(i),hash(i+vec2(1.,0.)),f.x),mix(hash(i+vec2(0.,1.)),hash(i+1.),f.x),f.y);
}
void fragment(){
	if(!FRONT_FACING){ NORMAL=-NORMAL; }
	vec2 p=rest.xy+rest.z*vec2(.4,.7);
	float streak=noise2(p*vec2(28.,2.6))-.5;
	float wear=noise2(p*6.)-.5;
	float tooth=noise2(p*175.)-.5;
	float wet=1.-smoothstep(.0,.32,rest.y-limits.y+streak*.12);
	vec3 paint=COLOR.rgb;
	if(plating){
		float distance_from_base=rest.y-limits.y;
		paint=mix(paint,vec3(.50,.55,.49),smoothstep(1.42,1.425,distance_from_base));
		paint=mix(paint,vec3(.68,.44,.17),1.-smoothstep(.015,.018,abs(distance_from_base-1.42)));
	}
	ALBEDO=paint*(1.+streak*.12+wear*.15+tooth*.085)*(1.-wet*.17);
	ROUGHNESS=clamp(.52+wear*.14+tooth*.12-wet*.17,.25,.76);
	METALLIC=.28;
}
