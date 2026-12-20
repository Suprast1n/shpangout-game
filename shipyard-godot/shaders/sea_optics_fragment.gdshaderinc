		vec3 surf = VERTEX;
		vec3 normal = NORMAL;
		vec3 view = VIEW;
		vec2 uv = SCREEN_UV;
		float level = world_point.y;
		float rough = ROUGHNESS;
	// n=1.333: approximately 2% reflection head-on; Schlick interpolation at oblique angles.
	float mu = clamp(dot(normal,view),0.0,1.0);
	float fresnel = 0.0204 + 0.9796 * pow(1.0-mu,5.0);
	vec3 reflected = (INV_VIEW_MATRIX * vec4(reflect(-view,normal),0.0)).xyz;
	float elevation = max(0.0,reflected.y);
	float sky_mix = smoothstep(0.0,0.86,elevation);
	vec3 sky = mix(sea_sky_horizon.rgb,sea_sky_top.rgb,sky_mix);
	// A rough facet averages sky radiance over more directions. Sun glare
	// remains the light's microfacet term rather than another blue stripe.
	sky = mix(sky, (sea_sky_top.rgb + sea_sky_horizon.rgb) * 0.5, 0.24 * rough);
	vec3 volume = mix(vec3(0.009,0.029,0.040), vec3(0.024,0.052,0.042), water_turbidity);
	vec3 sigma = mix(vec3(0.35,0.135,0.095),vec3(0.46,0.235,0.28),water_turbidity);
	vec3 through = sea_light_level * volume;
	float raw = textureLod(sea_z,uv,0.0).r;
	if (raw > 0.000001 && mu > 0.09) {
		vec3 hit = sea_view_position(uv,raw,INV_PROJECTION_MATRIX);
		if (submerged_hit(hit,surf,level,INV_VIEW_MATRIX)) {
			vec2 sample_uv = uv;
			float path = length(hit-surf);
			// Project a short refracted ray only inside the same opaque scene
			// buffer. Reject any offset that lands on sky or dry geometry.
			vec3 ray = refract(-view,normal,1.0/1.333);
			vec4 bent = PROJECTION_MATRIX * vec4(surf + ray * min(6.0,path),1.0);
			vec2 displaced = uv + clamp(bent.xy/max(bent.w,0.001)*0.5+0.5-uv,vec2(-0.027),vec2(0.027));
			if (all(greaterThan(displaced,vec2(0.001))) && all(lessThan(displaced,vec2(0.999)))) {
				float rd = textureLod(sea_z,displaced,0.0).r;
				if (rd > 0.000001) {
					vec3 candidate = sea_view_position(displaced,rd,INV_PROJECTION_MATRIX);
					if (submerged_hit(candidate,surf,level,INV_VIEW_MATRIX) && length(candidate-hit)<max(0.75,min(4.0,path*0.4))) {
						sample_uv = displaced;
						path = length(candidate-surf);
					}
				}
			}
			// The longer the ray under water, the less light comes back.
			vec3 t = exp(-sigma * path);
			through = mix(through,textureLod(sea_scene,sample_uv,0.0).rgb,t);
		}
	}
	vec3 optical = mix(through,sky * sea_light_level,fresnel);
