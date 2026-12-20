// Маршрут и размеры пакета из TrafficWake; тот же профиль в физике ядра.
uniform vec4 traffic_path; // start X/Z, heading X/Z
uniform vec4 traffic_shape; // speed across, wavelength, packet half-width, maximum reach
uniform vec4 traffic_clock; // time local to the pass, source height, length and speed

float traffic_elevation(vec2 world) {
	vec2 delta = world-traffic_path.xy;
	vec2 heading = traffic_path.zw;
	float along = dot(delta,heading);
	float length_m = traffic_clock.z;
	float off = abs(dot(delta,vec2(-heading.y,heading.x)));
	if (along <= 0.0 || along >= length_m || off >= traffic_shape.w) {
		return 0.0;
	}
	float age = traffic_clock.x - along/traffic_clock.w;
	float phase = off-traffic_shape.x*age;
	if (age <= 0.0 || abs(phase) >= traffic_shape.z) {
		return 0.0;
	}
	float r = phase/traffic_shape.z;
	float envelope = 1.0-r*r;
	float source = smoothstep(0.0,14.0,along)*smoothstep(0.0,18.0,length_m-along);
	float side = smoothstep(3.0,9.0,off)*smoothstep(0.0,25.0,traffic_shape.w-off);
	return traffic_clock.y * source * side * sqrt(12.0/(12.0+off))
		* smoothstep(0.0,3.0,age) * envelope * envelope
		* cos(6.28318530718*phase/traffic_shape.y);
}
