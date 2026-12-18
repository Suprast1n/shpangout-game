// Обшивка поверх единого меша. Координаты в метрах, без объектов на каждую заклёпку.
// Стыки соседних поясов сдвинуты на пол-листа. Швы и шляпки фильтруются при отдалении.
uniform bool riveted_steel = false;

float rim_distance(float v, float period) {
	return abs(fract(v / period + 0.5) - 0.5) * period;
}

float plate_band(float distance_m, float width, float footprint) {
	return (1.0 - smoothstep(max(width - footprint, 0.0), width + footprint, distance_m))
		* (1.0 - smoothstep(width * 2.0, width * 8.0, footprint));
}

float steel_hash(vec2 p) {
	vec3 v = fract(p.xyx * vec3(0.1031,0.1030,0.0973));
	v += dot(v,v.yzx+33.33);
	return fract((v.x+v.y)*v.z);
}
float steel_noise(vec2 p) {
	vec2 i=floor(p), f=fract(p);
	f=f*f*(3.0-2.0*f);
	return mix(mix(steel_hash(i),steel_hash(i+vec2(1,0)),f.x),
		mix(steel_hash(i+vec2(0,1)),steel_hash(i+vec2(1)),f.x),f.y)-0.5;
}
// Relative tone, relief in metres and roughness.
vec3 riveted_plate(vec2 p) {
	vec2 sheet=vec2(6.0,1.65);
	float row=floor(p.y/sheet.y);
	vec2 q=p+vec2(mod(row,2.0)*3.0,0.0);
	vec2 edge=abs(fract(q/sheet+0.5)-0.5)*sheet;
	vec2 px=max(fwidth(p),vec2(0.0001));
	float footprint=max(px.x,px.y);
	float seam=max(plate_band(edge.x,0.006,px.x),plate_band(edge.y,0.006,px.y));
	float lap=max(plate_band(edge.x,0.028,px.x),plate_band(edge.y,0.028,px.y));
	float r=min(length(vec2(edge.y-0.052,rim_distance(p.x+0.075,0.15))),
		length(vec2(edge.x-0.052,rim_distance(p.y+0.075,0.15))));
	float head=plate_band(r,0.016,footprint);
	float dome=head*sqrt(max(0.0,1.0-r*r/0.000289));
	float contact=plate_band(r,0.022,footprint)-head;
	float variation=steel_hash(floor(q/sheet))-0.5;
	float cloud=steel_noise(p*vec2(2.0,3.0));
	float grain=steel_noise(p*vec2(17.0,120.0))*(1.0-smoothstep(0.002,0.014,footprint));
	float streak=steel_noise(p*vec2(32.0,1.3))*(1.0-smoothstep(0.008,0.05,footprint));
	float tone=1.0+variation*0.14+cloud*0.11+grain*0.13+streak*0.05
		-seam*0.53-lap*0.095-contact*0.36+head*0.16;
	return vec3(tone,0.008*dome-0.003*seam+0.001*lap+0.0004*grain,
		0.53+cloud*0.13+grain*0.14+variation*0.06-head*0.14);
}
vec3 steel_cladding(vec3 base, vec3 point, vec3 local_normal,vec3 pos,inout vec3 normal,inout float rough) {
	vec3 w=pow(abs(local_normal),vec3(12.0));
	w/=max(dot(w,vec3(1.0)),0.00001);
	vec3 m=riveted_plate(point.yz)*w.x+riveted_plate(point.xy)*w.z+riveted_plate(point.xz)*w.y;
	vec3 dx=dFdx(pos),dy=dFdy(pos);
	vec3 a=cross(dy,normal),b=cross(normal,dx);
	float det=dot(dx,a);
	vec3 slope=(dFdx(m.y)*a+dFdy(m.y)*b)*sign(det)/max(abs(det),1e-10);
	normal=normalize(normal-slope);
	rough=m.z;
	return base*m.x;
}
