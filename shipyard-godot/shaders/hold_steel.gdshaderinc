#include "res://shaders/hold_pulses.gdshaderinc"
uniform bool hold_floor = false;
uniform float sim_time = 0.0;

float plate_grain(vec2 p) {
	vec3 q = fract(vec3(p.xyx)*vec3(0.1031,0.1030,0.0973));
	q += dot(q,q.yzx+33.33);
	return fract((q.x+q.y)*q.z);
}

float deck_noise(vec2 p) {
	vec2 f = fract(p);
	vec2 i = floor(p);
	f = f*f*(3.0-2.0*f);
	return mix(mix(plate_grain(i),plate_grain(i+vec2(1,0)),f.x),
		mix(plate_grain(i+vec2(0,1)),plate_grain(i+vec2(1,1)),f.x),f.y);
}

// Листы, утопленные стыки, износ и рифление в масштабе настила.
vec3 hold_plate(vec2 p, out float relief) {
	float px = max(length(fwidth(p))*0.6,0.0001);
	vec2 size = vec2(2.4,0.9);
	vec2 plate = floor(p/size);
	vec2 edge = abs(fract(p/size+0.5)-0.5)*size;
	float d = min(edge.x,edge.y);
	float seam = (1.0-smoothstep(0.002,0.004+px,d))*(1.0-smoothstep(0.006,0.04,px));
	float wear = deck_noise(p*vec2(7.0,12.0))*0.6+deck_noise(p*vec2(27.0,93.0))*0.4;
	float oxide = smoothstep(0.36,0.85,deck_noise(p*3.0)+0.4*wear-0.18)*exp(-d*19.0);
	float grain = deck_noise(p*vec2(92.0,268.0))-0.5;
	vec2 tile = p/0.058;
	vec2 v = fract(tile)-0.5;
	v.y *= mod(floor(tile.x)+floor(tile.y),2.0)*2.0-1.0;
	float rib = length(vec2((v.x+v.y)*0.20,v.x-v.y));
	float tread = (1.0-smoothstep(0.045,0.107+px*10.0,rib))*(1.0-smoothstep(0.003,0.012,px))*smoothstep(0.012,0.025,d);
	relief = 0.0015*tread-0.002*seam+grain*0.00017;
	vec3 steel = mix(vec3(0.077,0.083,0.087),vec3(0.173,0.166,0.143),wear);
	steel *= 0.84+0.27*plate_grain(plate)+0.26*grain;
	return mix(steel,vec3(0.19,0.081,0.029),oxide*0.85)*(1.0-0.82*seam)+vec3(0.048*tread);
}
