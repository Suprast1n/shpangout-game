// Осмотр через борт. Без копирования экрана и буфера глубины.
shader_type spatial;
render_mode ambient_light_disabled, cull_disabled, fog_disabled, specular_schlick_ggx;
#include "res://shaders/inside_water.gdshaderinc"
