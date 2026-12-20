#include "res://shaders/water_optics.gdshaderinc"
uniform sampler2D sea_scene : hint_screen_texture, filter_linear, repeat_disable;
uniform sampler2D sea_z : hint_depth_texture, filter_nearest, repeat_disable;
uniform vec4 sea_sky_top : source_color = vec4(0.25, 0.38, 0.49, 1.0);
uniform vec4 sea_sky_horizon : source_color = vec4(0.62, 0.67, 0.70, 1.0);
uniform float sea_light_level = 1.0;
uniform float water_turbidity : hint_range(0.0, 1.0) = 0.0;

bool submerged_hit(vec3 hit, vec3 surf, float level, mat4 inv_view) {
	return (surf.z - hit.z > 0.07) && ((inv_view * vec4(hit,1.0)).y < level - 0.04);
}

