shader_type spatial;
render_mode cull_disabled;

uniform float overcast : hint_range(0.0, 1.0) = 0.0;
varying vec2 world_xz;

void vertex() {
	world_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
}

float hash2(vec2 cell) {
	return fract(sin(dot(cell, vec2(127.1, 311.7))) * 43758.54);
}

float noise2(vec2 p) {
	vec2 i = floor(p);
	vec2 u = fract(p);
	u = u * u * (3.0 - 2.0 * u);
	return mix(mix(hash2(i), hash2(i + vec2(1.0, 0.0)), u.x),
		mix(hash2(i + vec2(0.0, 1.0)), hash2(i + 1.0), u.x), u.y);
}

void fragment() {
	vec2 p = world_xz;
	float phase = noise2(p * 0.060 + vec2(TIME * 0.022, -TIME * 0.019));
	float m = sin(dot(p, vec2(1.11, 0.59)) - TIME * 1.23 + phase * 7.0);
	float n = sin(dot(p, vec2(-0.74, 1.69)) - TIME * 1.67 - phase * 9.0);
	float q = sin(dot(p, vec2(2.85, -1.26)) - TIME * 2.08 + phase * 5.0);
	float footprint = max(fwidth(p.x), fwidth(p.y));
	float filtered = 1.0 - smoothstep(0.12, 0.78, footprint);
	vec3 normal = normalize(vec3(0.055 * (m + q * 0.45) * filtered,
		0.060 * (n + q * 0.32) * filtered, 1.0));
	NORMAL_MAP = normal * 0.5 + 0.5;
	float facing = max(dot(normalize(NORMAL), normalize(VIEW)), 0.0);
	float glancing = pow(1.0 - facing, 3.9);
	float mottling = noise2(p * 0.18 + vec2(-TIME * 0.09, TIME * 0.04));
	mottling = mix(mottling, 0.5, smoothstep(0.4, 4.0, footprint));
	vec3 deep = mix(vec3(0.019, 0.064, 0.104), vec3(0.034, 0.079, 0.090), overcast);
	vec3 rim = mix(vec3(0.19, 0.28, 0.34), vec3(0.30, 0.37, 0.40), overcast);
	ALBEDO = mix(deep * mix(0.82, 1.16, mottling), rim, glancing * 0.47);
	ROUGHNESS = 0.37 + 0.24 * overcast + 0.075 * mottling;
	SPECULAR = 0.58;
	METALLIC = 0.045;
}
