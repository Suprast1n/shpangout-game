#ifdef SEA_OPTICS
#include "res://shaders/sea_optics.gdshaderinc"
#endif

#include "res://shaders/loft_volume.gdshaderinc"
#include "res://shaders/bow_wave.gdshaderinc"
#include "res://shaders/hull_wake.gdshaderinc"
#include "res://shaders/traffic_wake.gdshaderinc"

uniform bool inspecting = false;
uniform bool yard_ripple = false;
uniform int wave_count = 0;
uniform vec4 waves_a[32];
uniform vec4 waves_b[32];
uniform float sim_time = 0.0;
uniform float height_scale = 1.0;
uniform float wind_chop : hint_range(0.0, 1.0) = 0.0;
uniform vec2 wind_axis = vec2(0.82, 0.5723635);
uniform float amplitude = 0.0;
uniform float wavelength = 40.0;
uniform float phase = 0.0;

// Вычисленное волновое поле: текстура хранит высоты в метрах, не цвет.
uniform sampler2D reactive_heightmap : filter_linear, repeat_disable;
uniform vec2 reactive_origin = vec2(0.0);
uniform float reactive_cell = 0.0;
uniform float reactive_side = 64.0;
uniform bool coupled_water = false;
uniform bool show_foam = true;
uniform bool depth_lines = false;

vec2 reactive_uv(vec2 world_xz) {
	return ((world_xz-reactive_origin)/reactive_cell + vec2(0.5)) / reactive_side;
}

bool reactive_inside(vec2 uv) {
	return all(greaterThan(uv,vec2(0.0))) && all(lessThan(uv,vec2(1.0)));
}

float reactive_sample(vec2 uv) {
	return textureLod(reactive_heightmap,uv,0.0).r;
}

// Высокое разрешение используется только возле судна. Та же карта
// участвует в плавучести в Rust; при выключенной пене геометрия не меняется.
uniform sampler2D detail_heightmap : filter_linear, repeat_disable;
uniform vec2 detail_origin = vec2(0.0);
uniform float detail_cell = 0.0;
uniform float detail_side = 128.0;

float detail_surface(vec2 at) {
	vec2 grid = (at - detail_origin) / detail_cell;
	if (any(lessThan(grid, vec2(0.0))) || any(greaterThanEqual(grid, vec2(detail_side-1.0)))) {
		return 0.0;
	}
	return textureLod(detail_heightmap, (grid + vec2(0.5)) / detail_side, 0.0).r;
}

uniform vec4 deep_color : source_color = vec4(0.02, 0.10, 0.18, 1.0);
uniform vec4 shallow_color : source_color = vec4(0.10, 0.30, 0.42, 1.0);

// Маска привязана к судну, а проверяются смещённые волнами пиксели моря.
uniform sampler2D ship_water_boxes : filter_nearest, repeat_disable;
uniform int ship_water_nodes = 0;
uniform mat4 ship_world_to_local;
varying vec3 world_point;
varying float wave_height;
varying vec3 sea_patches; // loose wind streaks, color variation, resolved crest steepness

uniform int slam_foam_count = 0;
uniform vec4 slam_foam_anchors[6]; // x, z, age, strength
uniform vec4 slam_foam_axes[6];    // outward xz, visual scale, reserved

// Aperiodic value noise, differentiated analytically for highlights.
vec2 chop_gradient(vec2 p) {
	vec2 cell = floor(p);
	vec2 f = fract(p);
	vec2 eased = f * f * (3.0 - 2.0 * f);
	float a = wake_hash(cell);
	float b = wake_hash(cell + vec2(1.0, 0.0));
	float c = wake_hash(cell + vec2(0.0, 1.0));
	float d = wake_hash(cell + vec2(1.0, 1.0));
	return vec2(mix(b-a,d-c,eased.y), mix(c-a,d-b,eased.x)) * (6.0 * f * (1.0-f));
}

vec2 surface_chop(vec2 q, float t, float pixel_m, float gust) {
	vec2 warp = vec2(sin(q.y*0.43+t*0.39), sin(q.x*0.38-t*0.29)) * 0.63;
	vec2 long_ripples = chop_gradient((q + warp - vec2(t*0.36,0.0)) * vec2(1.34,0.59));
	vec2 cross = vec2(q.x*0.51+q.y*0.86,q.y*0.51-q.x*0.86);
	vec2 fine = chop_gradient((cross+warp-vec2(t*0.25,0.0)) * vec2(3.2,1.51));
	fine = vec2(fine.x*0.51-fine.y*0.86,fine.x*0.86+fine.y*0.51);
	float mid_on = 1.0 - smoothstep(0.16,0.76,pixel_m);
	float fine_on = 1.0 - smoothstep(0.075,0.35,pixel_m);
	return (long_ripples*mid_on + fine*fine_on*0.43)
		* (0.32 + gust*0.88);
}

float rough_crest_foam(vec2 q, float crest, float steep, float gust, float pixel_m) {
	float forming = smoothstep(0.59,0.87,crest) * smoothstep(0.095,0.34,steep)
		* smoothstep(0.39,0.77,gust) * wind_chop;
	if (forming < 0.012) {
		return 0.0;
	}
	float run = wake_noise(q*vec2(0.89,0.31)-vec2(sim_time*0.30,0.0));
	float cells = wake_noise(q*vec2(3.4,2.1)-vec2(sim_time*0.49,0.0));
	cells = mix(cells,0.5,smoothstep(0.065,0.38,pixel_m));
	return forming * smoothstep(0.29,0.78,run*0.72+cells*0.28);
}

float impact_foam(vec2 p, float pixel_m) {
	float white = 0.0;
	for (int i = 0; i < slam_foam_count; i++) {
		vec4 hit = slam_foam_anchors[i];
		vec4 axis = slam_foam_axes[i];
		float t = hit.z;
		vec2 delta = p - hit.xy - axis.xy * t * axis.z * 0.74;
		float radius = axis.z * (0.50 + t * 1.18);
		float side = dot(delta, axis.xy);
		float ahead = dot(delta, vec2(-axis.y, axis.x));
		float r = length(vec2(side, ahead * 0.58)) / radius;
		if (r < 1.4) {
			float ragged = wake_noise(p / axis.z * 1.93 + vec2(float(i) * 3.17, t * 0.43));
			float grain = wake_noise(p * (8.3 / axis.z) + axis.xy * t * 0.95);
			grain = mix(grain, 0.5, smoothstep(0.08, 0.29, pixel_m / axis.z));
			float flecks = smoothstep(0.24, 0.76, 0.62 * ragged + 0.38 * grain);
			float lip = 1.0 - smoothstep(0.05, 0.29, abs(r - 0.78 + (ragged - 0.5) * 0.33));
			float core = 1.0 - smoothstep(0.18, 0.85, r);
			float fade = smoothstep(0.018, 0.13, t) * (1.0 - smoothstep(0.49, 2.4, t));
			white = max(white, hit.w * fade * flecks * (0.86 * lip + 0.61 * core));
		}
	}
	return min(0.89, white);
}

vec4 box_texel(int i) {
	return texelFetch(ship_water_boxes, ivec2(i % 256, i / 256), 0);
}

bool in_ship(vec3 p) {
	int i = 0;
	while (i < ship_water_nodes) {
		vec4 lo = box_texel(i * 2);
		vec3 hi = box_texel(i * 2 + 1).xyz;
		int next = int(lo.w);
		if (any(lessThan(p, lo.xyz)) || any(greaterThan(p, hi))) {
			i = next;
		} else {
			if (next == i + 1) {
				return true;
			}
			i += 1;
		}
	}
	return false;
}

void vertex() {
	float h = 0.0;
	float steep = 0.0;
	vec3 normal = vec3(0.0, 1.0, 0.0);
	vec2 point = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
	if (wave_count > 0) {
		vec2 offset = vec2(0.0);
		for (int i = 0; i < wave_count; i++) {
			vec4 a = waves_a[i];
			vec4 b = waves_b[i];
			vec2 dir = vec2(a.x, -a.y);
			float psi = b.x * dot(point, dir) - b.y * sim_time + b.z;
			float s = a.z * sin(psi);
			float c = a.z * cos(psi);
			h += c;
			offset += dir * (a.w * s);
			// Suppress the shortest crests in specular normals, not in displacement.
			float sparse = 1.0 - 0.78 * smoothstep(0.42, 1.75, b.x);
			normal.xz += dir * (b.x * s * sparse);
			normal.y += a.w * b.x * c * sparse;
			steep += b.x * c * sparse;
		}
		VERTEX.xz += offset;
	} else {
		float k = 6.28318530718 / max(wavelength, 0.0001);
		float psi = k * point.x + phase;
		h = amplitude * cos(psi);
		normal.x = k * amplitude * sin(psi);
	}
	if (!inspecting && traffic_clock.w > 0.0) {
		vec2 at = (MODEL_MATRIX * vec4(VERTEX,1.0)).xz;
		float wake_h = traffic_elevation(at);
		h += wake_h;
		if (abs(wake_h)>0.0001) {
			float xx = traffic_elevation(at+vec2(0.5,0.0))-wake_h;
			float zz = traffic_elevation(at+vec2(0.0,0.5))-wake_h;
			normal.xz -= vec2(xx,zz)*2.0;
		}
	}
	if (coupled_water && reactive_cell > 0.0) {
		vec2 uv = reactive_uv(point);
		if (reactive_inside(uv)) {
			h += reactive_sample(uv);
		}
	}
	if (coupled_water && detail_cell > 0.0) {
		h += detail_surface(point);
	}
	VERTEX.y += h;
	if (!coupled_water && !inspecting && reactive_cell > 0.0 && point.x < wake_coast) {
		vec2 world_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
		vec2 uv = reactive_uv(world_xz);
		if (reactive_inside(uv)) {
			VERTEX.y += reactive_sample(uv)*(1.0-smoothstep(wake_coast-1.6,wake_coast,world_xz.x));
		}
	}
	// Узкие гребни на небольшой лодке не могут быть точно представлены
	// грубой сеткой океана. Деталь добавляется нормалями в fragment().
	if (!coupled_water && !inspecting && bow_dims.w > 0.001 && bow_dims.x > 1.45 && point.x < wake_coast) {
		vec2 q = bow_coordinates(point);
		if (bow_local(q)) {
			VERTEX.y += bow_elevation(q,1.52)*smoothstep(1.45,3.3,bow_dims.x)
				*(1.0-smoothstep(wake_coast-1.6,wake_coast,point.x));
		}
	}
	wave_height = depth_lines ? VERTEX.y : h;
	world_point = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	vec2 across = vec2(-wind_axis.y,wind_axis.x);
	vec2 flow = vec2(dot(point,wind_axis),dot(point,across));
	float age = yard_ripple && !coupled_water ? TIME : sim_time;
	sea_patches = vec3(
		wake_noise(flow*vec2(0.021,0.119)-vec2(age*0.035,0.0))*0.72
			+wake_noise(flow*vec2(0.052,0.29)+vec2(13.71,-4.32))*0.28,
		wake_noise(point*0.063+vec2(9.3,1.1)),
		max(steep,0.0));
	NORMAL = normalize(normal);
	// В режиме осмотра море остаётся фоном и не перекрывает трюм.
	// В Godot 4.5 при обратной глубине дальняя плоскость соответствует 0.
	POSITION = PROJECTION_MATRIX * MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	if (inspecting) {
		POSITION.z = 0.000001 * POSITION.w;
	}
}

uniform float evening_grade : hint_range(0.0, 1.0) = 0.0;

void fragment() {
	if (!inspecting && (loft_frames > 0 || ship_water_nodes > 0)) {
		vec3 point = (ship_world_to_local * vec4(world_point, 1.0)).xyz;
		if (loft_frames > 0 ? loft_contains(point) : in_ship(point)) { discard; }
	}
	float a = max(wave_count > 0 ? height_scale : amplitude, coupled_water ? 0.65 : (traffic_clock.w > 0.0 ? 0.38 : 0.0001));
	float crest = clamp(wave_height / a * 0.5 + 0.5, 0.0, 1.0);
	ALBEDO = mix(deep_color.rgb, shallow_color.rgb, crest * 0.6);
	float luma = dot(ALBEDO, vec3(0.2126, 0.7152, 0.0722));
	ALBEDO = mix(ALBEDO, luma * vec3(0.81, 1.01, 1.09), 0.16);
	float pixel_m = length(fwidth(world_point.xz));
	vec3 up_view = (VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz;
	float far = 0.63 * smoothstep(14.0, 68.0, length(VERTEX));
	float unresolved = 0.71 * smoothstep(0.70, 5.0, pixel_m);
	NORMAL = normalize(mix(NORMAL, up_view, coupled_water ? unresolved : max(far, unresolved)));
	float t = yard_ripple && !coupled_water ? TIME : sim_time;
	vec2 across = vec2(-wind_axis.y,wind_axis.x);
	vec2 flow = vec2(dot(world_point.xz,wind_axis),dot(world_point.xz,across));
	float gust = smoothstep(0.29,0.70,sea_patches.x);
	vec2 ripples = surface_chop(flow,t,pixel_m,gust);
	if (coupled_water) {
		// Рябь встречается под разными углами и затихает пятнами.
		float extent = 1.0-smoothstep(0.45,2.1,pixel_m);
		vec2 windlets = chop_gradient((flow-vec2(0.49*t,0.12*t))*vec2(0.83,0.44));
		vec2 cross = vec2(0.8*flow.x+0.6*flow.y,0.8*flow.y-0.6*flow.x);
		vec2 crossing = chop_gradient((cross+vec2(0.14*t,0.32*t))*vec2(1.37,0.75));
		vec2 cross_slope = vec2(0.8*crossing.x-0.6*crossing.y,0.6*crossing.x+0.8*crossing.y);
		float texture_patch = smoothstep(0.22,0.76,sea_patches.y);
		ripples += (windlets+cross_slope*0.52)*extent*(0.28+gust*0.32+0.24*texture_patch);
	}
	vec2 slope = wind_axis*ripples.x + across*ripples.y;
	float choppy = yard_ripple ? 0.060 : mix(0.046,0.092,wind_chop);
	vec3 world_normal_delta = vec3(slope.x,0.0,slope.y)*choppy;
	NORMAL = normalize(NORMAL + (VIEW_MATRIX * vec4(world_normal_delta, 0.0)).xyz);
	float reactive_froth = 0.0;
	// Тот же профиль высот даёт уклон даже между крупными вершинами моря.
	if (reactive_cell > 0.0 && (coupled_water || (!inspecting && world_point.x < wake_coast))) {
		vec2 uv = reactive_uv(world_point.xz);
		if (reactive_inside(uv)) {
			float d = 0.5/reactive_side;
			vec2 ds = vec2(
				reactive_sample(uv + vec2(d,0)) - reactive_sample(uv - vec2(d,0)),
				reactive_sample(uv + vec2(0,d)) - reactive_sample(uv - vec2(0,d))
			) / reactive_cell;
			if (coupled_water && show_foam && !inspecting) {
				// Пена следует за крутым положительным гребнем общего поля,
				// а не за положением корпуса или порывами ветра.
				float elevation = reactive_sample(uv);
				float steepness = smoothstep(0.13,0.30,length(ds));
				float resolved = 1.0-smoothstep(0.8,3.0,pixel_m/reactive_cell);
				float breakup = smoothstep(0.38,0.77,wake_noise(world_point.xz*1.1));
				float breaking = smoothstep(0.035,0.14,elevation)*steepness*resolved;
				reactive_froth = breaking*mix(0.27,0.72,breakup);
			}
			ds *= (coupled_water ? 1.0 : 1.0-smoothstep(wake_coast-1.6,wake_coast,world_point.x))
				*(1.0-smoothstep(0.8,3.0,pixel_m/reactive_cell));
			NORMAL = normalize(NORMAL - (VIEW_MATRIX * vec4(ds.x,0.0,ds.y,0.0)).xyz);
		}
	}
	if (coupled_water && detail_cell > 0.0) {
		float d = 0.5 * detail_cell;
		vec2 at = world_point.xz;
		vec2 gradient = vec2(
			detail_surface(at + vec2(d, 0.0)) - detail_surface(at - vec2(d, 0.0)),
			detail_surface(at + vec2(0.0, d)) - detail_surface(at - vec2(0.0, d))
		) * (1.0 - smoothstep(0.8, 3.0, pixel_m / detail_cell)) / detail_cell;
		NORMAL = normalize(NORMAL - (VIEW_MATRIX * vec4(gradient.x, 0.0, gradient.y, 0.0)).xyz);
	}
	// Изолинии высоты на самой треугольной поверхности (через 5 см).
	if (depth_lines) {
		float level = abs(wave_height)*20.0;
		float dist = abs(fract(level + 0.5) - 0.5);
		float w = clamp(fwidth(level),0.015,0.45);
		float ink = (1.0-smoothstep(0.0,w,dist))*smoothstep(0.10,0.45,level);
		ALBEDO = mix(ALBEDO, wave_height > 0.0 ? vec3(0.28,0.78,0.87) : vec3(0.02,0.07,0.24),ink*0.68);
	}
#ifdef SEA_OPTICS
	// После этого места светлая доля материала может прийти только от пены.
	vec3 before_foam;
#endif
	float patches = (sea_patches.y - 0.5) * 0.18 + (gust - 0.5) * 0.21;
	ALBEDO *= 1.0 + patches;
	ALBEDO = mix(ALBEDO, ALBEDO*vec3(0.86,1.13,0.97),gust*0.40);
	ROUGHNESS = (yard_ripple ? 0.29 : 0.22) + gust*0.15;
	SPECULAR = yard_ripple ? 0.31 : mix(0.50,0.34,gust);
	if (coupled_water) {
		// Цвет неба берём из окружения Godot, не подкрашиваем воду
		// фиксированным голубым поверх закатного света.
		float broken_glint = clamp(gust*0.60+sea_patches.y*0.40,0.0,1.0);
		float folded = min(1.0,length(ripples));
		ROUGHNESS = 0.21 + 0.13*broken_glint + 0.045*folded + 0.05*wind_chop;
		SPECULAR = mix(0.30,0.20,broken_glint);
		// На расстоянии мелкие волны уже не разрешаются сеткой/пикселем.
		ROUGHNESS = max(ROUGHNESS,0.29*smoothstep(0.35,2.0,pixel_m));
	}
#ifdef SEA_OPTICS
	before_foam = ALBEDO;
#endif
	if (show_foam && !inspecting && wave_count > 0 && wind_chop > 0.1) {
		float white = rough_crest_foam(flow,crest,sea_patches.z,gust,pixel_m);
		ALBEDO = mix(ALBEDO,vec3(0.70,0.79,0.77), min(0.52,white*0.85));
		ROUGHNESS = mix(ROUGHNESS,0.62,white);
	}
	if (!coupled_water && show_foam && !inspecting && bow_dims.w > 0.001 && world_point.x < wake_coast) {
		vec2 q = bow_coordinates(world_point.xz);
		if (bow_local(q)) {
			float w = bow_dims.x;
			float resolved = 1.0-smoothstep(0.16,1.35,pixel_m/w);
			float coast_fade = 1.0-smoothstep(wake_coast-1.6,wake_coast,world_point.x);
			float e = max(0.04,0.15*w);
			float dx = (bow_elevation(q+vec2(e,0),1.0)-bow_elevation(q-vec2(e,0),1.0))/(2.0*e);
			float dy = (bow_elevation(q+vec2(0,e),1.0)-bow_elevation(q-vec2(0,e),1.0))/(2.0*e);
			vec2 ds = (-bow_heading*dx+vec2(-bow_heading.y,bow_heading.x)*dy)
				*resolved*coast_fade;
			NORMAL = normalize(NORMAL - (VIEW_MATRIX*vec4(ds.x,0.0,ds.y,0.0)).xyz);
			vec2 h = bow_profile(q,1.0);
			vec2 detail = vec2(q.x*1.56 + sim_time*2.00,abs(q.y)*3.02)/max(w,0.38);
			float streaks = wake_noise(detail)*0.61 + wake_noise(detail*2.35+1.6)*0.39;
			streaks = mix(streaks,0.52,1.0-resolved);
			float white = smoothstep(0.50,0.90,h.x)*smoothstep(0.31,0.76,streaks)
				*bow_dims.w*coast_fade;
			ALBEDO *= 1.0 + coast_fade*bow_dims.w*(0.29*h.x - 0.35*h.y);
			ALBEDO = mix(ALBEDO,vec3(0.66,0.78,0.77),min(0.65,white*0.88));
			float churn = clamp(0.55*h.x*bow_dims.w*coast_fade + 0.62*white,0.0,0.84);
			ROUGHNESS = mix(ROUGHNESS,0.61,churn);
			SPECULAR *= 1.0-0.58*churn;
		}
	}
	// Старое нарисованное V не должно поворачиваться вместе с общим полем.
	if (!coupled_water && show_foam && !inspecting && wake_strength > 0.001 && world_point.x < wake_coast) {
		vec2 trail = hull_wake(world_point.xz);
		trail *= 1.0-smoothstep(wake_coast-1.6,wake_coast,world_point.x);
		ALBEDO = mix(ALBEDO, vec3(0.52,0.73,0.74), clamp(trail.x+trail.y*0.28,0.0,0.8));
		ROUGHNESS = mix(ROUGHNESS,0.61,clamp(trail.x*1.1,0.0,1.0));
		SPECULAR *= 1.0-clamp(trail.x*0.60,0.0,0.48);
	}
	if (show_foam && !inspecting && prop_strength > 0.001 && world_point.x < wake_coast) {
		float froth = prop_foam(world_point.xz) * (1.0-smoothstep(wake_coast-1.6,wake_coast,world_point.x));
		ALBEDO = mix(ALBEDO,vec3(0.52,0.73,0.74),min(0.76,froth));
		ROUGHNESS = mix(ROUGHNESS,0.64,froth);
	}
	if (show_foam && !inspecting && slam_foam_count > 0) {
		float churn = impact_foam(world_point.xz, pixel_m);
		ALBEDO = mix(ALBEDO, vec3(0.69, 0.77, 0.76), churn);
		ROUGHNESS = mix(ROUGHNESS, 0.68, churn);
	}
	ALBEDO = mix(ALBEDO,vec3(0.78,0.88,0.88),reactive_froth);
	ROUGHNESS = mix(ROUGHNESS,0.62,reactive_froth);
	SPECULAR *= 1.0-0.60*reactive_froth;
#ifdef SEA_OPTICS
	if (!inspecting && !depth_lines && INV_VIEW_MATRIX[3].y >= world_point.y - 0.06) {
		// Вода — диэлектрик, а не иссиня-крашеная освещаемая сетка.
		vec3 lit_foam = ALBEDO;
		float foam_weight = clamp(length(max(lit_foam-before_foam,vec3(0.0))) * 0.83,0.0,0.85);
#include "res://shaders/sea_optics_fragment.gdshaderinc"
		EMISSION = optical * (1.0 - foam_weight);
		ALBEDO = mix(vec3(0.008,0.011,0.012),lit_foam,foam_weight);
		SPECULAR = mix(0.28,0.19,foam_weight);
	}
#else
	ALBEDO *= mix(vec3(1.0), vec3(0.67, 0.84, 1.0), evening_grade);
#endif
	METALLIC = 0.0;
}
