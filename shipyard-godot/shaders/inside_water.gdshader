// Материал только для осмотра. Движение привязано ко времени симуляции.
shader_type spatial;
render_mode unshaded, cull_disabled, fog_disabled;

#include "res://shaders/loft_volume.gdshaderinc"

uniform float sim_time = 0.0;
uniform bool surface_only = true;
varying vec3 local;
varying float roof;

void vertex() {
	local = VERTEX;
	roof = step(0.999,NORMAL.y);
}

float hash2(vec2 point) {
	vec3 p = fract(point.xyx * vec3(0.1031,0.1030,0.0973));
	p += dot(p,p.yzx+33.33);
	return fract((p.x+p.y)*p.z);
}

float noise2(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f*f*(3.0-2.0*f);
	return mix(mix(hash2(i),hash2(i+vec2(1.0,0.0)),f.x),
	           mix(hash2(i+vec2(0.0,1.0)),hash2(i+vec2(1.0)),f.x),f.y);
}

void fragment() {
	bool weather_deck = UV.y >= 4.0;
	float kind = UV.y - (weather_deck ? 4.0 : 0.0);
	if (!weather_deck && loft_frames > 0 && !loft_contains(local)) { discard; }
	if (kind >= 1.5) {
		// Вытянутые полосы пены бегут от кромки к приёмнику.
		bool runoff = kind >= 4.0;
		float s = kind - (runoff ? 4.0 : 2.0);
		vec2 p = vec2(48.0*s, 4.0*UV.x - 6.0*sim_time);
		float foam = noise2(p)*0.63 + 0.37*noise2(p*vec2(2.4,1.75));
		float crest = 1.0-smoothstep(0.0,0.055,UV.x);
		ALBEDO = mix(vec3(0.026,0.40,0.64),vec3(0.8,0.99,1.0),
			clamp(0.68*crest+smoothstep(0.20,0.86,foam),0.0,1.0));
		if (runoff) {
			float side_fade = smoothstep(0.0,0.09,min(s,1.0-s));
			float tail = 1.0-smoothstep(0.36,1.0,UV.x);
			// Разбиваем слив на струйки, без полупрозрачной стенки между
			// морем и мокрым настилом.
			float coverage = side_fade*tail*mix(0.44,0.97,foam);
			if (hash2(floor(FRAGCOORD.xy)) > coverage) { discard; }
			ALBEDO = mix(vec3(0.079,0.27,0.32),vec3(0.67,0.83,0.85),
				smoothstep(0.28,0.84,foam));
		}
	} else if (kind > 0.5) {
		// Сухая часть сетки не должна перекрывать палубу.
		if (UV.x < 0.00025) { discard; }
		vec2 p = local.xz;
		float t = sim_time*0.6;
		float waves = 0.64*noise2(p*vec2(3.0,6.0)+vec2(t,-t))
			+ 0.36*noise2(p*vec2(7.0,13.0)+vec2(-t,2.0*t));
		float shine = smoothstep(0.68,0.89,waves);
		ALBEDO = mix(vec3(0.006,0.23,0.42),vec3(0.028,0.49,0.65),waves)
			+ vec3(0.16,0.25,0.26)*shine;
		if (weather_deck) {
			float threads = noise2(p*vec2(4.0,12.0)+vec2(-2.2*t,t));
			float foam = smoothstep(0.57,0.83,0.60*threads+0.40*waves);
			float edge = 1.0-smoothstep(0.008,0.09,UV.x);
			vec3 sheet = mix(vec3(0.035,0.16,0.23),vec3(0.085,0.33,0.39),waves);
			ALBEDO = mix(sheet,vec3(0.70,0.82,0.82),clamp(0.60*foam+0.20*edge,0.0,0.75));
		}
	} else {
		// В осмотре нужны боковые грани объёма, в обычном виде и при прогулке это не поверхность воды.
		if (surface_only) { discard; }
		// У заполненной до потолка ячейки нет свободной кромки на потолке.
		float depth = mix(max(0.0,UV.x),0.18,roof);
		float rim = 1.0 - smoothstep(0.0,max(0.035,fwidth(depth)*1.5),depth);
		vec3 body = mix(vec3(0.004,0.28,0.54),vec3(0.003,0.035,0.15),1.0-exp(-1.25*depth));
		ALBEDO = mix(body,vec3(0.45,0.98,1.0),rim);
	}
}
