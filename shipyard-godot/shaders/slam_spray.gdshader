shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled, blend_mix;

varying vec4 spray_tint;
void vertex() {
	// Fixed world positions, but the small droplet sprites face either camera.
	vec3 center = MODELVIEW_MATRIX[3].xyz;
	vec2 size = vec2(length(MODELVIEW_MATRIX[0].xyz), length(MODELVIEW_MATRIX[1].xyz));
	POSITION = PROJECTION_MATRIX * vec4(center + vec3(VERTEX.xy * size, 0.0), 1.0);
	spray_tint = COLOR;
}

void fragment() {
	vec2 at = UV * 2.0 - 1.0;
	float tapered = length(vec2(at.x * (0.95 + 0.35 * at.y), at.y));
	float edge = 1.0 - smoothstep(0.17, 0.97, tapered);
	float core = 1.0 - smoothstep(0.02, 0.57, tapered + 0.13 * at.y);
	ALBEDO = spray_tint.rgb * (0.86 + 0.14 * core);
	ALPHA = spray_tint.a * edge;
}
