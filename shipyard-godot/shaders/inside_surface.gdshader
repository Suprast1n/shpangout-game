// Обычный вид из трюма и снаружи. Преломление на непрозрачных деталях.
shader_type spatial;
render_mode depth_draw_always, ambient_light_disabled, cull_disabled, fog_disabled, specular_schlick_ggx;
#define HOLD_REFRACTION
#include "res://shaders/inside_water.gdshaderinc"
