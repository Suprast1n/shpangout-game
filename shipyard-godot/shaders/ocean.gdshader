// Спектр и модельное время приходят из Rust. Оси судна (X,Y,Z) = Godot (x,-z,y).
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

uniform int wave_count = 0;
uniform vec4 waves_a[32];
uniform vec4 waves_b[32];
uniform float sim_time = 0.0;
uniform float height_scale = 1.0;
uniform float amplitude = 0.0;
uniform float wavelength = 40.0;
uniform float phase = 0.0;
uniform vec4 deep_color : source_color = vec4(0.02, 0.10, 0.18, 1.0);
uniform vec4 shallow_color : source_color = vec4(0.10, 0.30, 0.42, 1.0);

varying float wave_height;

void vertex() {
	float h = 0.0;
	vec3 normal = vec3(0.0, 1.0, 0.0);
	if (wave_count > 0) {
		vec2 point = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
		vec2 offset = vec2(0.0);
		for (int i = 0; i < wave_count; i++) {
			vec4 a = waves_a[i];
			vec4 b = waves_b[i];
			vec2 dir = vec2(a.x, -a.y);
			float psi = b.x * dot(point, dir) - b.y * sim_time + b.z;
			float s = a.z * sin(psi);
			float c = a.z * cos(psi);
			h += c;
			offset += dir * (a.w * s);
			normal.xz += dir * (b.x * s);
			normal.y += a.w * b.x * c;
		}
		VERTEX.xz += offset;
	} else {
		float k = 6.28318530718 / max(wavelength, 0.0001);
		float psi = k * VERTEX.x + phase;
		h = amplitude * cos(psi);
		normal.x = k * amplitude * sin(psi);
	}
	VERTEX.y += h;
	wave_height = h;
	NORMAL = normalize(normal);
}

void fragment() {
	float a = max(wave_count > 0 ? height_scale : amplitude, 0.0001);
	float crest = clamp(wave_height / a * 0.5 + 0.5, 0.0, 1.0);
	ALBEDO = mix(deep_color.rgb, shallow_color.rgb, crest * 0.6);
	ROUGHNESS = 0.12;
	METALLIC = 0.0;
	SPECULAR = 0.5;
}
