// Лист двусторонний. Просвет один и тот же в обычном виде и при осмотре.
uniform sampler2D breach_discs : filter_nearest, repeat_disable;
uniform int breach_count = 0;

bool cut_side(vec3 p) {
	for (int i=0; i<breach_count; i++) {
		vec4 slot = texelFetch(breach_discs,ivec2(i,0),0);
		vec3 d = p-slot.xyz;
		if (p.z*slot.z>0.0 && abs(d.z)<2.0*slot.w && dot(d.xy,d.xy)<slot.w*slot.w) {
			return true;
		}
	}
	return false;
}

// Локальные отрезки реальных швов. w первого конца — полуширина
// прохода, ноль отмечает накрытый пластырем участок.
uniform sampler2D opened_edges : filter_nearest, repeat_disable;
uniform int opened_edge_count = 0;
float plate_edge_damage(vec3 p) {
	float lip = 0.;
	for(int i=0; i<opened_edge_count; ++i) {
		vec4 start = texelFetch(opened_edges,ivec2(i,0),0);
		vec3 b = texelFetch(opened_edges,ivec2(i,1),0).xyz;
		vec3 e = b-start.xyz;
		float t = dot(p-start.xyz,e)/max(dot(e,e),1e-12);
		if (t<0. || t>1.) continue;
		float d = length(p-start.xyz-t*e);
		if(start.w<=0.) {
			if(d<.032) return -1.;
			continue;
		}
		if(d<start.w) discard;
		float rim=1.-smoothstep(.0,.009,d-start.w);
		lip=max(lip,rim);
	}
	return lip;
}
