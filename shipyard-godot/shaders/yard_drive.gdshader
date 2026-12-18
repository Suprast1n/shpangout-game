shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

uniform vec2 size_m = vec2(7.5, 6.0);
uniform float variation = 0.0;
uniform vec4 shoulder : source_color = vec4(0.514, 0.510, 0.471, 1.0);
varying vec3 world_p;

float hash21(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float ground_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash21(i), hash21(i + vec2(1.0, 0.0)), f.x),
		mix(hash21(i + vec2(0.0, 1.0)), hash21(i + 1.0), f.x), f.y);
}

float puddle(vec2 p, vec2 center, vec2 radii, float ripple) {
	float edge = length((p - center) / radii) + ripple;
	return 1.0 - smoothstep(0.81, 1.08, edge);
}

void vertex() {
	world_p = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 uv = UV - 0.5;
	vec2 p = uv * size_m;
	float n = ground_noise(world_p.xz * 1.73);
	float fine = ground_noise(world_p.xz * 17.0);
	float lane = p.y + sin(p.x * 0.28 + variation) * 0.17;
	float wheel = abs(abs(lane) - 0.73);
	float edge = 1.0 - smoothstep(0.36, 0.495, max(abs(uv.x), abs(uv.y)));
	edge = clamp(edge + (n - 0.5) * 0.21 * sin(edge * 3.14159), 0.0, 1.0);
	float rut = (1.0 - smoothstep(0.042, 0.19, wheel)) * (0.50 + 0.50 * n);
	float zsign = variation < 0.5 ? -1.0 : 1.0;
	float damp = puddle(uv, vec2(-0.19, zsign * 0.25), vec2(0.21, 0.155), (n - 0.5) * 0.44);
	damp = max(damp, puddle(uv, vec2(0.21, -zsign * 0.12), vec2(0.17, 0.14), (n - 0.5) * 0.45));
	float wet = smoothstep(0.49, 0.90, damp);
	float rim = smoothstep(0.14, 0.64, damp) * (1.0 - wet);
	vec3 dry = mix(vec3(0.30, 0.29, 0.25), vec3(0.44, 0.41, 0.33), n * 0.59 + fine * 0.41);
	vec3 mud = mix(dry, vec3(0.21, 0.18, 0.13), max(rut * 0.82, rim * 0.82));
	vec3 surface = mix(mud, vec3(0.117, 0.143, 0.147) + vec3(0.023, 0.032, 0.036) * fine, wet * 0.90);
	ALBEDO = mix(shoulder.rgb, surface, edge);
	ROUGHNESS = mix(0.94, 0.16, wet);
	SPECULAR = mix(0.22, 0.48, wet);
	// Слабый холодный отблеск читается в Compatibility без SSR.
	EMISSION = vec3(0.030, 0.042, 0.047) * wet *
		pow(1.0 - abs(dot(normalize(NORMAL), normalize(VIEW))), 2.0);
}
