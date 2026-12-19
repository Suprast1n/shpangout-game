shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx, cull_disabled;

// Грунт в мировом масштабе: колеи и гравий не растягиваются с размером верфи.
uniform float coast = 0.0;
uniform float lane_center = 0.0;
uniform float quay_depth = 0.0;
uniform vec2 quay_span = vec2(0.0, 1.0);
uniform bool packed_pad = false;
uniform int patch_count = 0;
uniform vec4 patches[8];
varying vec3 world_p;

float hash21(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}
float noise2(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash21(i), hash21(i + vec2(1.0, 0.0)), f.x),
		mix(hash21(i + vec2(0.0, 1.0)), hash21(i + 1.0), f.x), f.y);
}

void vertex() {
	world_p = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}
void fragment() {
	vec2 p = world_p.xz;
	float broad = noise2(p * 0.049);
	float mud = noise2(p * 0.18) * 0.61 + noise2(p * 0.82) * 0.39;
	float detail = noise2(p * 3.2);
	float footprint = dot(abs(dFdx(p)) + abs(dFdy(p)),vec2(0.5));
	float close = 1.0 - smoothstep(0.04, 0.22, footprint);
	vec2 grit = p * 13.0;
	vec2 tile = floor(grit);
	float g0 = hash21(tile);
	float g1 = hash21(tile + vec2(8.7, 4.2));
	vec2 shape = (fract(grit) - mix(vec2(0.28), vec2(0.72), vec2(g0,g1))) * vec2(0.83,1.22);
	float stone = (1.0 - smoothstep(0.14, 0.30, length(shape))) * smoothstep(0.59, 0.87, g0) * close;
	float granules = (g1 - 0.5) * close;
	float side = p.y - lane_center;
	float along = p.x;
	if (quay_depth > 0.0) {
		float f = clamp((p.y - quay_span.x) / (quay_span.y - quay_span.x), 0.0, 1.0);
		float edge = coast + mix(3.0,quay_depth*0.16,f*f) + sin(f*3.9)*quay_depth*0.08;
		side = p.x - edge - 5.7;
		along = p.y;
	}
	side += (noise2(vec2(along * 0.071, 2.75)) - 0.5) * 1.85;
	float road = (1.0-smoothstep(1.5, 4.3, abs(side) + mud * 0.91));
	float ruts = 1.0 - smoothstep(0.075,0.22,abs(abs(side) - 0.81 + detail * 0.15));
	ruts *= smoothstep(0.25, 0.64, noise2(vec2(along * 0.32, side * 0.68)));
	float packed = packed_pad ? 1.0 : road;
	float damp = smoothstep(0.40, 0.78, mud * 0.68 + broad * 0.32 + ruts * 0.13);
	vec3 clay = mix(vec3(0.153,0.116,0.080),vec3(0.257,0.208,0.149),0.33*broad+0.67*detail);
	vec3 gravel = mix(vec3(0.145,0.136,0.117),vec3(0.253,0.230,0.179),mud*0.28+detail*0.72);
	vec3 color = mix(clay,gravel,packed*0.87);
	color = mix(color, vec3(0.103,0.078,0.056), damp*0.51 + ruts * 0.22);
	color += (vec3(0.108,0.098,0.085)*stone + vec3(0.047)*granules) * (0.50 + packed*0.50);
	float green = 0.0;
	for (int i = 0; i < patch_count; i++) {
		float q = length((p - patches[i].xy)/patches[i].zw);
		green = max(green,1.0 - smoothstep(0.62,1.14,q + (mud-0.5)*0.63 + (detail-0.5)*0.18));
	}
	float moss = smoothstep(0.67,0.87,broad * 0.73 + mud * 0.27) * 0.23;
	green = max(green,moss) * (1.0-packed);
	vec3 grass = mix(vec3(0.069,0.085,0.040),vec3(0.167,0.180,0.075),mud*0.42+detail*0.58);
	ALBEDO = mix(color,grass,green * (0.64 + detail*0.20));
	ROUGHNESS = clamp(0.94 - damp*0.18 + green*0.08,0.72,0.99);
	SPECULAR = 0.20 + damp*0.075;
}
