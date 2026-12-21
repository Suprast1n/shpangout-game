// Координаты станций и контрольные точки — те же, что у меша.
// Линейное сечение на данной X для визуальной границы моря и затопления.
uniform sampler2D loft_sections : filter_nearest, repeat_disable;
uniform int loft_frames = 0;
uniform int loft_points = 0;
uniform vec3 loft_min;
uniform vec3 loft_max;

bool loft_contains(vec3 local_point) {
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
