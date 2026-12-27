shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled, blend_mix;

// Одна текстура шума на весь шлейф. Время строго из рейса, включая паузу.
uniform sampler2D eddies : repeat_enable, filter_linear_mipmap;
varying vec4 cloud;
void vertex() {
	cloud = INSTANCE_CUSTOM;
	vec3 center = MODELVIEW_MATRIX[3].xyz;
	float width = length(MODELVIEW_MATRIX[0].xyz);
	POSITION = PROJECTION_MATRIX * vec4(center + vec3(VERTEX.xy * width * vec2(1.,1.+1.45*cloud.w*(1.-smoothstep(0.,0.22,cloud.x))), 0.), 1.);
}

void fragment() {
	vec2 q = UV * 2. - 1.;
	float life = cloud.x;
	float steam = cloud.w;
	float theta = cloud.y * 6.283185 + 1.4 * life;
	vec2 p = mat2(vec2(cos(theta),sin(theta)),vec2(-sin(theta),cos(theta))) * q;
	vec2 uv = p * 0.39 + vec2(cloud.y,life * 0.26);
	float swirl = texture(eddies,uv).r;
	float detail = texture(eddies,uv * 2.27 + swirl * 0.37).r;
	float mass = swirl * 0.68 + detail * 0.32;
	float r = length(q) + (0.5 - mass) * 0.66;
	float opacity = (1. - smoothstep(0.13,0.93,r)) * smoothstep(0.03,0.94,mass);
	float side = 0.5 + 0.5 * q.y;
	vec3 ash = mix(vec3(0.105,0.098,0.095),vec3(0.55,0.53,0.51),
		clamp(mass * 0.68 - side * 0.18 + life * 0.35,0.,1.));
	vec3 vapor = mix(vec3(0.74,0.81,0.85),vec3(1.),mass);
	vec3 tint = mix(ash,vapor,steam);
	ALBEDO = OUTPUT_IS_SRGB ? tint : pow(tint,vec3(2.2));
	ALPHA = cloud.z * opacity;
}
