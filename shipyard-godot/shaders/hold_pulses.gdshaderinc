// xy — место удара на настиле в СК корпуса, z — амплитуда, w — время.
uniform vec4 hold_pulses[8];

// xy — наклон нормали, z — блеск брызг, w — освещённая кромка волны.
// Никакого смещения вершин или изменения запаса воды.
vec4 hold_rings(vec2 p, float time) {
	vec4 result = vec4(0.0);
	for (int i=0; i<8; i++) {
		vec4 src = hold_pulses[i];
		if (src.z<=0.0) { break; }
		float age = time-src.w;
		vec2 delta = p-src.xy;
		float r = length(delta);
		float energy = src.z*(1.0-smoothstep(0.12,1.65,age));
		float front = r-0.09-0.69*age;
		float pulse = energy*exp(-front*front*155.0-1.6*r);
		result.xy += delta/max(r,0.03)*sin(front*63.0)*pulse*0.22;
		result.z = max(result.z, energy*(1.0-smoothstep(0.13,0.26+0.23*age,r)));
		result.w += pulse*pow(max(0.0,cos(front*63.0)),4.0);
	}
	return result;
}
