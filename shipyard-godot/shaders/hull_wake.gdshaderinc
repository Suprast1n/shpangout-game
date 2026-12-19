// След рисуется прямо на смещённой поверхности моря, без второго меша и z-fighting.
uniform vec2 wake_origin;
uniform vec2 wake_heading = vec2(1.0,0.0);
uniform vec2 wake_hull;
uniform float wake_speed = 0.0;
uniform float wake_strength = 0.0;
uniform float wake_time = 0.0;
uniform float wake_coast = 10000000.0;

float wake_hash(vec2 p) {
	vec3 q = fract(vec3(p.xyx)*0.1031);
	q += dot(q,q.yzx+33.33);
	return fract((q.x+q.y)*q.z);
}

float wake_noise(vec2 p) {
	vec2 i=floor(p);
	vec2 f=fract(p);
	f=f*f*(3.0-2.0*f);
	return mix(mix(wake_hash(i),wake_hash(i+vec2(1,0)),f.x),
	           mix(wake_hash(i+vec2(0,1)),wake_hash(i+vec2(1,1)),f.x),f.y);
}

// x: пена, y: возмущённые гребни. Возникают у ведущей оконечности,
// расходятся по бортам и постепенно гаснут далеко за корпусом.
vec2 hull_wake(vec2 point) {
	vec2 p=point-wake_origin;
	float x=dot(p,wake_heading);
	float y=abs(dot(p,vec2(-wake_heading.y,wake_heading.x)));
	float length_m=wake_hull.x;
	float beam=wake_hull.y;
	float head=length_m*0.5;
	float runout=clamp(0.34*length_m+1.6*beam+2.8*wake_speed,8.0,115.0);
	float detail=max(length(fwidth(point)),0.0001);
	float scale=clamp(0.12*beam+0.12*wake_speed,0.65,4.0);
	float d=head-x;
	float tail=-x-head;
	if (d < -3.2*scale || tail > runout || y > beam+0.5*(length_m+runout)+5.0*scale) {
		return vec2(0.0);
	}
	float chop=wake_noise(vec2(x/(2.2*scale)+wake_time*0.7,y/scale));
	float grain=wake_noise(vec2(x*1.6+wake_time*1.4,y*2.7));
	grain=mix(grain,0.50,smoothstep(0.18,0.65,detail));
	float flecks=smoothstep(0.18,0.87,chop*0.66+grain*0.34);

	// Плечи носовой волны обтекают борт. Тонкие ответвления образуют V.
	float front=clamp(d,0.0,length_m)/max(length_m,0.1);
	float flank=beam*0.5*pow(max(0.0,sin(front*3.141593)),0.62);
	float side_wave=beam*0.5*smoothstep(0.0,0.24,front)+max(d,0.0)*0.13;
	float crest_width=scale*(0.8+0.48*chop);
	float lead=(1.0-smoothstep(0.15*scale,2.4*scale,abs(y-flank)))
		*exp(-abs(d)/(scale*4.4))*smoothstep(-2.2*scale,0.6*scale,d);
	float arm=1.0-smoothstep(0.18*scale,crest_width+detail*0.65,abs(y-side_wave));
	float second=1.0-smoothstep(0.1*scale,crest_width*0.82+detail*0.45,abs(y-side_wave-scale*2.0));
	float fade=smoothstep(0.0,1.3*scale,d)*(1.0-smoothstep(length_m*0.30,length_m+runout,d));
	float transom=smoothstep(-scale,0.9*scale,tail)*(1.0-smoothstep(runout*0.13,runout,tail));
	float churn_width=0.30*beam+max(0.0,tail)*0.09+0.65*scale;
	float churn=transom*(1.0-smoothstep(churn_width*0.23,churn_width,y));
	float rings=0.5+0.5*cos((tail*0.72+y*0.43)/scale-wake_time*(1.2+wake_speed*0.15));
	rings=mix(rings,0.5,smoothstep(0.22,0.92,detail/scale));
	float foam=(lead*mix(0.86,0.23,bow_dims.w)+fade*arm*0.58+churn*(0.46+0.34*rings))*flecks;
	float ripple=fade*(arm*0.24+second*0.34)+churn*rings*0.28;
	return vec2(foam,ripple)*wake_strength;
}

// Струя может вспенить воду, даже когда обычного следа от хода нет.
uniform vec2 prop_origin;
uniform vec2 prop_axis = vec2(-1.0,0.0);
uniform vec2 prop_size;
uniform float prop_strength = 0.0;
uniform float prop_time = 0.0;

float prop_foam(vec2 point) {
	vec2 relative = point - prop_origin;
	float x = dot(relative,prop_axis);
	float y = dot(relative,vec2(-prop_axis.y,prop_axis.x));
	float length_m = prop_size.x;
	float diameter = prop_size.y;
	if (x <= 0.0 || x >= length_m || abs(y) > diameter * 3.0) {
		return 0.0;
	}
	float spread = diameter * 0.62 + x * 0.057;
	float outline = (1.0 - smoothstep(spread * 0.25,spread,abs(y)))
		* smoothstep(0.0,diameter*0.8,x)
		* (1.0-smoothstep(length_m*0.31,length_m,x));
	float bubbles = wake_noise(vec2((x-prop_time*2.7)/max(diameter*0.7,0.25),y/max(diameter*0.45,0.15)));
	float grains = wake_noise(vec2(x-prop_time*2.9,y)*3.2);
	grains = mix(grains,0.5,smoothstep(0.16,0.52,length(fwidth(point))));
	return prop_strength * outline * smoothstep(0.17,0.79,bubbles*0.65+0.35*grains);
}
