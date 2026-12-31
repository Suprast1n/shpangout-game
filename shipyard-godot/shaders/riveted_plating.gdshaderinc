// Обшивка поверх единого меша. Координаты в метрах, без объектов на каждую заклёпку.
// Стыки соседних поясов сдвинуты на пол-листа. Швы и шляпки фильтруются при отдалении.
uniform bool riveted_steel = false;
uniform float steel_wear = 0.0;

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
	float lap=max(plate_band(edge.x,0.036,px.x),plate_band(edge.y,0.036,px.y));
	float shoulder=max(plate_band(edge.x,0.066,px.x),plate_band(edge.y,0.066,px.y));
	// At middle distance keep the shape of the lap, not a row of false bolts.
	float mid_lap=shoulder*smoothstep(0.013,0.061,footprint);
	vec2 rv1=vec2((fract((p.x+0.075)/0.15+0.5)-0.5)*0.15,edge.y-0.052);
	vec2 rv2=vec2(edge.x-0.052,(fract((p.y+0.075)/0.15+0.5)-0.5)*0.15);
	vec2 rivet=dot(rv1,rv1)<dot(rv2,rv2)?rv1:rv2;
	float r=length(rivet);
	float head=plate_band(r,0.016,footprint);
	float dome=head*sqrt(max(0.0,1.0-r*r/0.000289));
	float contact=plate_band(r,0.022,footprint)-head;
	float variation=steel_hash(floor(q/sheet))-0.5;
	float cloud=steel_noise(p*vec2(2.0,3.0));
	float grain=steel_noise(p*vec2(17.0,120.0))*(1.0-smoothstep(0.002,0.014,footprint));
	float streak=steel_noise(p*vec2(32.0,1.3))*(1.0-smoothstep(0.008,0.05,footprint));
	float bead=plate_band(edge.x,0.009,px.x)*(0.65+0.25*cos(390.0*p.y)*(1.0-smoothstep(0.002,0.01,footprint)));
	float rim_light=clamp(dot(rivet,vec2(-0.62,0.78))/0.019,-0.75,0.75);
	float tone=1.0+variation*0.18+cloud*0.10+grain*0.105+streak*0.05
		-seam*0.45-lap*0.105-mid_lap*0.12-contact*0.39+head*(0.16+0.13*rim_light);
	return vec3(tone,0.009*dome+0.0038*bead-0.0026*seam+0.0014*lap+0.00034*grain,
		0.53+cloud*0.13+grain*0.14+variation*0.07-head*0.16+shoulder*0.026);
}
vec3 steel_cladding(vec3 base, vec3 point, vec3 local_normal,vec3 pos,float alloy,inout vec3 normal,inout float rough) {
	vec3 w=pow(abs(local_normal),vec3(12.0));
	w/=max(dot(w,vec3(1.0)),0.00001);
	vec3 m=riveted_plate(point.yz)*w.x+riveted_plate(point.xy)*w.z+riveted_plate(point.xz)*w.y;
	vec3 dx=dFdx(pos),dy=dFdy(pos);
	vec3 a=cross(dy,normal),b=cross(normal,dx);
	float det=dot(dx,a);
	vec3 slope=(dFdx(m.y)*a+dFdy(m.y)*b)*sign(det)/max(abs(det),1e-10);
	normal=normalize(normal-slope);
	rough=m.z;
	vec3 paint=base*m.x;
	if(steel_wear>0.0 && alloy<0.5) {
		vec2 p=vec2(point.x+point.y*0.37,point.z+point.y*0.11);
		float grain=steel_noise(p*vec2(60.0,12.0));
		float run=steel_noise(p*vec2(13.0,1.8));
		float bloom=steel_noise(p*3.0)+0.58*run+0.35*grain;
		float joint=clamp((0.93-m.x)*2.0,0.0,0.5);
		float rust=smoothstep(0.90,1.24,bloom+joint+steel_wear*0.84)*steel_wear;
		float scuff=smoothstep(0.32,0.47,steel_noise(p*vec2(3.0,165.0)))*steel_wear;
		paint=mix(paint,vec3(0.26),scuff*0.45);
		paint=mix(paint,mix(vec3(0.085,0.021,0.008),vec3(0.38,0.11,0.027),grain+0.5),rust);
		rough=mix(rough,0.91,rust);
	}
	return paint;
}

// Координаты UV2 заданы по исходным станциям и поясам. Метровую ширину
// кромки восстанавливаем из градиента на криволинейной поверхности.
vec3 shell_plate(vec3 base, vec3 point, vec3 axis, vec3 pos, float alloy, vec2 panel, inout vec3 normal, inout float rough) {
	vec3 dx = dFdx(pos), dy = dFdy(pos);
	vec3 a = cross(dy,normal), b = cross(normal,dx);
	float det = dot(dx,a);
	float scale = sign(det)/max(abs(det),1e-10);
	vec2 du = dFdx(panel), dv = dFdy(panel);
	vec2 grad = vec2(length(du.x*a+dv.x*b),length(du.y*a+dv.y*b))*abs(scale);
	vec2 size = 1./max(grad,vec2(.0001));
	vec2 edge = abs(fract(panel+.5)-.5)*size;
	vec2 px = min(vec2(1.),fwidth(panel)*size);
	// Торцевая заглушка или старый корпус без разметки.
	if (min(grad.x,grad.y)<.0001) {
		edge=vec2(1.);
	}
	float bevel = max(plate_band(edge.x,.019,px.x),plate_band(edge.y,.019,px.y));
	float joint = max(plate_band(edge.x,.0045,px.x),plate_band(edge.y,.0045,px.y));
	float lip = plate_band(edge.y,.046,px.y);
	float id = steel_hash(floor(panel)+vec2(4.,1.))-.5;
	vec2 p = vec2(point.x+.32*point.y,point.z+.53*point.y);
	float near_detail = 1.-smoothstep(.004,.028,length(fwidth(p)));
	float roll = steel_noise(p*vec2(.95,4.8));
	float mill = steel_noise(p*vec2(8.,146.))*near_detail;
	float fleck = steel_noise(p*vec2(84.,95.))*near_detail;
	float rain = steel_noise(p*vec2(16.,.66));
	float bloom = steel_noise(p*vec2(2.1,1.66)+rain*.07);
	float fade = steel_noise(p*vec2(.33,.56)+vec2(id,0.));
	float level = .99+.23*id+.13*roll+.082*mill+.1*fleck+.27*bloom+.18*fade+.12*rain;
	float relief = .00095*lip-.00155*joint-.00065*bevel+.00027*mill+.00016*fleck+.003*roll;
	normal = normalize(normal - (dFdx(relief)*a+dFdy(relief)*b)*scale);
	float grime = clamp(.45*joint+.16*bevel+.07*lip,0.,.75);
	vec3 coating = base*level*(1.-grime);
	float exposed = smoothstep(.19,.62,roll+fleck+mill+.3*bevel);
	rough=clamp(.54+.14*id+.18*fade+.19*mill+.12*rain+.1*joint-.09*exposed,.32,.88);
	if(alloy<.5){
		float rust = smoothstep(.33,.72,bloom+.5*rain+fleck*.32+grime*.72+steel_wear*.45);
		coating=mix(coating,vec3(.29,.32,.33),exposed*steel_wear*.18);
		coating=mix(coating,mix(vec3(.09,.033,.016),vec3(.34,.119,.037),.5+roll),rust*steel_wear);
		rough=mix(rough,.94,rust*steel_wear);
	}
	return coating;
}
