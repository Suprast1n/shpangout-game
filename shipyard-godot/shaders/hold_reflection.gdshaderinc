// Короткий отражённый луч в буфере непрозрачных деталей трюма.
// Вне кадра и в пикселях неба возвращаем нулевую достоверность.
vec4 hold_reflection(sampler2D depths, sampler2D scene_color, vec3 origin, vec3 ray,
		mat4 projection, mat4 inv_projection, mat3 view_to_hull, vec3 p) {
	float step_len = 0.045;
	float dist = step_len;
	float near_hit = 0.0;
	float far_hit = 0.0;
	for (int i=0; i<12; i++) {
		vec3 sample_p = origin+ray*dist;
		vec4 clip = projection*vec4(sample_p,1.0);
		vec2 uv = 0.5+0.5*clip.xy/max(clip.w,0.00001);
		if (clip.w<=0.0 || any(lessThan(uv,vec2(0.0))) || any(greaterThan(uv,vec2(1.0)))) { break; }
		float raw = textureLod(depths,uv,0.0).r;
		vec3 hit = sea_view_position(uv,raw,inv_projection);
		if (raw>0.000001 && hit.z>=sample_p.z) {
			far_hit = dist;
			break;
		}
		near_hit = dist;
		step_len *= 1.31;
		dist += step_len;
	}
	if (far_hit<=0.0) { return vec4(0.0); }
	// Уточняем до ближнего ребра, чтобы заклёпки и стыки не двоились.
	for (int i=0; i<4; i++) {
		dist = 0.5*(near_hit+far_hit);
		vec3 sample_p = origin+ray*dist;
		vec4 clip = projection*vec4(sample_p,1.0);
		vec2 uv = 0.5+0.5*clip.xy/clip.w;
		float raw = textureLod(depths,uv,0.0).r;
		if (raw>0.000001 && sea_view_position(uv,raw,inv_projection).z>=sample_p.z) {
			far_hit = dist;
		} else {
			near_hit = dist;
		}
	}
	vec4 clip = projection*vec4(origin+ray*far_hit,1.0);
	vec2 uv = 0.5+0.5*clip.xy/clip.w;
	vec3 hit = sea_view_position(uv,textureLod(depths,uv,0.0).r,inv_projection);
	vec3 q = p+view_to_hull*(hit-origin);
	if (q.y<=p.y+0.004 || q.y>=loft_max.y || !loft_contains(mix(q,p,0.03))) { return vec4(0.0); }
	vec2 margin = min(uv,1.0-uv);
	float fade = smoothstep(0.0,0.05,min(margin.x,margin.y))*(1.0-smoothstep(1.2,3.0,far_hit));
	return vec4(textureLod(scene_color,uv,0.0).rgb,fade);
}
