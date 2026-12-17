// Обшивка поверх единого меша. Координаты в метрах, без объектов на каждую заклёпку.
// Стыки соседних поясов сдвинуты на пол-листа. Швы и шляпки фильтруются при отдалении.
uniform bool riveted_steel = false;

float rim_distance(float v, float period) {
	return abs(fract(v / period + 0.5) - 0.5) * period;
}

float plate_band(float distance_m, float width, float footprint) {
	return (1.0 - smoothstep(max(width - footprint, 0.0), width + footprint, distance_m))
		* (1.0 - smoothstep(width * 2.0, width * 8.0, footprint));
}

vec3 riveted_plate(vec2 p) {
	const float sheet_length = 6.0;
	const float strake_width = 1.65;
	const float rivet_pitch = 0.18;
	float row = floor(p.y / strake_width);
	float x = p.x + mod(row, 2.0) * (sheet_length * 0.5);
	vec2 pixel = max(fwidth(p), vec2(0.001));
	float edge_x = rim_distance(x, sheet_length);
	float edge_y = rim_distance(p.y, strake_width);
	float seam = max(plate_band(edge_x, 0.025, pixel.x),
		plate_band(edge_y, 0.025, pixel.y));
	float lap_y = min(rim_distance(p.y - 0.055, strake_width),
		rim_distance(p.y + 0.055, strake_width));
	float butt_x = min(rim_distance(x - 0.055, sheet_length),
		rim_distance(x + 0.055, sheet_length));
	float rivet_dist = min(length(vec2(lap_y, rim_distance(p.x, rivet_pitch))),
		length(vec2(butt_x, rim_distance(p.y, rivet_pitch))));
	float rivet = plate_band(rivet_dist, 0.020, max(pixel.x, pixel.y));
	float plate = mod(floor(x / sheet_length) + row * 2.0, 3.0) - 1.0;
	return vec3(plate, seam, rivet);
}

vec3 steel_cladding(vec3 base, vec3 point, vec3 local_normal) {
	// Проекция на борт, днище и торцы с плавным переходом на скуле.
	vec3 weights = pow(abs(normalize(local_normal)), vec3(10.0));
	weights /= max(dot(weights, vec3(1.0)), 0.001);
	vec3 marks = riveted_plate(point.yz) * weights.x
		+ riveted_plate(point.xy) * weights.z
		+ riveted_plate(point.xz) * weights.y;
	return base * (1.0 + marks.x * 0.065 - marks.y * 0.52)
		+ vec3(0.32, 0.36, 0.40) * marks.z;
}
