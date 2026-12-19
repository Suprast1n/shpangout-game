shader_type spatial;
render_mode diffuse_burley, specular_schlick_ggx;

// Швы, пятна и крупный наполнитель в метрах мира, без текстур.
uniform vec4 dry : source_color = vec4(0.37, 0.37, 0.33, 1.0);
uniform vec4 grime : source_color = vec4(0.19, 0.21, 0.19, 1.0);
uniform float joints = 0.75;
uniform vec2 slab_size = vec2(6.7, 3.2);
uniform float aggregate = 1.0;
varying vec3 world_pos;
varying vec3 world_normal;

float hash2(vec2 v) {
	return fract(sin(dot(v, vec2(127.1, 311.7))) * 43758.5453);
}
float noise2(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash2(i), hash2(i + vec2(1,0)), f.x),
		mix(hash2(i + vec2(0,1)), hash2(i + vec2(1,1)), f.x), f.y);
}
void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = MODEL_NORMAL_MATRIX * NORMAL;
}
void fragment() {
	// Верх читается в плоскости XZ, торцы и стенки — в своих плоскостях.
	vec3 axis = abs(world_normal);
	vec2 p = world_pos.xz;
	if (axis.y < max(axis.x, axis.z)) {
		p = axis.x > axis.z ? world_pos.zy : world_pos.xy;
	}
	vec2 panel = p / slab_size;
	panel.x += mod(floor(panel.y), 2.0) * 0.5;
	vec2 edge = min(fract(panel), 1.0 - fract(panel));
	float d = min(edge.x * slab_size.x, edge.y * slab_size.y);
	float seam = 1.0 - smoothstep(0.009, 0.048 + length(fwidth(p)) * 0.19, d);
	float stain = smoothstep(0.39, 0.83, noise2(p * 0.34) * 0.7 + noise2(p * 0.91) * 0.3);
	float grain = (hash2(floor(p * 28.0)) - 0.5) * (1.0 - smoothstep(0.03,0.12,length(fwidth(p))));
	float fade = 1.0 - smoothstep(0.12, 0.8, length(fwidth(p)));
	vec3 stone = mix(dry.rgb, grime.rgb, stain * 0.59 + seam * fade * joints * 0.33);
	float pores = (noise2(p * 8.0) - 0.5) * 0.10 * max(0.0, aggregate - 1.0)
		* (1.0 - smoothstep(0.06, 0.42, length(fwidth(p))));
	ALBEDO = stone * (0.87 + hash2(floor(panel)) * 0.13 + grain * 0.14 * aggregate + pores);
	ROUGHNESS = 0.96 - stain * 0.23;
	SPECULAR = 0.23;
}
