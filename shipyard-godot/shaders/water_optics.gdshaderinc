// Вода с показателем преломления 1,333. Коэффициенты ослабления в 1/м.
const vec3 WATER_SIGMA = vec3(0.35,0.135,0.095);
const vec3 WATER_VOLUME = vec3(0.009,0.029,0.040);

float water_fresnel(float mu) {
	return 0.0204 + 0.9796 * pow(1.0-clamp(mu,0.0,1.0),5.0);
}

vec3 sea_view_position(vec2 uv, float depth, mat4 inverse_projection) {
#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	vec3 ndc = vec3(uv,depth) * 2.0 - 1.0;
#else
	vec3 ndc = vec3(uv * 2.0 - 1.0,depth);
#endif
	vec4 p = inverse_projection * vec4(ndc,1.0);
	return p.xyz / max(p.w, 0.000001);
}
