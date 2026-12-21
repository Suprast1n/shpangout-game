// Удерживаемый движением корпуса гребень и затухающее плечо. Только
// поверхность рендера, нет обратной связи с расчётом плавучести.
uniform vec2 bow_origin;
uniform vec2 bow_heading = vec2(1.0,0.0);
uniform vec4 bow_dims; // ширина, дальность, высота, огибающая по ходу
uniform vec2 bow_hull; // ширина по воде, полуширина у форштевня

vec2 bow_coordinates(vec2 p) {
	p -= bow_origin;
	return vec2(-dot(p,bow_heading),dot(p,vec2(-bow_heading.y,bow_heading.x)));
}

bool bow_local(vec2 q) {
	return q.x > -3.2*bow_dims.x && q.x < bow_dims.y
		&& abs(q.y) < bow_hull.x + 0.44*bow_dims.y + 3.2*bow_dims.x;
}

// x: гребень, y: следующая за гребнем впадина.
vec2 bow_profile(vec2 q, float broadening) {
	float w = bow_dims.x;
	float d = max(q.x,0.0);
	float flank = bow_hull.y + (bow_hull.x*0.46-bow_hull.y)
		*smoothstep(0.0,0.36*bow_dims.y,d) + d*0.28;
	float curve = (abs(q.y)-flank) / (w*broadening);
	float ahead = min(q.x,0.0)/w;
	float round_tip = exp(-1.6*ahead*ahead);
	float fade = (1.0-smoothstep(0.18,1.0,d/max(bow_dims.y,0.1))) * round_tip;
	float raised = exp(-1.6 * curve*curve);
	float after = curve - 1.55;
	return vec2(raised,0.35*exp(-1.1*after*after)) * fade;
}

float bow_elevation(vec2 q, float broadening) {
	vec2 h = bow_profile(q,broadening);
	return (h.x-h.y)*bow_dims.z*bow_dims.w;
}
