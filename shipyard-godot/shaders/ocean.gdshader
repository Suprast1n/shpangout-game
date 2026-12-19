// Спектр и модельное время приходят из Rust. Оси судна (X,Y,Z) = Godot (x,-z,y).
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

#include "res://shaders/loft_volume.gdshaderinc"
#include "res://shaders/hull_wake.gdshaderinc"

uniform bool inspecting = false;
uniform bool yard_ripple = false;
uniform int wave_count = 0;
uniform vec4 waves_a[32];
uniform vec4 waves_b[32];
uniform float sim_time = 0.0;
uniform float height_scale = 1.0;
uniform float amplitude = 0.0;
uniform float wavelength = 40.0;
uniform float phase = 0.0;
uniform vec4 deep_color : source_color = vec4(0.02, 0.10, 0.18, 1.0);
uniform vec4 shallow_color : source_color = vec4(0.10, 0.30, 0.42, 1.0);

// Маска привязана к судну, а проверяются смещённые волнами пиксели моря.
uniform sampler2D ship_water_boxes : filter_nearest, repeat_disable;
uniform int ship_water_nodes = 0;
uniform mat4 ship_world_to_local;
varying vec3 world_point;
varying float wave_height;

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
	vec3 normal = vec3(0.0, 1.0, 0.0);
	if (wave_count > 0) {
		vec2 point = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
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
			normal.xz += dir * (b.x * s);
			normal.y += a.w * b.x * c;
		}
		VERTEX.xz += offset;
	} else {
		float k = 6.28318530718 / max(wavelength, 0.0001);
		float psi = k * VERTEX.x + phase;
		h = amplitude * cos(psi);
		normal.x = k * amplitude * sin(psi);
	}
	VERTEX.y += h;
	wave_height = h;
	world_point = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	NORMAL = normalize(normal);
	// В режиме осмотра море остаётся фоном и не перекрывает трюм.
	// В Godot 4.5 при обратной глубине дальняя плоскость соответствует 0.
	POSITION = PROJECTION_MATRIX * MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	if (inspecting) {
		POSITION.z = 0.000001 * POSITION.w;
	}
}

void fragment() {
	if (!inspecting && (loft_frames > 0 || ship_water_nodes > 0)) {
		vec3 point = (ship_world_to_local * vec4(world_point, 1.0)).xyz;
		if (loft_frames > 0 ? loft_contains(point) : in_ship(point)) { discard; }
	}
	float a = max(wave_count > 0 ? height_scale : amplitude, 0.0001);
	float crest = clamp(wave_height / a * 0.5 + 0.5, 0.0, 1.0);
	ALBEDO = mix(deep_color.rgb, shallow_color.rgb, crest * 0.6);
	ROUGHNESS = 0.12;
	SPECULAR = 0.5;
	if (yard_ripple) {
		// Только блики: фиксированный уровень воды и волны ядра прежние.
		float r = sin(dot(world_point.xz, vec2(4.63, 1.71)) - TIME * 0.8);
		float s = sin(dot(world_point.xz, vec2(-1.32, 3.31)) + TIME * 0.61);
		float fade = 1.0 - smoothstep(0.18, 0.58, length(fwidth(world_point.xz)));
		NORMAL = normalize(NORMAL + vec3(r, s, 0.0) * (0.028 * fade));
		ALBEDO *= 1.0 + r * s * 0.024 * fade;
		ROUGHNESS = 0.38;
		SPECULAR = 0.25;
	}
	if (!inspecting && wake_strength > 0.001 && world_point.x < wake_coast) {
		vec2 trail = hull_wake(world_point.xz);
		trail *= 1.0-smoothstep(wake_coast-1.6,wake_coast,world_point.x);
		ALBEDO = mix(ALBEDO, vec3(0.52,0.73,0.74), clamp(trail.x+trail.y*0.28,0.0,0.8));
		ROUGHNESS = mix(ROUGHNESS,0.61,clamp(trail.x*1.1,0.0,1.0));
		SPECULAR *= 1.0-clamp(trail.x*0.60,0.0,0.48);
	}
	if (!inspecting && prop_strength > 0.001 && world_point.x < wake_coast) {
		float froth = prop_foam(world_point.xz) * (1.0-smoothstep(wake_coast-1.6,wake_coast,world_point.x));
		ALBEDO = mix(ALBEDO,vec3(0.52,0.73,0.74),min(0.76,froth));
		ROUGHNESS = mix(ROUGHNESS,0.64,froth);
	}
	METALLIC = 0.0;
}
