// Координаты станций и контрольные точки — те же, что у меша.
// Линейное сечение на данной X для визуальной границы моря и затопления.
uniform sampler2D loft_sections : filter_nearest, repeat_disable;
uniform int loft_frames = 0;
uniform int loft_points = 0;
uniform vec3 loft_min;
uniform vec3 loft_max;

// Маска задана на исходных обводах. Обратное отображение той же
// вмятины, что у листа и профилей, только внутри границ повреждения.
uniform sampler2D dent_field : filter_nearest, repeat_disable;
uniform int dent_count = 0;
uniform vec3 dent_low;
uniform vec3 dent_high;

vec3 loft_reference(vec3 point) {
	if (dent_count == 0 || any(lessThan(point,dent_low)) || any(greaterThan(point,dent_high))) {
		return point;
	}
	vec3 p = point;
	for (int step_idx = 0; step_idx < 4; step_idx++) {
		vec3 next_p = point;
		for (int i = 0; i < dent_count; i++) {
			vec4 c = texelFetch(dent_field,ivec2(0,i),0);
			vec3 delta = p-c.xyz;
			float w = 1.0-dot(delta,delta)/(c.w*c.w);
			if (w > 0.0) {
				vec4 n = texelFetch(dent_field,ivec2(1,i),0);
				next_p += n.xyz*(n.w*w*w);
			}
		}
		vec3 diff = next_p-p;
		p = next_p;
		if (dot(diff,diff) < 1e-10) { break; }
	}
	return p;
}

bool loft_contains(vec3 point) {
	vec3 local_point = loft_reference(point);
	if (any(lessThan(local_point,loft_min)) || any(greaterThan(local_point,loft_max))) {
		return false;
	}
	int a = 0;
	int b = loft_frames - 1;
	while (b - a > 1) {
		int mid = (a + b) / 2;
		float x = texelFetch(loft_sections,ivec2(0,mid),0).x;
		if (x <= local_point.x) { a = mid; }
		else { b = mid; }
	}
	float x0 = texelFetch(loft_sections,ivec2(0,a),0).x;
	float x1 = texelFetch(loft_sections,ivec2(0,b),0).x;
	float t = clamp((local_point.x-x0)/max(0.00001,x1-x0),0.0,1.0);
	// Соседние стороны делят вершину: два чтения текстуры на сторону
	// вместо четырёх. Диагонали, сечение и маска остаются прежними.
	vec2 first_a = texelFetch(loft_sections,ivec2(1,a),0).xy;
	vec2 first_b = texelFetch(loft_sections,ivec2(1,b),0).xy;
	vec2 aj = first_a;
	vec2 bj = first_b;
	bool inside = false;
	for (int j = 0; j < loft_points; j++) {
		// В лофте каждый квад разбит диагональю A_i → B_j. Сечение
		// треугольников состоит из двух отрезков, не из одного.
		vec2 ak = first_a;
		vec2 bk = first_b;
		if (j + 1 < loft_points) {
			ak = texelFetch(loft_sections,ivec2(j+2,a),0).xy;
			bk = texelFetch(loft_sections,ivec2(j+2,b),0).xy;
		}
		vec2 p = mix(aj,bj,t);
		vec2 mid = mix(aj,bk,t);
		vec2 q = mix(ak,bk,t);
		if ((p.x > local_point.y) != (mid.x > local_point.y)) {
			inside = inside != (local_point.z < mix(p.y,mid.y,(local_point.y-p.x)/(mid.x-p.x)));
		}
		if ((mid.x > local_point.y) != (q.x > local_point.y)) {
			inside = inside != (local_point.z < mix(mid.y,q.y,(local_point.y-mid.x)/(q.x-mid.x)));
		}
		aj = ak;
		bj = bk;
	}
	return inside;
}
