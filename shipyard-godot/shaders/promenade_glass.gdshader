shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled;

uniform float etched : hint_range(0.0, 1.0) = 0.0;

void fragment() {
	float view_angle = clamp(abs(dot(normalize(NORMAL), normalize(VIEW))), 0.0, 1.0);
	float grazing = pow(1.0 - view_angle, 3.0);
	vec2 p = UV - 0.5;
	float diamond = abs(p.x) * 2.8 + abs(p.y) * 2.0;
	float border = 1.0 - smoothstep(0.008, 0.027, abs(diamond - 0.49));
	float center = 1.0 - smoothstep(0.028, 0.054, length(p * vec2(1.0, 0.68)));
	float pattern = max(border, center) * etched;
	ALBEDO = mix(vec3(0.22, 0.38, 0.44), vec3(0.73, 0.80, 0.80), pattern);
	ALPHA = clamp(0.07 + 0.33 * grazing + 0.33 * pattern, 0.0, 0.64);
	ROUGHNESS = 0.11 + 0.44 * pattern;
	METALLIC = 0.34;
	SPECULAR = 0.74;
}
