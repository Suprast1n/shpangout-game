// Спектр и модельное время приходят из Rust. Оси судна (X,Y,Z) = Godot (x,-z,y).
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

#include "res://shaders/ocean_surface.gdshaderinc"
