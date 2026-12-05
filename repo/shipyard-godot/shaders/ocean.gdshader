// Океан MVP (Фаза 2): вертикальная синусоида η(x) = a·cos(2πx/λ + φ).
// Тот же источник, что физика ядра (SeaSurface::Sine) → визуал и физика не расходятся.
// Параметры приходят из моста (wave_params), не задаются в GDScript.
// Полноценный Герстнер/спектр — PACKAGE-002 (WaveField).
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

uniform float amplitude = 0.0;
uniform float wavelength = 40.0;
uniform float phase = 0.0;
uniform vec4 deep_color : source_color = vec4(0.02, 0.10, 0.18, 1.0);
uniform vec4 shallow_color : source_color = vec4(0.10, 0.30, 0.42, 1.0);

varying float wave_height;

float eta(float x) {
	if (amplitude < 0.0001 || wavelength < 0.0001) {
		return 0.0;
	}
	return amplitude * cos(6.28318530718 * x / wavelength + phase);
}

void vertex() {
	float h = eta(VERTEX.x);
	VERTEX.y += h;
	wave_height = h;
	// Аналитическая нормаль: dη/dx = −a·k·sin(kx+φ), normal = (−dη/dx, 1, 0).
	float k = 6.28318530718 / max(wavelength, 0.0001);
	float dhdx = -amplitude * k * sin(k * VERTEX.x + phase);
	NORMAL = normalize(vec3(-dhdx, 1.0, 0.0));
}

void fragment() {
	float a = max(amplitude, 0.0001);
	float crest = clamp(wave_height / a * 0.5 + 0.5, 0.0, 1.0);
	ALBEDO = mix(deep_color.rgb, shallow_color.rgb, crest * 0.6);
	ROUGHNESS = 0.12;
	METALLIC = 0.0;
	SPECULAR = 0.5;
}
