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
