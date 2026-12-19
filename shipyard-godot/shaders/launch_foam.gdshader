shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled;

uniform float age = 0.0;
uniform float water_edge = 0.0;
varying vec3 world_point;

float hash21(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float noise21(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash21(i), hash21(i + vec2(1.0, 0.0)), f.x),
		mix(hash21(i + vec2(0.0, 1.0)), hash21(i + 1.0), f.x), f.y);
}

void vertex() {
	world_point = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	// На сушу пена не заходит; кольца деформируются в расходящийся след кормы.
	vec2 p = (UV - 0.5) * 2.0;
	float n = noise21(p * 12.0 - vec2(age * 0.5, 0.0));
	float fine = noise21(p * 44.0 + vec2(age * 1.3, age * 0.6));
	float r = length((p + vec2(0.13 * age, 0.0)) * vec2(1.17, 0.89));
	float outer = 0.10 + age * 0.77;
	float lip = 1.0 - smoothstep(0.017, 0.094, abs(r - outer + (n - 0.5) * 0.125));
	float wake = 1.0 - smoothstep(0.015, 0.11, abs(r - outer * 0.67 + (n - 0.5) * 0.19));
	float bubbles = 1.0 - smoothstep(0.05, 0.54, r / max(outer, 0.01));
	float broken = smoothstep(0.22, 0.68, mix(n, fine, 0.55));
	float sea = 1.0 - smoothstep(water_edge - 0.6, water_edge, world_point.x);
	float envelope = smoothstep(0.0, 0.05, age) * (1.0 - smoothstep(0.38, 1.0, age));
	float alpha = clamp(lip * 0.90 + wake * 0.50 + bubbles * 0.44, 0.0, 1.0);
	ALBEDO = mix(vec3(0.31, 0.55, 0.55), vec3(0.89, 0.96, 0.91), smoothstep(0.30, 0.73, fine + lip * 0.24));
	ALPHA = alpha * broken * envelope * sea;
}
